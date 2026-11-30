import BackgroundTasks
import Foundation
import os
import SwiftData

/// A user-enabled, resumable pass over the photos accessible through PhotoKit.
@Observable
final class GalleryHunt {
    static let shared = GalleryHunt()
    private static let batchSize = 1_000
    private static let retryLimit = 150
    private static let networkRetryLimit = 12
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AlbertEinstein", category: "GalleryHunt")

    private(set) var enabled = false
    private(set) var isRunning = false
    private(set) var checked = 0
    private(set) var total = 0
    private(set) var analyzed = 0
    private(set) var waiting = 0
    private(set) var revision = 0
    private(set) var needsAccess = false
    private(set) var failed = false
    private(set) var finishedLibrary = false
    private(set) var interrupted = false

    private var task: Task<Void, Never>?
    private var pendingIdentifier: String?
    private var backgroundTask: BGContinuedProcessingTask?
    private var requestedAccess = false
    private var isForeground = false
    private var retryOffset = 0

    func start(in context: ModelContext) async {
        guard !isRunning, !requestedAccess else { return }
        requestedAccess = true
        defer { requestedAccess = false }
        needsAccess = !(await PhotoLibrary.requestAccess())
        guard !needsAccess else { return }
        let continueInForeground = interrupted
        interrupted = false
        enabled = true
        if continueInForeground || !submitContinuedSearch(in: context) { begin(in: context) }
    }

    func activate() {
        isForeground = true
    }

    func suspend() {
        isForeground = false
        if pendingIdentifier == nil, backgroundTask == nil { task?.cancel() }
    }

    func stop() {
        interrupted = false
        cancelSearch()
        if let backgroundTask {
            backgroundTask.updateTitle(backgroundTask.title, subtitle: String(localized: "Busca pausada"))
            finishBackground(backgroundTask, success: true)
        }
    }

