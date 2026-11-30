import Foundation
import RedeKit
import SwiftData
import os

struct FusionAlbumActions {
    let context: ModelContext
    let people: [Person]

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AlbertEinstein", category: "FaceAnalysis")

    struct AnalysisReport {
        var completed = 0
        var waitingForImage = 0
        var failed = 0
        var rejected = 0
        var modelError: FaceAnalyzer.ModelError?
    }

    /// Stage only the references returned by the system picker, so the polaroids can appear immediately.
    func pickedPhotos(_ ids: [String]) throws -> [Photo] {
        let started = ContinuousClock.now
        let photos = try PhotoLibrary.albumCandidates(ids, in: context)
            .filter { !$0.faces.isEmpty || $0.analysisVersion < FaceAnalyzer.analysisVersion }
        Undo.checkpointAutomaticWork(in: context)
        Self.logger.notice("ALBUM_IMPORT count=\(photos.count) elapsed=\(started.duration(to: .now).description, privacy: .public)")
        return photos
    }

    func analyzePickedPhotos(in album: Album) async throws -> AnalysisReport {
        let started = ContinuousClock.now
        let pending = album.orderedPhotos.filter { $0.analysisVersion < FaceAnalyzer.analysisVersion }
        var report = AnalysisReport()
        var rejected = Set<String>()
        defer {
            if !album.isDeleted, !rejected.isEmpty {
                let removed = album.photos.filter { rejected.contains($0.localIdentifier) && $0.faces.isEmpty }
                if !removed.isEmpty {
                    trackUndo("Retirar fotos sem pessoas") {
                        album.photos.removeAll { removed.contains($0) }
                    }
                }
            }
        }
        photos: for photo in pending {
            try Task.checkCancellation()
            guard !album.isDeleted, !photo.isDeleted, photo.albums.contains(album) else { continue }
            switch try await FaceIndex.analyzeIfNeeded(photo, in: context, read: .timedNetwork) {
            case .complete:
                report.completed += 1
                if photo.faces.isEmpty { rejected.insert(photo.localIdentifier) }
            case .waitingForImage:
                report.waitingForImage += 1
            case .failed:
                report.failed += 1
            case .modelUnavailable(let error):
                report.modelError = error
                break photos
            }
        }
        report.rejected = rejected.count
        Self.logger.notice("FACE_ALBUM_ANALYSIS total=\(pending.count) done=\(report.completed) waiting=\(report.waitingForImage) failed=\(report.failed) model=\(report.modelError?.rawValue ?? "ready", privacy: .public) elapsed=\(started.duration(to: .now).description, privacy: .public)")
        return report
    }

    func createAlbum(_ name: String, in tree: Tree, photos: [Photo]) -> Album? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !photos.isEmpty, !tree.isDeleted else { return nil }
        let added = Array(newPhotos(photos, excluding: []).prefix(Album.photoLimit))
        guard !added.isEmpty else { return nil }
        let album = Album(name: title, tree: tree)
        trackUndo("Criar rede") {
            context.insert(album)
            attach(added, to: album)
        }
        return album
    }

    @discardableResult
    func addPhotos(_ photos: [Photo], to album: Album) -> Int {
        guard !album.isDeleted else { return 0 }
        let remaining = album.remainingPhotoSlots
        guard remaining > 0 else { return 0 }
        let added = Array(newPhotos(photos, excluding: Set(album.photos.map(\.localIdentifier))).prefix(remaining))
        guard !added.isEmpty else { return 0 }
        trackUndo("Juntar fotos") { attach(added, to: album) }
        return added.count
    }

    private func newPhotos(_ photos: [Photo], excluding existingIDs: Set<String>) -> [Photo] {
        var knownIDs = existingIDs
        return photos.filter { !$0.isDeleted && knownIDs.insert($0.localIdentifier).inserted }
    }

    private func attach(_ photos: [Photo], to album: Album) {
        album.photos.append(contentsOf: photos)
        for photo in photos {
            for person in photo.faces.compactMap(\.person).sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
                album.remember(person)
            }
        }
    }

    @discardableResult
    func name(_ faces: [Face], as value: String, in album: Album, owner: Bool = false) -> Person? {
        let faces = eligible(faces, in: album)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !faces.isEmpty else { return nil }
        var result: Person?
        trackUndo("Nomear pessoa") {
            result = PeopleActions(context: context, people: people).name(faces, as: value, owner: owner)
        }
        return result
    }

    func confirm(_ faces: [Face], as person: Person, in album: Album) {
        let faces = eligible(faces, in: album)
        guard !faces.isEmpty, !person.isDeleted else { return }
        trackUndo("Confirmar pessoa") {
            PeopleActions(context: context, people: people).assign(faces, to: person)
        }
    }

    private func eligible(_ faces: [Face], in album: Album) -> [Face] {
        guard !album.isDeleted else { return [] }
        let ids = Set(album.photos.map(\.localIdentifier))
        return faces.filter { face in
            !face.isDeleted && face.person == nil && (face.photo.map { ids.contains($0.localIdentifier) } ?? false)
        }
    }

    private func trackUndo(_ name: String.LocalizationValue, _ mutation: () -> Void) {
        let manager = context.undoManager
        manager?.beginUndoGrouping()
        defer { manager?.endUndoGrouping() }
        mutation()
        context.processPendingChanges()
        manager?.setActionName(String(localized: name))
    }

    static func asks(for album: Album, people: [Person], maxFaces: Int = 8) async -> [FaceAsk] {
        let faces = album.orderedPhotos.flatMap(\.faces)
        let suggestions = await FaceIndex.albumSuggestions(faces: faces, people: people)
        if Task.isCancelled { return [] }
        let faceByID = Dictionary(uniqueKeysWithValues: faces.map { ($0.id.uuidString, $0) })
        let personByID = Dictionary(uniqueKeysWithValues: people.map { ($0.id.uuidString, $0) })
        return suggestions.compactMap { suggestion in
            let shown = Array(suggestion.faceIDs.compactMap { faceByID[$0] }.filter { $0.person == nil }.prefix(maxFaces))
            guard let first = shown.first else { return nil }
            return FaceAsk(id: first.id.uuidString, person: suggestion.personID.flatMap { personByID[$0] }, faces: shown)
        }
    }

    static func graph(for album: Album) -> AlbumGraph {
        graph(for: album.photos)
    }

    static func graph(for photos: [Photo]) -> AlbumGraph {
        let source = photos.map { photo in
            let faces = photo.faces.filter { !$0.isDeleted }
            return AlbumGraph.Photo(id: photo.localIdentifier, personIDs: Set(faces.compactMap { $0.person?.id.uuidString }),
                                    hasUnnamedFaces: faces.contains { $0.person == nil })
        }
        let owners = photos.flatMap(\.faces).compactMap(\.person).filter(\.isOwner)
        return AlbumGraph(photos: source, ownerIDs: Set(owners.map(\.id.uuidString)))
    }
}
