#if DEBUG
import SwiftData
import UIKit

/// Opt-in checks for the demo, never part of the release interface.
enum RootDemoChecks {
    static func scheduleShakeIfRequested() {
        guard UserDefaults.standard.bool(forKey: "demoShakeAfterPlant") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2500))
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.motionEnded(.motionShake, with: nil)
        }
    }

    static func verifyMutations() {
        guard UserDefaults.standard.bool(forKey: "demoRootChecks") else { return }
        do {
            let container = try ModelContainer(for: Tree.self, Person.self,
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let context = container.mainContext
            let manager = UndoManager(); manager.groupsByEvent = false
            context.undoManager = manager; context.autosaveEnabled = false
            manager.disableUndoRegistration()
            let tree = Tree(name: "check"), person = Person(name: "check")
            context.insert(tree); context.insert(person)
            let photo = Photo(localIdentifier: "synthetic-check", date: .now, latitude: nil, longitude: nil, tree: tree)
            context.insert(photo)
            let face = Face(box: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), embedding: [1], photo: photo)
            context.insert(face); face.person = person
            context.processPendingChanges(); manager.enableUndoRegistration()
            let actions = PeopleActions(context: context, people: [person])
            actions.plant(person, in: tree); context.processPendingChanges()
            precondition(tree.plantedPersonIDs == [person.id.uuidString])
            manager.undo(); context.processPendingChanges()
            precondition(tree.plantedPersonIDs.isEmpty)
            manager.redo(); context.processPendingChanges()
            precondition(tree.plantedPersonIDs == [person.id.uuidString])
            actions.uproot(person, from: tree); context.processPendingChanges()
            precondition(tree.plantedPersonIDs.isEmpty)
            manager.undo(); context.processPendingChanges()
            precondition(tree.plantedPersonIDs == [person.id.uuidString])
            actions.setOwner(person.id); context.processPendingChanges()
            actions.uproot(person, from: tree); context.processPendingChanges()
            precondition(person.isOwner && tree.plantedPersonIDs == [person.id.uuidString])
            print("ROOT_CHECKS passed: plant undo redo uproot undo owner-protection")
        } catch { preconditionFailure("ROOT_CHECKS \(error)") }
    }
}
#endif
