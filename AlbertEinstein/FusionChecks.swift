#if DEBUG && targetEnvironment(simulator)
import RedeKit
import SwiftData
import UIKit

enum FusionChecks {
    static func runIfRequested(in context: ModelContext) async throws -> Album? {
        let arguments = UserDefaults.standard
        if arguments.bool(forKey: "fusionCheckMigration") { try checkMigration(in: context) }
        guard arguments.bool(forKey: "demoAlbumNaming") else { return nil }
        if arguments.bool(forKey: "fusionCheckAlbumImport") {
            try checkAlbumImport()
            return nil
        }
        if arguments.bool(forKey: "fusionCheckPhotoAnalysis") { return try await checkPhotoAnalysis(in: context) }
        if arguments.bool(forKey: "fusionCheckPhotoTransfer") { return try checkPhotoTransfer(in: context) }
        if arguments.bool(forKey: "fusionCheckAlbumSize") { return checkAlbumSize(in: context) }
        if arguments.bool(forKey: "demoAlbumCrowd") { return makeCrowdScenario(in: context) }
        let (album, people) = makeNamingScenario(in: context)
        if arguments.bool(forKey: "fusionCheckNaming") { await checkNaming(album, people: people, in: context) }
        if arguments.bool(forKey: "demoGalleryDiscoveries") {
            makeDiscoveryScenario(people: people, in: context)
            if arguments.bool(forKey: "fusionCheckDiscovery") { try await checkDiscovery(album, people: people, in: context) }
        }
        if arguments.bool(forKey: "fusionCheckAirPlay") { checkAirPlay(album, person: people[0], in: context) }
        return album
    }

    private static func checkAlbumImport() throws {
        let limit = Album.photoLimit
        let references = (0..<limit).map { index in
            PhotoLibrary.GalleryReference(id: "synthetic-import-\(index)",
                                          date: Date(timeIntervalSinceReferenceDate: Double(index)),
                                          latitude: nil, longitude: nil)
        }
        let ids = references.map(\.id)
        var newReferences: [Bool: [Duration]] = [:]
        var existingReferences: [Bool: [Duration]] = [:]
        for run in 0...9 {
            for batched in (run.isMultiple(of: 2) ? [false, true] : [true, false]) {
                let container = try ModelContainer(for: Tree.self, Person.self, configurations: .init(isStoredInMemoryOnly: true))
                let context = container.mainContext
                context.autosaveEnabled = false
                context.undoManager = UndoManager()
                func stage() throws -> [Photo] {
                    if batched { return try PhotoLibrary.stageAlbumReferences(references, in: context) }
                    return try references.compactMap { try PhotoLibrary.indexReference($0.id, asset: $0, in: context) }
                }
                var start = ContinuousClock.now
                let first = try stage()
                let firstDuration = start.duration(to: .now)
                start = .now
                let second = try stage()
                let secondDuration = start.duration(to: .now)
                precondition(first.map(\.localIdentifier) == ids && second.map(\.localIdentifier) == ids)
                precondition(zip(first, second).allSatisfy { $0 === $1 })
                let stored = try context.fetchCount(FetchDescriptor<Photo>())
                precondition(stored == limit && context.undoManager?.canUndo == false)
                if run > 0 {
                    newReferences[batched, default: []].append(firstDuration)
                    existingReferences[batched, default: []].append(secondDuration)
                }
            }
        }
        func medianMilliseconds(_ samples: [Duration]) -> Double {
            let median = samples.sorted()[samples.count / 2].components
            return Double(median.seconds) * 1_000 + Double(median.attoseconds) / 1e15
        }
        NSLog("FUSION_ALBUM_IMPORT passed count=%d new_before_ms=%.2f new_after_ms=%.2f existing_before_ms=%.2f existing_after_ms=%.2f",
              limit, medianMilliseconds(newReferences[false, default: []]), medianMilliseconds(newReferences[true, default: []]),
              medianMilliseconds(existingReferences[false, default: []]), medianMilliseconds(existingReferences[true, default: []]))
    }

