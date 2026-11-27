#if DEBUG
import CoreGraphics
import Foundation
import SwiftData

/// Dev-only check for `ModelContext.deleteTree`: launch with `-cascadeRepro YES` (prints "CASCADE ok") or
/// `-cascadeRepro raw` (plain `delete`, which must crash). Plants a tree with faces, relaunches the store, and
/// deletes from an undo-enabled main context whose objects are all still unloaded, like a fresh app launch.
/// `-cascadeRepro undoAfterSave` checks whether SwiftData can undo past a save (see `Undo`).
// ponytail: dev harness only; delete before V2 together with DemoTree and FaceBench.
enum CascadeRepro {
    @MainActor static func runIfRequested() {
        guard let mode = UserDefaults.standard.string(forKey: "cascadeRepro") else { return }
        let url = URL.temporaryDirectory.appending(path: "cascade-\(UUID().uuidString).store")
        let first = ModelContext(try! ModelContainer(for: Tree.self, Person.self, configurations: ModelConfiguration(url: url)))
        let tree = Tree(name: "R")
        first.insert(tree)
        for index in 0..<20 {
            let photo = Photo(localIdentifier: "p\(index)", date: .now, latitude: nil, longitude: nil, tree: tree)
            first.insert(photo)
            if index.isMultiple(of: 2) { first.insert(Face(box: .zero, embedding: [1, 0], photo: photo)) }
        }
        try! first.save()

        let relaunched = try! ModelContainer(for: Tree.self, Person.self, configurations: ModelConfiguration(url: url))
        let context = relaunched.mainContext
        context.autosaveEnabled = false
        context.undoManager = UndoManager()
        let fetched = try! context.fetch(FetchDescriptor<Tree>()).first!
        // `Undo` keeps changes unsaved while undoable because of this: trees=0 means SwiftData still can't undo
        // past a save (an edit fails the same way, checked on iOS 26.2 on 12/11). trees=1 would allow autosave again.
        if mode == "undoAfterSave" {
            context.deleteTree(fetched)
            try! context.save()
            context.undoManager!.undo()
            try! context.save()
            print("UNDO persisted trees=\(try! ModelContext(relaunched).fetchCount(FetchDescriptor<Tree>()))")
            exit(0)
        }
        if mode == "raw" { context.delete(fetched) } else { context.deleteTree(fetched) }
        try! context.save()
        let left = try! context.fetchCount(FetchDescriptor<Photo>()) + context.fetchCount(FetchDescriptor<Face>())
        print(left == 0 ? "CASCADE ok" : "CASCADE failed: \(left) photos and faces left")
        exit(0)
    }
}
#endif
