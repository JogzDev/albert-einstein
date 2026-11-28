import Foundation
import RedeKit
import SwiftData

/// Shared mutations keep the sheet and the tree's naming ritual in the same undo group.
struct PeopleActions {
    let context: ModelContext
    let people: [Person]

    func assign(_ faces: [Face], to person: Person) {
        context.undoManager?.beginUndoGrouping()
        // An explicit choice can also correct a previously named face. Only the supplied faces change.
        for face in faces where face.person != person {
            face.person = person
            for album in face.photo?.albums ?? [] { album.remember(person) }
        }
        context.processPendingChanges()
        context.undoManager?.endUndoGrouping()
    }

    func unassign(_ face: Face) {
        guard face.person != nil else { return }
        context.undoManager?.beginUndoGrouping()
        face.person = nil
        context.undoManager?.endUndoGrouping()
    }

    @discardableResult
    func name(_ faces: [Face], as value: String, owner: Bool = false) -> Person? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !faces.isEmpty else { return nil }
        context.undoManager?.beginUndoGrouping()
        let person = people.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            ?? Person(name: name)
        if person.modelContext == nil { context.insert(person) }
        assign(faces, to: person)
        if owner { setOwner(person.id) }
        context.undoManager?.endUndoGrouping()
        return person
    }

    @discardableResult
    func rename(_ person: Person, to value: String, allowMerge: Bool = true) -> Bool {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !person.isDeleted else { return false }
        let existing = people.first { $0.id != person.id && !$0.isDeleted && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        guard allowMerge || existing == nil else { return false }
        context.undoManager?.beginUndoGrouping()
        if let existing {
            for face in person.faces { face.person = existing }
            existing.isOwner = existing.isOwner || person.isOwner
            for tree in (try? context.fetch(FetchDescriptor<Tree>())) ?? [] {
                if tree.plantedPersonIDs.contains(person.id.uuidString) {
                    tree.plantedPersonIDs = tree.plantedPersonIDs.map { $0 == person.id.uuidString ? existing.id.uuidString : $0 }
                        .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                }
            }
            context.delete(person)
        } else {
            person.name = name
        }
        context.processPendingChanges()
        context.undoManager?.setActionName(String(localized: "Renomear"))
        context.undoManager?.endUndoGrouping()
        return true
    }

    func plant(_ person: Person, in tree: Tree) {
        guard !person.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !tree.plantedPersonIDs.contains(person.id.uuidString),
              person.faces.contains(where: { $0.photo?.tree == tree }) else { return }
        context.undoManager?.beginUndoGrouping()
        tree.plantedPersonIDs.append(person.id.uuidString)
        context.processPendingChanges()
        context.undoManager?.setActionName(String(localized: "Plantar pessoa"))
        context.undoManager?.endUndoGrouping()
    }

    func uproot(_ person: Person, from tree: Tree) {
        guard !person.isOwner, tree.plantedPersonIDs.contains(person.id.uuidString) else { return }
        context.undoManager?.beginUndoGrouping()
        tree.plantedPersonIDs.removeAll { $0 == person.id.uuidString }
        context.processPendingChanges()
        context.undoManager?.setActionName(String(localized: "Tirar raiz"))
        context.undoManager?.endUndoGrouping()
    }

    func setOwner(_ id: UUID?) {
        context.undoManager?.beginUndoGrouping()
        // Fetch also includes a person inserted by name() in this same group.
        for person in (try? context.fetch(FetchDescriptor<Person>())) ?? people {
            person.isOwner = person.id == id
        }
        // Include this mutation in the same undo group as choosing the owner.
        if let id {
            for tree in (try? context.fetch(FetchDescriptor<Tree>())) ?? [] {
                if !tree.plantedPersonIDs.contains(id.uuidString) { tree.plantedPersonIDs.append(id.uuidString) }
            }
        }
        context.processPendingChanges()
        context.undoManager?.endUndoGrouping()
    }
}

struct FaceAsk: Identifiable {
    let id: String
    let person: Person?
    /// Naming confirms only the faces displayed on this card (RN06).
    let faces: [Face]

    static func make(suggestions: [FaceSuggestion], faces: [Face], people: [Person], tree: Tree) -> [FaceAsk] {
        let faceByID = Dictionary(uniqueKeysWithValues: faces.map { ($0.id.uuidString, $0) })
        let personByID = Dictionary(uniqueKeysWithValues: people.map { ($0.id.uuidString, $0) })
        return suggestions.compactMap { suggestion in
            let shown = suggestion.faceIDs.compactMap { faceByID[$0] }
                .filter { $0.person == nil }
                .sorted { ($0.photo?.tree == tree ? 0 : 1) < ($1.photo?.tree == tree ? 0 : 1) }
                .prefix(8)
            guard let id = suggestion.faceIDs.first,
                  shown.contains(where: { $0.photo?.tree == tree }) else { return nil }
            return FaceAsk(id: id, person: suggestion.personID.flatMap { personByID[$0] }, faces: Array(shown))
        }
    }
}
