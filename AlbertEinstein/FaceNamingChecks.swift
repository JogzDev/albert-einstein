#if DEBUG
import RedeKit
import SwiftData
import UIKit

/// Opt-in synthetic regression checks, using the same card selection and assignment as the UI.
enum FaceNamingChecks {
    static func runIfRequested() async {
        guard UserDefaults.standard.bool(forKey: "demoFaceChecks") else { return }
        do {
            let container = try ModelContainer(for: Tree.self, Person.self,
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let context = container.mainContext
            let manager = UndoManager()
            manager.groupsByEvent = false
            context.autosaveEnabled = false
            context.undoManager = manager
            manager.disableUndoRegistration()
            let tree = Tree(name: "Synthetic"), owner = Person(name: "Eu")
            owner.isOwner = true
            context.insert(tree)
            context.insert(owner)
            for index in 0..<11 {
                let photo = Photo(localIdentifier: "synthetic-naming-\(index)", date: .now,
                                  latitude: nil, longitude: nil, tree: tree)
                context.insert(photo)
                let face = Face(box: CGRect(x: 0, y: 0, width: 0.2, height: 0.2), embedding: [1, 0], photo: photo)
                context.insert(face)
                if index == 0 { face.person = owner }
            }
            context.processPendingChanges()
            manager.enableUndoRegistration()
            let faces = try context.fetch(FetchDescriptor<Face>())
            let suggestions = await FaceIndex.suggestions(faces: faces, trees: [tree])
            let asks = FaceAsk.make(suggestions: suggestions, faces: faces, people: [owner], tree: tree)
            precondition(asks.count == 1 && asks[0].person == owner && asks[0].faces.count == 8)
            let included = Array(asks[0].faces.dropFirst())
            PeopleActions(context: context, people: [owner]).assign(included, to: owner)
            context.processPendingChanges()
            precondition(owner.faces.count == 8)
            precondition(asks[0].faces[0].person == nil)
            precondition(faces.count { $0.person == nil } == 3)
            let remaining = await FaceIndex.suggestions(faces: faces, trees: [tree])
            precondition(remaining.count == 1 && remaining[0].faceIDs.count == 3)
            manager.undo()
            context.processPendingChanges()
            precondition(owner.faces.count == 1 && faces.count { $0.person == nil } == 10)
            manager.redo()
            context.processPendingChanges()
            precondition(owner.faces.count == 8)
            print("FACE_NAMING_CHECKS passed shown=8 confirmed=7 excluded=1 remaining=3 undoPending=10 redoNamed=8")
        } catch {
            preconditionFailure("FACE_NAMING_CHECKS could not create synthetic store")
        }
    }
}
#endif