    private static func checkPhotoAnalysis(in context: ModelContext) async throws -> Album {
        let tree = Tree(name: "Casa")
        context.insert(tree)
        let photos = (1...2).map { index in
            let photo = Photo(localIdentifier: "synthetic-pending-\(index)", date: nil,
                              latitude: nil, longitude: nil, tree: nil)
            context.insert(photo)
            return photo
        }
        let actions = FusionAlbumActions(context: context, people: [])
        let album = actions.createAlbum("Análise pendente", in: tree, photos: photos)!.album
        let result = try await actions.analyzePickedPhotos(in: album)
        let hasModel = Bundle.main.url(forResource: "AdaFace_IR18", withExtension: "mlmodelc") != nil
        precondition(result.modelError == (hasModel ? nil : .missing))
        precondition(result.waitingForImage == (hasModel ? photos.count : 0))
        precondition(result.completed == 0 && result.failed == 0 && result.rejected == 0)
        precondition(album.photos.count == photos.count && photos.allSatisfy { $0.analysisVersion == 0 })
        NSLog("FUSION_PHOTO_ANALYSIS passed model=%@ waiting=%d pending=%d",
              result.modelError?.rawValue ?? "ready", result.waitingForImage, album.photos.count)
        return album
    }

    private static func checkAlbumSize(in context: ModelContext) -> Album {
        let initialCount = 48
        let additionalCount = 44
        let manager = context.undoManager
        manager?.disableUndoRegistration()
        let tree = Tree(name: "Lote de teste")
        tree.didPrepareAlbums = true
        context.insert(tree)
        func makeBatch(_ label: String) -> [Photo] {
            (0..<(initialCount + additionalCount)).map { index in
                let photo = Photo(localIdentifier: "synthetic-\(label)-\(index)",
                                  date: .now.addingTimeInterval(Double(index)), latitude: nil, longitude: nil, tree: nil)
                photo.analysisVersion = FaceAnalyzer.analysisVersion
                context.insert(photo)
                return photo
            }
        }
        let photos = makeBatch("batch")
        let legacyPhotos = makeBatch("legacy-batch")
        context.processPendingChanges()
        manager?.enableUndoRegistration()
        let actions = FusionAlbumActions(context: context, people: [])
        let firstBatch = Array(photos.prefix(initialCount))
        guard let album = actions.createAlbum("Importação em lote", in: tree, photos: firstBatch + [photos[0]])?.album else {
            preconditionFailure("Creating the initial album failed")
        }
        precondition(album.photos.count == initialCount)
        manager?.removeAllActions()

        let secondBatch = Array(photos.dropFirst(initialCount))
        let added = actions.addPhotos([photos[0]] + secondBatch + [photos[initialCount]], to: album).added
        let duplicateCount = actions.addPhotos(photos, to: album).added
        let limit = Album.photoLimit
        precondition(added == limit - initialCount && duplicateCount == 0 && album.photos.count == limit)
        precondition(Undo.manager.canUndo)
        Undo.manager.undo()
        context.processPendingChanges()
        precondition(album.photos.count == initialCount)
        Undo.manager.redo()
        context.processPendingChanges()
        precondition(album.orderedPhotos.map(\.localIdentifier) == photos.prefix(limit).reversed().map(\.localIdentifier))

        let second = actions.createAlbum("Rede cheia", in: tree, photos: legacyPhotos)?.album
        precondition(second?.photos.count == limit)
        if let second {
            second.photos = Array(legacyPhotos.dropLast())
            let overflow = actions.addPhotos([legacyPhotos[legacyPhotos.count - 1]], to: second)
            precondition(overflow.added == 0 && overflow.overflow == 1 && second.photos.count == legacyPhotos.count - 1)
        }
        precondition(album.photos.count == limit)
        NSLog("FUSION_ALBUM_SIZE passed initial=%d requested=%d added=%d total=%d existingOverflow=preserved undo=passed redo=passed",
              initialCount, additionalCount, added, album.photos.count)
        return album
    }

