#if DEBUG
import Photos
import RedeKit
import SwiftData
import UIKit
import Vision

/// Dev-only: shows the network on a real iPhone without taps, for devicectl screenshots.
/// Launch with `-demoTree <n>`: fills a "Teste" tree with the newest n photos, names every "Quem é?" group
/// "Pessoa 1…" (skipping RN06 on purpose), and the forest opens it. Only photos with faces stay.
/// `-demoReset YES` rebuilds the tree; `-demoSelect "Pessoa 1"` lights up a thread.
/// `-demoRename "Pessoa 1=JP,Pessoa 2=JP"` renames or merges people in order, including without reset.
/// `-demoFamily <n>` (default 200), `-demoFamilyScan <m>` (default 3000): imports local group photos
/// into "Família" through the picker pipeline. All naming and confirmation stay with the user.
// ponytail: dev harness only; delete before V2 together with FaceBench.
enum DemoTree {
    private static var didPrepare = false

    static func prepare(in context: ModelContext) async -> Tree? {
        if ProcessInfo.processInfo.arguments.contains("-demoFamily") {
            guard !didPrepare else { return nil }
            didPrepare = true
            return await prepareFamily(in: context)
        }
        if UserDefaults.standard.bool(forKey: "demoSynthetic") {
            guard !didPrepare else { return nil }
            didPrepare = true
            RootDemoChecks.verifyMutations()
            await FaceNamingChecks.runIfRequested()
            return prepareSynthetic(in: context)
        }
        let count = UserDefaults.standard.integer(forKey: "demoTree")
        // The forest's task reruns every time it reappears; rebuilding then would undo the user's own taps.
        guard count > 0, !didPrepare else { return nil }
        didPrepare = true
        guard await PhotoLibrary.requestAccess() else { return nil }
        let name = "Teste"
        if let tree = try? context.fetch(FetchDescriptor<Tree>(predicate: #Predicate { $0.name == name })).first {
            guard UserDefaults.standard.bool(forKey: "demoReset") else {
                // Like a real "Família" tree: only photos with someone the user knows.
                for photo in tree.photos where !photo.faces.contains(where: { $0.person != nil }) { context.delete(photo) }
                Undo.checkpointAutomaticWork(in: context)
                applyPeopleArguments(to: tree, in: context)
                return tree
            }
            context.deleteTree(tree)
            for person in (try? context.fetch(FetchDescriptor<Person>())) ?? [] { context.delete(person) }
            Undo.checkpointAutomaticWork(in: context)
        }
        let tree = Tree(name: name)
        context.insert(tree)
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = count
        // Same photos the app can import: screenshots never enter a tree.
        options.predicate = NSPredicate(format: "(mediaSubtypes & %d) == 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
        var ids: [String] = []
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        _ = try? PhotoLibrary.importPhotos(ids, into: tree, context: context)
        let start = Date.now
        await FaceIndex.analyzePending(in: context)
        // A people tree: photos without faces would only stretch the root.
        for photo in tree.photos where photo.faces.isEmpty { context.delete(photo) }
        Undo.checkpointAutomaticWork(in: context)
        let faces = (try? context.fetch(FetchDescriptor<Face>())) ?? []
        let suggestions = await FaceIndex.suggestions(faces: faces, trees: [tree])
        let faceByID = Dictionary(uniqueKeysWithValues: faces.map { ($0.id.uuidString, $0) })
        for (i, suggestion) in suggestions.enumerated() {
            let person = Person(name: "Pessoa \(i + 1)")
            context.insert(person)
            for id in suggestion.faceIDs { faceByID[id]?.person = person }
        }
        Undo.checkpointAutomaticWork(in: context)
        applyPeopleArguments(to: tree, in: context)
        print("DEMO photos=\(ids.count) kept=\(tree.photos.count) faces=\(faces.count) people=\(suggestions.count) seconds=\(Int(Date.now.timeIntervalSince(start)))")
        return tree
    }

    private static func prepareFamily(in context: ModelContext) async -> Tree? {
        let start = Date.now
        var scan = FamilyScan()
        var imported = 0
        defer {
            print("DEMO_FAMILY scanned=\(scan.scanned) candidates=\(scan.ids.count) imported=\(imported) seconds=\(Int(Date.now.timeIntervalSince(start))) skippedExisting=\(scan.existing) skippedScreenshots=\(scan.screenshots) unavailable=\(scan.unavailable) detectionErrors=\(scan.errors)")
        }
        do {
            let name = "Família"
            let existing = try context.fetch(FetchDescriptor<Tree>(predicate: #Predicate { $0.name == name })).first
            if let existing, !UserDefaults.standard.bool(forKey: "demoReset") { return existing }
            guard await PhotoLibrary.requestAccess() else {
                print("DEMO_FAMILY access denied")
                return nil
            }
            if let existing {
                context.deleteTree(existing)
                Undo.checkpointAutomaticWork(in: context)
            }
            let photos = try context.fetch(FetchDescriptor<Photo>())
            let excluded = Set(photos.filter { !$0.isDeleted && $0.tree != nil && $0.tree?.isDeleted == false }
                .map(\.localIdentifier))
            let requested = UserDefaults.standard.integer(forKey: "demoFamily")
            let limit = UserDefaults.standard.integer(forKey: "demoFamilyScan")
            scan = await scanFamily(count: requested > 0 ? requested : 200, limit: limit > 0 ? limit : 3000,
                                    excluding: excluded)
            guard !Task.isCancelled else { return nil }
            let tree = Tree(name: name)
            context.insert(tree)
            Undo.checkpointAutomaticWork(in: context)
            // Same entry points and order as TreeView.importPicked; the tree prepares "Quem é?" when opened.
            let result = try PhotoLibrary.importPhotos(scan.ids, into: tree, context: context)
            imported = result.added
            await FaceIndex.analyzePending(in: context)
            Undo.checkpointAutomaticWork(in: context)
            return tree
        } catch {
            print("DEMO_FAMILY failed: \(error)")
            return nil
        }
    }

    private struct FamilyScan: Sendable {
        var ids: [String] = []
        var scanned = 0
        var existing = 0
        var screenshots = 0
        var unavailable = 0
        var errors = 0

        nonisolated init() {}
    }

    /// Detection only, serially off MainActor. The 1600 px filter matches RN07 at thumbnail scale.
    @concurrent
    nonisolated private static func scanFamily(count: Int, limit: Int, excluding: Set<String>) async -> FamilyScan {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var result = FamilyScan()
        for index in 0..<assets.count {
            guard !Task.isCancelled, result.ids.count < count else { break }
            let asset = assets.object(at: index)
            result.scanned += 1
            if asset.mediaSubtypes.contains(.photoScreenshot) {
                result.screenshots += 1
                continue
            }
            if excluding.contains(asset.localIdentifier) {
                result.existing += 1
                continue
            }
            guard let image = await familyThumbnail(asset) else {
                result.unavailable += 1
                continue
            }
            do {
                let request = VNDetectFaceRectanglesRequest()
                try VNImageRequestHandler(cgImage: image).perform([request])
                let scale = CGFloat(max(image.width, image.height)) / CGFloat(min(1600, max(asset.pixelWidth, asset.pixelHeight)))
                let useful = (request.results ?? []).filter {
                    min($0.boundingBox.width * CGFloat(image.width), $0.boundingBox.height * CGFloat(image.height))
                        >= FaceAnalyzer.minSide * scale
                }
                if useful.count >= 2 { result.ids.append(asset.localIdentifier) }
            } catch {
                if result.errors == 0 { print("DEMO_FAMILY detection failed: \(error)") }
                result.errors += 1
            }
        }
        return result
    }

    nonisolated private static func familyThumbnail(_ asset: PHAsset) async -> CGImage? {
        var latestImage: UIImage?
        for await image in PhotoLibrary.images(
            for: asset.localIdentifier, size: CGSize(width: 512, height: 512), isNetworkAccessAllowed: false
        ) {
            guard image.size.width > 0, image.size.height > 0 else { continue }
            latestImage = image
        }
        guard let image = latestImage else { return nil }
        // Apply orientation and bound the actual pixels, even if PhotoKit returns a larger local image.
        let scale = min(1, 512 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    private static func applyPeopleArguments(to tree: Tree, in context: ModelContext) {
        let people = (try? context.fetch(FetchDescriptor<Person>())) ?? []
        let actions = PeopleActions(context: context, people: people)
        if let owner = UserDefaults.standard.string(forKey: "demoOwner"),
           let person = people.first(where: { $0.name == owner }) { actions.setOwner(person.id) }
        if let names = UserDefaults.standard.string(forKey: "demoPlant") {
            for name in names.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
                if let person = people.first(where: { $0.name == name }) { actions.plant(person, in: tree) }
            }
        }
        if let pairs = UserDefaults.standard.string(forKey: "demoRename") {
            for pair in pairs.split(separator: ",") {
                let names = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard names.count == 2 else { continue }
                // Every pair sees earlier renames and merges, including deleted people.
                let currentPeople = (try? context.fetch(FetchDescriptor<Person>())) ?? []
                guard let person = currentPeople.first(where: { $0.name == names[0] }) else { continue }
                let sourceFaces = person.faces.count
                PeopleActions(context: context, people: currentPeople).rename(person, to: names[1])
                context.processPendingChanges()
                let remaining = (try? context.fetch(FetchDescriptor<Person>())) ?? []
                for result in remaining where result.name.localizedCaseInsensitiveCompare(names[1]) == .orderedSame {
                    let planted = tree.plantedPersonIDs.count { $0 == result.id.uuidString }
                    print("DEMO_RENAME old=\(names[0]) new=\(result.name) sourceFaces=\(sourceFaces) faces=\(result.faces.count) planted=\(planted) owner=\(result.isOwner) matches=\(remaining.count { $0.name.localizedCaseInsensitiveCompare(names[1]) == .orderedSame })")
                }
            }
        }
        Undo.checkpointAutomaticWork(in: context)
    }

    /// Lousa rehearsal, with explicit synthetic placeholders and confirmed identities.
    private static func prepareSynthetic(in context: ModelContext) -> Tree {
        let name = "Demo"
        if let tree = try? context.fetch(FetchDescriptor<Tree>(predicate: #Predicate { $0.name == name })).first {
            guard UserDefaults.standard.bool(forKey: "demoReset") else {
                applyPeopleArguments(to: tree, in: context)
                return tree
            }
            let demoPeople = Dictionary(tree.photos.flatMap { $0.faces.compactMap(\.person) }.map { ($0.id, $0) },
                                        uniquingKeysWith: { first, _ in first }).values
            let faceIDs = Set(tree.photos.flatMap { $0.faces.map(\.id) })
            for person in demoPeople where person.faces.allSatisfy({ faceIDs.contains($0.id) }) {
                for face in person.faces { face.person = nil }
                context.delete(person)
            }
            context.deleteTree(tree)
        }
        let tree = Tree(name: name)
        context.insert(tree)
        let names = ["Eu", "Pai", "Mãe", "Vovô", "Vovó"]
        let people = names.map { Person(name: $0) }
        for person in people { context.insert(person) }
        PeopleActions(context: context, people: people).setOwner(people[0].id)
        tree.plantedPersonIDs = people.prefix(4).map(\.id.uuidString)
        // Each outer entry is one RN04 moment; inner entries are separate photos.
        let appearances: [[[Int]]] = [
            [[3, 1], [3], [1]], // No Eu: a true junction plus separate portraits.
            [[0, 1, 2], [0, 1, 2]],
            [[2, 4], [2, 4]],
            [[0, 1], [0]],
            [[3], [1]], // Same moment, no junction.
            [[2], [4]],
            [[0, 2], [1, 3]],
            [[4], [0]],
            [[0, 1, 2], [1, 3]],
            [[2, 4], [3]]
        ]
        let count = max(10, UserDefaults.standard.integer(forKey: "demoRootMoments"))
        if count > 10 {
            for index in 5..<12 { let person = Person(name: "Pessoa \(index + 1)"); context.insert(person) }
        }
        var allPeople = people
        if count > 10 {
            allPeople += ((try? context.fetch(FetchDescriptor<Person>())) ?? []).filter { $0.name.hasPrefix("Pessoa ") }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(7)
            tree.plantedPersonIDs = allPeople.map(\.id.uuidString)
        }
        for moment in 0..<count {
            // One cover per band matches V1a/V2b; opt into two or three for dense roots.
            var patterns = count > 10 ? [[moment % 12, (moment + 1) % 12]] : appearances[moment]
            if count > 10, UserDefaults.standard.integer(forKey: "demoRootNodesPerMoment") >= 2 {
                patterns.append([(moment + 5) % 12])
            }
            if count > 10, UserDefaults.standard.integer(forKey: "demoRootNodesPerMoment") >= 3 {
                patterns.append([(moment + 8) % 12, (moment + 9) % 12, (moment + 10) % 12])
            }
            for (index, members) in patterns.enumerated() {
                let photo = Photo(localIdentifier: "synthetic-\(moment)-\(index)-\(UUID().uuidString)",
                                  date: Calendar.current.date(byAdding: .day, value: -moment * 15, to: .now)?.addingTimeInterval(Double(index) * 60),
                                  latitude: nil, longitude: nil, tree: tree)
                photo.analysisVersion = FaceAnalyzer.analysisVersion
                context.insert(photo)
                for member in members {
                    var embedding = [Float](repeating: 0, count: 512); embedding[member] = 1
                    let face = Face(box: CGRect(x: 0.1 + Double(member % 4) * 0.2, y: 0.3, width: 0.15, height: 0.3),
                                    embedding: embedding, photo: photo)
                    context.insert(face); face.person = allPeople[member]
                }
            }
        }
        if UserDefaults.standard.bool(forKey: "demoFaceSuggestions") {
            // Ten owner matches exercise two cards. Eight new photos share a single RN04 moment.
            for (dimension, count) in [(0, 10), (12, 8), (13, 7)] {
                for index in 0..<count {
                    let photo = Photo(localIdentifier: "synthetic-ask-\(dimension)-\(index)",
                                      date: Date(timeIntervalSinceReferenceDate: 810_000_000 + Double(index) * 60),
                                      latitude: nil, longitude: nil, tree: tree)
                    photo.analysisVersion = FaceAnalyzer.analysisVersion
                    context.insert(photo)
                    var embedding = [Float](repeating: 0, count: 512)
                    embedding[dimension] = 1
                    context.insert(Face(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.3),
                                        embedding: embedding, photo: photo))
                }
            }
            // A controlled orthogonal outlier must yield junkProxy=1 under leave-one-out.
            let control = Person(name: "Controle LOO")
            context.insert(control)
            for index in 0..<4 {
                let photo = Photo(localIdentifier: "synthetic-loo-\(index)", date: nil,
                                  latitude: nil, longitude: nil, tree: tree)
                photo.analysisVersion = FaceAnalyzer.analysisVersion
                context.insert(photo)
                var embedding = [Float](repeating: 0, count: 512)
                embedding[index == 3 ? 15 : 14] = 1
                let face = Face(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.3),
                                embedding: embedding, photo: photo)
                context.insert(face)
                face.person = control
            }
        }
        applyPeopleArguments(to: tree, in: context)
        // Fixture creation must not sit above the actual Plantar action in undo history.
        context.processPendingChanges()
        Undo.manager.removeAllActions()
        Undo.checkpointAutomaticWork(in: context)
        return tree
    }
}
#endif