    private func cancelSearch() {
        enabled = false
        if let pendingIdentifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pendingIdentifier)
            self.pendingIdentifier = nil
            isRunning = task != nil
        }
        task?.cancel()
    }

    func refresh(in context: ModelContext) {
        let version = FaceAnalyzer.analysisVersion
        analyzed = (try? context.fetchCount(FetchDescriptor<Photo>(predicate: #Predicate { $0.analysisVersion >= version }))) ?? analyzed
        waiting = (try? context.fetchCount(FetchDescriptor<Photo>(predicate: #Predicate { $0.analysisVersion < version }))) ?? waiting
    }

    private func submitContinuedSearch(in context: ModelContext) -> Bool {
        guard let bundle = Bundle.main.bundleIdentifier,
              let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
              identifiers.contains(bundle + ".galleryScan.*") else { return false }
        let identifier = bundle + ".galleryScan." + UUID().uuidString
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] rawTask in
            MainActor.assumeIsolated {
                guard let self, self.pendingIdentifier == identifier, self.enabled,
                      let continued = rawTask as? BGContinuedProcessingTask else {
                    rawTask.setTaskCompleted(success: false)
                    return
                }
                self.pendingIdentifier = nil
                self.begin(in: context, background: continued)
            }
        }
        guard registered else { return false }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: String(localized: "Procurando pessoas"),
            subtitle: String(localized: "Analisando as fotos da sua Galeria")
        )
        request.strategy = .fail
        pendingIdentifier = identifier
        do {
            try scheduler.submit(request)
            isRunning = true
            checked = 0
            total = 0
            return true
        } catch {
            pendingIdentifier = nil
            return false
        }
    }

    private func begin(in context: ModelContext, background: BGContinuedProcessingTask? = nil) {
        guard task == nil else {
            background?.setTaskCompleted(success: false)
            return
        }
        isRunning = true
        failed = false
        finishedLibrary = false
        checked = 0
        total = 0
        backgroundTask = background
        let work = Task(priority: .utility) {
            do {
                try await scan(in: context, progress: background?.progress)
            } catch is CancellationError {
                // The next pass starts at the photos whose analysis version is still pending.
            } catch {
                failed = true
                let failure = error as NSError
                Self.logger.error("Scan failed: \(failure.domain, privacy: .public) code \(failure.code)")
            }

            refresh(in: context)
            revision += 1
            if !Task.isCancelled {
                Self.logger.notice("Scan ended at \(self.checked)/\(self.total) with \(self.waiting) photos pending")
            }
            finishBackground(background, success: !Task.isCancelled && !failed && !needsAccess)
            task = nil
            isRunning = false
        }
        task = work
        background?.expirationHandler = { [weak self, weak background] in
            Task { @MainActor in
                guard let self, let background, background === self.backgroundTask else { return }
                self.interrupted = self.enabled
                self.cancelSearch()
                Self.logger.notice("iOS ended search at \(self.checked)/\(self.total)")
                if !self.isForeground { Undo.save() }
                self.finishBackground(background, success: false)
            }
        }
    }

    private func finishBackground(_ task: BGContinuedProcessingTask?, success: Bool) {
        guard let task, task === backgroundTask else { return }
        task.expirationHandler = nil
        task.setTaskCompleted(success: success)
        backgroundTask = nil
    }

    private func scan(in context: ModelContext, progress: Progress?) async throws {
        if PhotoLibrary.hasFullAccess { await GalleryReconciler.reconcile(in: context) }
        try Task.checkCancellation()
        let version = FaceAnalyzer.analysisVersion
        var pending = FetchDescriptor<Photo>(
            predicate: #Predicate { $0.analysisVersion < version },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        let pendingCount = try context.fetchCount(pending)
        if retryOffset >= pendingCount { retryOffset = 0 }
        pending.fetchOffset = retryOffset
        pending.fetchLimit = Self.retryLimit
        let retry = try context.fetch(pending).map(\.localIdentifier)
        var descriptor = FetchDescriptor<Photo>()
        descriptor.propertiesToFetch = [\.localIdentifier]
        let known = Set(try context.fetch(descriptor).map(\.localIdentifier))
        let limit = Self.batchSize - retry.count
        let assets = await PhotoLibrary.unseenImages(excluding: known, limit: limit)
        try Task.checkCancellation()
        guard let assets else {
            needsAccess = !PhotoLibrary.canRead
            failed = !needsAccess
            return
        }
        let work = assets.map(\.id) + retry
        let unseen = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        total = work.count
        Self.logger.notice("Scan prepared \(self.total) photos, including \(retry.count) pending")
        progress?.totalUnitCount = Int64(total + 1)
        progress?.completedUnitCount = 1 // Candidate selection is complete.
        defer { if !work.isEmpty { Undo.checkpointAutomaticWork(in: context) } }
        var unread = false
        for (index, id) in work.enumerated() {
            try Task.checkCancellation()
            guard PhotoLibrary.canRead else {
                needsAccess = true
                return
            }
            let photo = try PhotoLibrary.indexReference(id, asset: unseen[id], in: context)
            if let photo {
                // A cloud download can stall the batch. Give a few retries time on the foreground.
                let canDownload = isForeground && index >= assets.count && index - assets.count < Self.networkRetryLimit
                let read: PhotoLibrary.ImageRead = canDownload ? .timedNetwork : .local
                if canDownload { retryOffset += 1 }
                if try await FaceIndex.analyzeIfNeeded(photo, in: context, read: read) != .complete { unread = true }
            }
            let inspected = index + 1
            progress?.completedUnitCount = Int64(inspected + 1)
            if inspected == 1 || inspected.isMultiple(of: 10) || inspected == total {
                checked = inspected
            }
            if inspected.isMultiple(of: 40) {
                refresh(in: context)
                revision += 1
            }
        }
        finishedLibrary = !unread && assets.count < limit && pendingCount <= retry.count
    }
}