    private static func checkPhotoTransfer(in context: ModelContext) throws -> Album {
        let undo = Undo.manager
        let groupsByEvent = undo.groupsByEvent
        undo.groupsByEvent = false
        defer {
            undo.removeAllActions()
            undo.groupsByEvent = groupsByEvent
        }

        undo.disableUndoRegistration()
        let home = Tree(name: "Casa")
        let trips = Tree(name: "Viagens")
        let person = Person(name: "Ana")
        for tree in [home, trips] { context.insert(tree) }
        context.insert(person)
        let photos = (0...Album.photoLimit).map { index in
            let photo = Photo(localIdentifier: "synthetic-transfer-\(index)", date: nil,
                              latitude: nil, longitude: nil, tree: nil)
            photo.analysisVersion = FaceAnalyzer.analysisVersion
            context.insert(photo)
            return photo
        }
        let moving = photos[0]
        let overflow = photos[1]
        let face = Face(box: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3), embedding: [1, 0], photo: moving)
        context.insert(face)
        face.person = person
        context.processPendingChanges()
        undo.enableUndoRegistration()

        let actions = FusionAlbumActions(context: context, people: [person])
        let origin = actions.createAlbum("Praia", in: home, photos: [moving])!.album
        let secondOrigin = actions.createAlbum("Quintal", in: home, photos: [overflow])!.album
        let destination = actions.createAlbum("Trilha", in: trips, photos: Array(photos.dropFirst(2)))!.album
        undo.removeAllActions()

        let result = actions.addPhotos([photos[2], moving, moving, overflow], to: destination)
        precondition(result.added == 1 && result.overflow == 1)
        precondition(result.sources.count == 1 && result.sources[0].name == "Praia" && result.sources[0].count == 1)
        precondition(origin.photos.isEmpty && home.albums.contains(origin))
        precondition(destination.photos.count == Album.photoLimit && moving.albums == [destination])
        precondition(moving.tree === trips && overflow.albums == [secondOrigin] && overflow.tree === home)
        precondition(face.photo === moving && face.person === person && destination.personOrder == [person.id.uuidString])
        undo.undo()
        context.processPendingChanges()
        precondition(moving.albums == [origin] && moving.tree === home && origin.photos == [moving])
        precondition(destination.photos.count == Album.photoLimit - 1 && destination.personOrder.isEmpty)
        precondition(face.person === person && !undo.canUndo)
        undo.redo()
        context.processPendingChanges()
        precondition(moving.albums == [destination] && moving.tree === trips && origin.photos.isEmpty)
        precondition(face.person === person && destination.personOrder == [person.id.uuidString])

        let created = actions.createAlbum("Passeio", in: home, photos: [moving, overflow])!
        precondition(created.imported.sources.map(\.name) == ["Quintal", "Trilha"])
        precondition(moving.albums == [created.album] && overflow.albums == [created.album] && secondOrigin.photos.isEmpty)
        undo.undo()
        context.processPendingChanges()
        precondition(!home.albums.contains { $0.name == "Passeio" })
        precondition(moving.albums == [destination] && moving.tree === trips && overflow.albums == [secondOrigin])

