import SwiftData
import UIKit
import os

/// RN10: shake to undo any in-app change. SwiftUI's `isUndoEnabled` falls short three times, so it is wired by hand:
/// - SwiftUI swaps in each sheet's own undo manager, so a tree planted from a sheet was undoable nowhere;
/// - UIKit only offers "Desfazer" for the first responder, and SwiftUI leaves none;
/// - SwiftData can't undo past a save: the undone delete or edit shows on screen but never reaches the store
///   (check: `-cascadeRepro undoAfterSave` prints persisted trees=0). So nothing is saved while it can still be
///   undone: a minute after the last change, or when the app goes to the background, it is saved and its undo ends.
enum Undo {
    static let manager = UndoManager()
    private static let window = Duration.seconds(60)
    // Outside the user's undo window: at most six checkpoints/minute and ten seconds of analysis at risk.
    private static let checkpointInterval = Duration.seconds(10)
    private static let retryInterval = Duration.seconds(10)
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AlbertEinstein", category: "Persistence")
    private static var pendingSave: Task<Void, Never>?
    private static var lastSave: ContinuousClock.Instant?
    private static var isSaving = false
    private(set) static var isSessionOnly = false

    static let container: ModelContainer? = {
        let container: ModelContainer
        do {
            #if DEBUG
            if let configuration = FusionPreview.storeConfiguration {
                container = try ModelContainer(for: Tree.self, Person.self, configurations: configuration)
            } else {
                container = try ModelContainer(for: Tree.self, Person.self)
            }
            #else
            container = try ModelContainer(for: Tree.self, Person.self)
            #endif
        } catch {
            logger.error("Could not open persistent store: \(error, privacy: .public)")
            isSessionOnly = true
            do {
                container = try ModelContainer(
                    for: Tree.self, Person.self,
                    configurations: ModelConfiguration(isStoredInMemoryOnly: true)
                )
            } catch {
                logger.fault("Could not open in-memory store: \(error, privacy: .public)")
                return nil
            }
        }
        container.mainContext.undoManager = manager
        container.mainContext.autosaveEnabled = false
        for name: Notification.Name in [.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(forName: name, object: manager, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard !isSaving, manager.canUndo || manager.canRedo else { return }
                    saveLater(after: window)
                }
            }
        }
        return container
    }()

    static func save() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let container else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try container.mainContext.save()
            lastSave = .now
            manager.removeAllActions()
        } catch {
            logger.error("Could not save changes; retrying in 10 seconds: \(error, privacy: .public)")
            saveLater(after: retryInterval)
        }
    }

    static func checkpointAutomaticWork(in context: ModelContext) {
        guard let container, context === container.mainContext else { return }
        context.processPendingChanges()
        // canUndo || canRedo implies a scheduled save, including after undo/redo; never shorten that window.
        if manager.canUndo || manager.canRedo {
            if pendingSave == nil { saveLater(after: window) }
            return
        }
        guard pendingSave == nil else { return }
        if let lastSave {
            let remaining = checkpointInterval - lastSave.duration(to: .now)
            if remaining > .zero {
                saveLater(after: remaining, preservingUndo: true)
                return
            }
        }
        save()
    }

    private static func saveLater(after delay: Duration, preservingUndo: Bool = false) {
        pendingSave?.cancel()
        pendingSave = Task {
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard !Task.isCancelled else { return }
            if preservingUndo {
                // User edits may still be pending registration when the automatic timer fires.
                pendingSave = nil
                if let context = container?.mainContext { checkpointAutomaticWork(in: context) }
            } else {
                save()
            }
        }
    }
}

extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        #if DEBUG
        if FusionPreview.isEnabled {
            if motion == .motionShake { NotificationCenter.default.post(name: .fusionDeviceDidShake, object: nil) }
            return super.motionEnded(motion, with: event)
        }
        #endif
        var top = rootViewController
        while let presented = top?.presentedViewController { top = presented }
        let undo = Undo.manager
        // A focused text field has UIKit's own "Desfazer Digitação"; an open alert means one question at a time.
        guard motion == .motionShake, undo.canUndo || undo.canRedo, !(top is UIAlertController), !hasFirstResponder else {
            return super.motionEnded(motion, with: event)
        }
        let redo = !undo.canUndo
        let alert = UIAlertController(title: redo ? undo.redoMenuItemTitle : undo.undoMenuItemTitle, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancelar"), style: .cancel))
        alert.addAction(UIAlertAction(title: redo ? String(localized: "Refazer") : String(localized: "Desfazer"), style: .default) { _ in
            if redo { undo.redo() } else { undo.undo() }
        })
        top?.present(alert, animated: true)
    }

    private var hasFirstResponder: Bool {
        FirstResponder.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.reportFirstResponder), to: nil, from: nil, for: nil)
        return FirstResponder.found?.isFirstResponder == true
    }
}

private enum FirstResponder {
    static weak var found: UIResponder?
}

extension UIResponder {
    @objc fileprivate func reportFirstResponder() { FirstResponder.found = self }
}
