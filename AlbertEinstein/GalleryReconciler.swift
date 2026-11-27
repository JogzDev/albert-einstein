import CoreGraphics
import Foundation
import SwiftData
import os

/// RN01: disappearance is only evidence of deletion when the whole library is readable.
enum GalleryReconciler {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AlbertEinstein", category: "Gallery")

    static func reconcile(in context: ModelContext) async {
        do {
            var descriptor = FetchDescriptor<Photo>()
            descriptor.propertiesToFetch = [\.localIdentifier]
            // Snapshot only IDs for PhotoKit. Models and the unsaved user edits stay on MainActor.
            let photos = try context.fetch(descriptor)
            guard !photos.isEmpty, !Task.isCancelled else { return }
            let ids = photos.map(\.localIdentifier)
            guard let missing = await PhotoLibrary.missingIdentifiers(in: ids),
                  !missing.isEmpty, !Task.isCancelled, PhotoLibrary.hasFullAccess else { return }
            // A user can delete/move/undo during the fetch. Remove only these still-live references.
            let removed = photos.filter {
                $0.modelContext === context && !$0.isDeleted && missing.contains($0.localIdentifier)
            }
            guard !removed.isEmpty else { return }
            context.processPendingChanges()
            let undoManager = context.undoManager
            undoManager?.disableUndoRegistration()
            for photo in removed { context.delete(photo) } // Faces cascade; named people survive.
            context.processPendingChanges()
            undoManager?.enableUndoRegistration()
            Undo.checkpointAutomaticWork(in: context)
        } catch {
            logger.error("Could not reconcile library references: \(error, privacy: .public)")
        }
    }

    static func refresh(in context: ModelContext) async {
        await reconcile(in: context)
        guard !Task.isCancelled else { return }
        await FaceIndex.analyzePending(in: context)
    }
}

#if DEBUG
/// Simulator: add JPEGs with simctl, grant full or select limited access, then launch with
/// `-galleryRepro YES`. Pass `-galleryRealID <id>` to test an asset outside the limited selection.
/// `-galleryReproCount 5000` exercises a large batch; `-galleryReproWaitForChange YES` waits for addmedia.
/// Uses a separate in-memory store, never the user's trees. No save, and no Vision required.
enum GalleryRepro {
    static var isRequested: Bool { UserDefaults.standard.bool(forKey: "galleryRepro") }

    static func run() async {
        _ = await PhotoLibrary.requestAccess()
        var realID = UserDefaults.standard.string(forKey: "galleryRealID")
        if realID == nil { realID = await PhotoLibrary.firstIdentifierForRepro() }
        guard let realID else {
            print("GALLERY failed: add a JPEG and grant access, or pass -galleryRealID")
            exit(1)
        }
        do {
            let container = try ModelContainer(for: Tree.self, Person.self,
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let context = container.mainContext
            context.autosaveEnabled = false
            let tree = Tree(name: "Repro")
            let person = Person(name: "Keep me")
            context.insert(tree)
            context.insert(person)
            let fakeID = "gallery-repro-missing-\(UUID().uuidString)"
            let count = max(2, UserDefaults.standard.integer(forKey: "galleryReproCount"))
            let idsToInsert = [realID, fakeID] + (2..<count).map { "\(fakeID)-\($0)" }
            for id in idsToInsert {
                let photo = Photo(localIdentifier: id, date: .now, latitude: nil, longitude: nil, tree: tree)
                context.insert(photo)
                guard id == realID || id == fakeID else { continue }
                let face = Face(box: .zero, embedding: [1, 0], photo: photo)
                if id == fakeID { face.person = person }
                context.insert(face)
            }
            context.processPendingChanges()
            let undo = UndoManager()
            context.undoManager = undo
            tree.name = "User edit"
            context.processPendingChanges()

            if UserDefaults.standard.bool(forKey: "galleryReproWaitForChange") {
                var changes = PhotoLibrary.changes().makeAsyncIterator()
                _ = await changes.next() // Initial reconciliation signal, not a PhotoKit callback.
                _ = await PhotoLibrary.firstIdentifierForRepro() // Establish an observed fetch.
                print("GALLERY waiting for a PhotoKit change; addmedia now")
                _ = await changes.next()
                print("GALLERY received PhotoKit change")
            }
            await GalleryReconciler.reconcile(in: context)
            let ids = try context.fetch(FetchDescriptor<Photo>()).map(\.localIdentifier)
            let faces = try context.fetchCount(FetchDescriptor<Face>())
            let people = try context.fetchCount(FetchDescriptor<Person>())
            print("GALLERY access=\(PhotoLibrary.accessForRepro) realID=\(realID)")
            print("GALLERY real=\(ids.contains(realID)) invented=\(ids.filter { $0 != realID }.count) photos=\(ids.count) faces=\(faces) people=\(people) undo=\(undo.canUndo)")
            undo.undo()
            context.processPendingChanges()
            let afterUndo = try context.fetchCount(FetchDescriptor<Photo>())
            let expected = PhotoLibrary.hasFullAccess ? 1 : count
            let expectedFaces = PhotoLibrary.hasFullAccess ? 1 : 2
            let ok = ids.contains(realID) && ids.count == expected && faces == expectedFaces && people == 1
                && tree.name == "Repro" && afterUndo == expected
            print("GALLERY \(ok ? "ok" : "FAILED") afterUndo photos=\(afterUndo) tree=\(tree.name)")
            exit(ok ? 0 : 1)
        } catch {
            print("GALLERY failed: \(error)")
            exit(1)
        }
    }
}
#endif