        undo.removeAllActions()
        undo.disableUndoRegistration()
        let duplicate = Album(name: "Duplicada", tree: home, createdAt: .distantFuture)
        context.insert(duplicate)
        duplicate.photos = [moving]
        moving.tree = home
        context.processPendingChanges()
        undo.enableUndoRegistration()
        precondition(moving.albums.count == 2)
        try Album.repairDuplicateMemberships(in: context)
        precondition(moving.albums == [destination] && moving.tree === trips && duplicate.photos.isEmpty)
        precondition(face.person === person && !undo.canUndo)
        try Album.repairDuplicateMemberships(in: context)
        NSLog("FUSION_PHOTO_TRANSFER passed overflow=1 sources=2 emptyOrigin=kept undo=passed redo=passed confirmedFace=kept duplicates=repaired")
        return destination
    }

    private static func makeCrowdScenario(in context: ModelContext) -> Album? {
        let tree = Tree(name: "Encontros")
        tree.didPrepareAlbums = true
        context.insert(tree)
        let names = ["Clara", "Bento", "Nina", "Raul", "Inês", "Mauro", "Sol", "Lia", "Noé", "Célia", "Dora"]
        let people = names.map { Person(name: $0) }
        for person in people { context.insert(person) }
        let groups = [[0, 1, 2], [0, 3], [1, 3, 4], [5, 6, 7], [7, 8], [8, 9, 10], [0], [1]]
        let photos = groups.enumerated().map { index, group in
            let photo = Photo(localIdentifier: "synthetic-crowd-\(index)", date: .now.addingTimeInterval(Double(index) * -86_400),
                              latitude: nil, longitude: nil, tree: nil)
            photo.analysisVersion = FaceAnalyzer.analysisVersion
            context.insert(photo)
            for (offset, member) in group.enumerated() {
                let face = Face(box: CGRect(x: 0.1 + 0.2 * Double(offset), y: 0.3, width: 0.16, height: 0.18),
                                embedding: [], photo: photo)
                context.insert(face)
                face.person = people[member]
            }
            return photo
        }
        return FusionAlbumActions(context: context, people: people).createAlbum("Colegas", in: tree, photos: photos)?.album
    }

    private static func checkMigration(in context: ModelContext) throws {
        let trees = try context.fetch(FetchDescriptor<Tree>())
        let albums = try context.fetch(FetchDescriptor<Album>())
        let photos = try context.fetch(FetchDescriptor<Photo>())
        let faces = try context.fetch(FetchDescriptor<Face>())
        let people = try context.fetch(FetchDescriptor<Person>())
        let named = faces.filter { $0.person != nil }.count
        // The fixture is produced by installing and running the app from main, with 42 synthetic moments.
        precondition(!Undo.isSessionOnly && trees.count == 1 && albums.count == 1 && photos.count == 42)
        precondition(albums.first?.photos.count == 42 && photos.allSatisfy { !$0.albums.isEmpty })
        precondition(faces.count == 84 && named == 84 && people.count == 12)
        precondition(albums.first?.orderedPhotos.map(\.localIdentifier) == photos.sorted(by: Album.isNewer).map(\.localIdentifier))
        try Album.prepareLegacyTrees(in: context)
        let after = try context.fetchCount(FetchDescriptor<Album>())
        precondition(after == 1)
        NSLog("FUSION_MIGRATION passed trees=1 albums=1 photos=42 linked=42 named=84 people=12")
    }

    private static func makeNamingScenario(in context: ModelContext) -> (Album, [Person]) {
        let manager = context.undoManager
        manager?.disableUndoRegistration()
        let tree = Tree(name: "Amigos")
        tree.didPrepareAlbums = true
        context.insert(tree)
        let bia = Person(name: "Bia")
        let owner = Person(name: "Eu")
        owner.isOwner = true
        context.insert(bia)
        context.insert(owner)

        let now = Date.now
        let photos = (0..<3).map { index in
            let photo = Photo(localIdentifier: "synthetic-fusion-\(index)", date: now.addingTimeInterval(Double(index)),
                              latitude: nil, longitude: nil, tree: nil)
            photo.analysisVersion = FaceAnalyzer.analysisVersion
            context.insert(photo)
            return photo
        }
        func addFace(to photo: Photo, embedding: [Float], person: Person? = nil) {
            let face = Face(box: CGRect(x: 0.2, y: 0.3, width: 0.25, height: 0.25),
                            embedding: embedding, photo: photo)
            context.insert(face)
            face.person = person
        }
        for photo in photos.prefix(2) {
            addFace(to: photo, embedding: [1, 0, 0, 0], person: bia)
            addFace(to: photo, embedding: [0, 1, 0, 0])
        }
        addFace(to: photos[1], embedding: [0, 0, 0, 1], person: owner)
        addFace(to: photos[2], embedding: [0, 0, 1, 0])
        context.processPendingChanges()
        manager?.enableUndoRegistration()
        let album = FusionAlbumActions(context: context, people: [bia, owner]).createAlbum("Aniversário", in: tree, photos: photos)!.album
        context.processPendingChanges()
        manager?.removeAllActions()
        return (album, [bia, owner])
    }

    private static func checkNaming(_ album: Album, people: [Person], in context: ModelContext) async {
        let personOrder = album.personOrder
        let prior = FusionAlbumActions.graph(for: album)
        precondition(prior.nodeIDs.count == 1 && prior.photoIDsByPerson.count == 2)
        let asks = await FusionAlbumActions.asks(for: album, people: people)
        precondition(asks.count == 1 && asks[0].person == nil && asks[0].faces.count == 2)

        let actions = FusionAlbumActions(context: context, people: people)
        guard let named = actions.name(asks[0].faces, as: "Ana", in: album) else {
            preconditionFailure("FUSION_NAMING name did not create a person")
        }
        let next = FusionAlbumActions.graph(for: album)
        let namedID = named.id.uuidString
        precondition(next.nodeIDs == prior.nodeIDs.union([namedID]) && next.connections.values.sorted() == [2])
        precondition(album.personOrder == personOrder + [namedID])
        precondition(Undo.manager.canUndo)
        Undo.manager.undo()
        context.processPendingChanges()
        precondition(FusionAlbumActions.graph(for: album) == prior && album.personOrder == personOrder)
        precondition(asks[0].faces.allSatisfy { $0.person == nil })
        NSLog("FUSION_NAMING passed photos=3 grouped=2 singleton=1 nodesBefore=1 nodesAfter=2 shared=2 undoNodes=1")
    }

    private static func checkAirPlay(_ album: Album, person: Person, in context: ModelContext) {
        guard let tree = album.tree else { preconditionFailure("AirPlay fixture requires a tree") }
        let otherTree = Tree(name: "Família")
        let duplicate = Album(name: "Viagem", tree: tree)
        let unconnected = Person(name: "Tina")
        context.insert(otherTree)
        context.insert(duplicate)
        context.insert(unconnected)
        album.orderedPhotos.first?.faces.first?.person = unconnected
        duplicate.photos = Array(album.orderedPhotos.suffix(1))
        context.processPendingChanges()

        let presentation = AirPlayPresentation()
        let display = UUID()
        presentation.start(with: [tree, otherTree])
        precondition(presentation.isOpen && !presentation.isConnected)
        presentation.attach(display)
        precondition(presentation.isPlaying && presentation.tree == nil)
        presentation.select(tree)
        precondition(presentation.visiblePhotos.map(\.localIdentifier) == album.orderedPhotos.map(\.localIdentifier))
        precondition(presentation.people.contains(person))
        presentation.focus(person)
        precondition(presentation.selection == [person.id.uuidString])
        precondition(presentation.visiblePhotos.map(\.localIdentifier) == ["synthetic-fusion-1", "synthetic-fusion-0"])
        presentation.move(-1)
        precondition(presentation.index == 0)
        presentation.presentCurrentPhoto()
        precondition(presentation.isPhotoOpen)
        presentation.move(1)
        presentation.move(1)
        precondition(presentation.index == 1 && presentation.currentPhoto?.localIdentifier == "synthetic-fusion-0")
        precondition(!presentation.isCurrentPhotoOnTV && presentation.photoOnTV?.localIdentifier == "synthetic-fusion-1")
        presentation.presentCurrentPhoto()
        precondition(presentation.isCurrentPhotoOnTV && presentation.photoOnTV?.localIdentifier == "synthetic-fusion-0")
        guard let owner = presentation.people.first(where: \.isOwner) else {
            preconditionFailure("AirPlay fixture requires a confirmed owner")
        }
        precondition(presentation.people.contains(unconnected))
        precondition(presentation.availableCompanions.map(\.id) == [owner.id])
        presentation.include(unconnected)
        precondition(presentation.selection == [person.id.uuidString])
        presentation.include(owner)
        precondition(presentation.selection == [person.id.uuidString, owner.id.uuidString])
        precondition(presentation.visiblePhotos.map(\.localIdentifier) == ["synthetic-fusion-1"])
        precondition(presentation.photoOnTV?.localIdentifier == "synthetic-fusion-0")
        presentation.presentCurrentPhoto()
        presentation.presentCurrentPhoto()
        precondition(!presentation.isPhotoOpen && presentation.fanIndex == 0)
        presentation.focus(person)
        presentation.toggle(owner.id.uuidString)
        precondition(presentation.selection == [person.id.uuidString, owner.id.uuidString])
        presentation.showNetwork()
        precondition(presentation.showsFocusedNetwork && presentation.focusedPhotos.map(\.id) == ["synthetic-fusion-1"])
        precondition(!presentation.isPhotoOpen && presentation.fanIndex == nil)
        presentation.showOverview()
        precondition(!presentation.showsFocusedNetwork)
        checkOldestSharedPhoto(presentation, in: album, person: person, owner: owner)

        presentation.select(otherTree)
        precondition(presentation.person == nil && presentation.visiblePhotos.isEmpty)
        presentation.detach(display)
        precondition(presentation.isOpen && !presentation.isConnected && presentation.tree == nil)
        presentation.attach(display)
        presentation.end()
        precondition(presentation.isEnding && !presentation.isPlaying && presentation.isConnected)
        presentation.resume()
        precondition(presentation.isPlaying && presentation.tree == nil)
        presentation.end()
        presentation.detach(display)
        precondition(!presentation.isOpen && presentation.trees.isEmpty)
        NSLog("FUSION_AIRPLAY passed trees=2 uniquePhotos=3 filteredPhotos=2 sharedPhotos=1 privatePaging=1 resume=1 disconnected=1 companions=filtered focusedNetwork=1")
    }

    private static func checkOldestSharedPhoto(
        _ presentation: AirPlayPresentation, in album: Album, person: Person, owner: Person
    ) {
        guard let newer = presentation.visiblePhotos.first, let older = album.orderedPhotos.last,
              let unnamed = older.faces.first(where: { $0.person == nil })
        else { preconditionFailure("Shared photo fixture requires two dated photos") }
        let olderDate = older.date
        let newerDate = newer.date
        unnamed.person = owner
        defer {
            unnamed.person = nil
            older.date = olderDate
            newer.date = newerDate
        }
        presentation.select(album.tree)
        precondition(presentation.oldestSharedPhoto == nil)
        presentation.focus(person)
        precondition(presentation.oldestSharedPhoto === older && presentation.currentPhoto === newer)
        presentation.presentCurrentPhoto()
        presentation.preview(older)
        precondition(presentation.currentPhoto === older && presentation.photoOnTV === newer)
        presentation.include(owner)
        precondition(presentation.oldestSharedPhoto === older && presentation.photoOnTV === newer)
        older.date = nil
        precondition(presentation.oldestSharedPhoto === newer)
        newer.date = nil
        precondition(presentation.oldestSharedPhoto == nil)
        NSLog("FUSION_OLDEST_SHARED passed owner=1 explicitPair=1 undatedIgnored=1 privatePreview=1")
    }

    private static func makeDiscoveryScenario(people: [Person], in context: ModelContext) {
        let manager = context.undoManager
        manager?.disableUndoRegistration()
        let now = Date.now
        for index in 0..<14 {
            let photo = Photo(localIdentifier: "synthetic-discovery-\(index)",
                              date: now.addingTimeInterval(Double(-index - 1) * 86_400),
                              latitude: nil, longitude: nil, tree: nil)
            photo.analysisVersion = FaceAnalyzer.analysisVersion
            photo.analysisDate = now
            context.insert(photo)
            if index < 4 {
                addDiscoveryFace([0, 0, 1, 0], at: 0.1, to: photo, in: context)
                if index < 3 { addDiscoveryFace([0, 0, 0, 1], at: 0.4, to: photo, person: people[1], in: context) }
                if index < 2 { addDiscoveryFace([1, 0, 0, 0], at: 0.7, to: photo, person: people[0], in: context) }
            } else if index == 4 {
                addDiscoveryFace([1, 0, 0, 0], at: 0.1, to: photo, in: context)
            } else {
                addDiscoveryFace([0, 0, 0, 1], at: 0.1, to: photo, in: context)
            }
        }
        context.processPendingChanges()
        manager?.enableUndoRegistration()
    }

    private static func addDiscoveryFace(_ embedding: [Float], at x: CGFloat, to photo: Photo,
                                         person: Person? = nil, in context: ModelContext) {
        let face = Face(box: CGRect(x: x, y: 0.3, width: 0.2, height: 0.2), embedding: embedding, photo: photo)
        context.insert(face)
        face.person = person
    }

    private static func checkDiscovery(_ album: Album, people: [Person], in context: ModelContext) async throws {
        let bia = people[0]
        let owner = people[1]
        let groups = try await AlbumDiscoveries.find(for: album, in: context, people: people)
        guard let discovered = groups.first(where: { $0.outsideAlbum && $0.card.person == nil }),
              let known = groups.first(where: { $0.outsideAlbum && $0.card.person == bia }),
              let mine = groups.first(where: { $0.outsideAlbum && $0.card.person == owner }),
              let photo = known.card.faces.first?.photo else {
            preconditionFailure("FUSION_DISCOVERY expected both a new person and a known match")
        }
        precondition(discovered.card.faces.count == 5)
        precondition(discovered.card.faces.count { $0.photo?.albums.contains(album) == true } == 1)
        precondition(discovered.connections.map(\.id) == [owner.id, bia.id])
        precondition(discovered.connections.map(\.count) == [3, 2])
        precondition(known.card.faces.count == 1 && AlbumDiscoveries.photos(of: bia, outside: album).count == 2)
        precondition(mine.pendingFaces.count == 9)
        let freshMine = AlbumDiscoveries.Discovery(
            card: FaceAsk(id: mine.card.faces.last!.id.uuidString, person: owner, faces: mine.card.faces.reversed()),
            connections: [], outsideAlbum: true
        )
        let updated = AlbumDiscoveries.updating([mine, discovered], with: [known, freshMine])
        precondition(updated.map(\.id) == [mine.id, discovered.id, known.id])
        precondition(updated[0].pendingFaces.map(\.id) == mine.pendingFaces.map(\.id))

        let manager = Undo.manager
        defer { manager.removeAllActions() }
        let originalCount = album.photos.count
        PeopleActions(context: context, people: people).assign(known.card.faces, to: bia)
        precondition(album.photos.count == originalCount && AlbumDiscoveries.photos(of: bia, outside: album).count == 3)
        let afterConfirmation = AlbumDiscoveries.updating(updated, with: [freshMine])
        precondition(afterConfirmation.map(\.id) == [mine.id, discovered.id])
        let indexed = try PhotoLibrary.indexReference(photo.localIdentifier, asset: nil, in: context)
        precondition(indexed === photo)

        // Allow the event-based UndoManager to close the confirmation before the next tap.
        try await Task.sleep(for: .milliseconds(40))
        let actions = FusionAlbumActions(context: context, people: people)
        precondition(actions.addPhotos([photo], to: album).added == 1)
        precondition(actions.addPhotos([photo], to: album).added == 0)
        precondition(album.photos.count == originalCount + 1)
        try await Task.sleep(for: .milliseconds(40))
        manager.undo()
        context.processPendingChanges()
        precondition(album.photos.count == originalCount && known.card.faces.allSatisfy { $0.person == bia })
        manager.undo()
        context.processPendingChanges()
        precondition(known.card.faces.allSatisfy { $0.person == nil })
        NSLog("FUSION_DISCOVERY passed group=5 local=1 sharedOwner=3 sharedBia=2 known=1 lookup=1 add=1 duplicate=0 undo=2")
        NSLog("FUSION_REVIEW passed append=1 stableOrder=1 retained=1 resolved=1 ownerFaces=9")
    }
}
#endif
