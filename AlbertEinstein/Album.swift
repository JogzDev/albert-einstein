import Foundation
import SwiftData

@Model
final class Album {
    static let capacity = 30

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
                let sorted = tree.photos.sorted(by: isNewer)
                let (named, other) = sorted.reduce(into: ([Photo](), [Photo]())) { groups, photo in
                    if photo.faces.contains(where: { $0.person != nil }) {
                        groups.0.append(photo)
                    } else {
                        groups.1.append(photo)
                    }
                }
                album.photos = Array((named + other).prefix(capacity))
                album.personOrder = tree.plantedPersonIDs
                for photo in album.orderedPhotos {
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

    static func isNewer(_ a: Photo, _ b: Photo) -> Bool {
        if a.date != b.date { return (a.date ?? .distantPast) > (b.date ?? .distantPast) }
        return a.localIdentifier < b.localIdentifier
    }
}
