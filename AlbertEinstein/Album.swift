import Foundation
import SwiftData

@Model
final class Album {
    static let photoLimit = 60

    var name: String
    var createdAt: Date
    var tree: Tree?
    var personOrder: [String] = []

    @Relationship(deleteRule: .nullify, inverse: \Photo.albums)
    var photos: [Photo] = []

    init(name: String, tree: Tree, createdAt: Date = .now) {
        self.name = name
        self.tree = tree
        self.createdAt = createdAt
    }

    var orderedPhotos: [Photo] { photos.sorted(by: Self.isNewer) }
    var remainingPhotoSlots: Int { max(0, Self.photoLimit - photos.count) }
    var photoCountLabel: String {
        let count = photos.count
        if count > Self.photoLimit { return String(localized: "\(count) fotos") }
        return String(localized: "\(count) de \(Self.photoLimit) fotos")
    }

    func remember(_ person: Person) {
        let id = person.id.uuidString
        if !personOrder.contains(id) { personOrder.append(id) }
    }

    /// The legacy memberships stay readable by the old interface while the new one is being reviewed.
    static func prepareLegacyTrees(in context: ModelContext) throws {
        let trees = try context.fetch(FetchDescriptor<Tree>(predicate: #Predicate { !$0.didPrepareAlbums }))
        guard !trees.isEmpty else { return }
        context.processPendingChanges()
        let manager = context.undoManager
        manager?.disableUndoRegistration()
        for tree in trees {
            if tree.albums.isEmpty, !tree.photos.isEmpty {
                let album = Album(name: tree.name, tree: tree, createdAt: tree.createdAt)
                context.insert(album)
                let photos = tree.photos.sorted(by: isNewer)
                album.photos = photos
                album.personOrder = tree.plantedPersonIDs
                for photo in photos {
                    let people = photo.faces.compactMap(\.person).sorted { $0.id.uuidString < $1.id.uuidString }
                    for person in people { album.remember(person) }
                }
            }
            tree.didPrepareAlbums = true
        }
        context.processPendingChanges()
        manager?.enableUndoRegistration()
        Undo.checkpointAutomaticWork(in: context)
    }

    #if DEBUG
    /// Repair older development stores without replacing the photo or its confirmed faces.
    static func repairDuplicateMemberships(in context: ModelContext) throws {
        let albums = try context.fetch(FetchDescriptor<Album>(sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.name)]))
        var earliest: [String: Album] = [:]
        var removals: [(Album, [Photo])] = []
        var treeCorrections: [Photo: Tree] = [:]
        for album in albums {
            let photos = album.photos
            let retained = photos.filter { photo in
                let id = photo.localIdentifier
                if let oldest = earliest[id] {
                    if let tree = oldest.tree, photo.tree != tree { treeCorrections[photo] = tree }
                    return false
                }
                earliest[id] = album
                return true
            }
            if photos.count != retained.count { removals.append((album, retained)) }
        }
        guard !removals.isEmpty else { return }

        context.processPendingChanges()
        let manager = context.undoManager
        manager?.disableUndoRegistration()
        for (album, retained) in removals { album.photos = retained }
        for (photo, tree) in treeCorrections { photo.tree = tree }
        context.processPendingChanges()
        manager?.enableUndoRegistration()
        Undo.checkpointAutomaticWork(in: context)
    }
    #endif

    static func isNewer(_ a: Photo, _ b: Photo) -> Bool {
        if a.date != b.date { return (a.date ?? .distantPast) > (b.date ?? .distantPast) }
        return a.localIdentifier < b.localIdentifier
    }
}
