import CoreML
import RedeKit
import SwiftData
import UIKit
import Vision
import os

/// Finds the faces in one photo and turns each into a 512-number fingerprint. On device only (RN08).
enum FaceAnalyzer {
    /// Bump when the detector, alignment, model or filters change so existing photos are reanalyzed.
    nonisolated static let analysisVersion = 1

    struct DetectedFace: Sendable {
        let box: CGRect        // normalized, lower-left origin (Vision's convention)
        let embedding: [Float] // already L2-normalized by the model
        let side: Double       // pixels in the analyzed image, for the DEBUG FaceBench
        let alignmentMethod: FaceAlignment.Method
        /// The aligned 112×112 crop as PNG, only for the DEBUG FaceBench. The app never stores it (RN01).
        var cropPNG: Data? = nil
    }

    nonisolated enum ModelError: String, Error, Sendable {
        case missing
        case invalid
    }

    // Plain MLModel: the Xcode-generated class inherits the module's MainActor default and would run on the main thread.
    // ponytail: one shared model used serially by FaceIndex; add a lock if analysis ever runs in parallel.
    nonisolated private static let modelURL = Bundle.main.url(forResource: "AdaFace_IR18", withExtension: "mlmodelc")
    nonisolated(unsafe) private static let model = modelURL.flatMap { try? MLModel(contentsOf: $0) }

    /// The template with a lower-left origin, to match Vision points and CGContext.
    nonisolated private static let template = FaceAlignment.template.map {
        CGPoint(x: $0.x, y: FaceAlignment.size - $0.y)
    }

    /// RN07: a smaller face (in the ≤1600 px image analyzed) is mush once stretched to the model's 112 px crop, so it
    /// is never analyzed, stored or suggested. Size in pixels, not share of the photo: friends in group photos are
    /// small but sharp (a 3% share kept almost only selfies). ponytail: calibrated by eye; FaceBench prints `side`.
    nonisolated static let minSide: CGFloat = 50

    struct Analysis: Sendable {
        var faces: [DetectedFace] = []
        #if DEBUG
        var dropped: [DroppedFace] = []
        #endif

        nonisolated init() {}
    }

    #if DEBUG
    enum DropReason: String, CaseIterable, Sendable {
        case noLandmarks, noPupil, noNose, noLips, noTransform, noCrop
    }

    struct DroppedFace: Sendable {
        let box: CGRect
        let side: Double
        let reason: DropReason
        let cropPNG: Data?
    }

    /// Per-photo diagnostics, without shared counters or retained pixels between calls.
    nonisolated static func analyzeForBench(_ localIdentifier: String) async throws -> Analysis? {
        try await analyzePhoto(localIdentifier, keepCrops: true, minSide: 0)
    }
    #endif

    /// Nil when the photo can't be read right now (e.g. still in iCloud), so it is retried later.
    @concurrent
    nonisolated static func analyze(
        _ localIdentifier: String, keepCrops: Bool = false, minSide: CGFloat = FaceAnalyzer.minSide,
        read: PhotoLibrary.ImageRead = .standard
    ) async throws -> [DetectedFace]? {
        try await analyzePhoto(localIdentifier, keepCrops: keepCrops, minSide: minSide, read: read)?.faces
    }

    @concurrent
    nonisolated private static func analyzePhoto(
        _ localIdentifier: String, keepCrops: Bool, minSide: CGFloat, read: PhotoLibrary.ImageRead = .standard
    ) async throws -> Analysis? {
        guard modelURL != nil else { throw ModelError.missing }
        guard let model,
              let constraint = model.modelDescription.inputDescriptionsByName["face_image"]?.imageConstraint,
              model.modelDescription.outputDescriptionsByName["embedding"]?.type == .multiArray
        else { throw ModelError.invalid }
        guard let image = await PhotoLibrary.uprightImage(for: localIdentifier, maxSide: 1600, read: read) else { return nil }
        try Task.checkCancellation()
        let size = CGSize(width: image.width, height: image.height)
        var result = Analysis()
        // Throws "Could not create inference context" in the iOS 27 simulator, even on CPU: test faces on a device.
        // Revision 3, pinned: iOS 27's default (revision 4) returns every landmark of most faces at one point
        // outside the face, so 70% of faces could not be aligned (13/11 bench: 555 of 798, even big sharp ones).
        // ponytail: retest revision 4 on each iOS update; FaceBench's `noTransform` count shows it.
        for observation in try await DetectFaceLandmarksRequest(.revision3).perform(on: image) {
            let box = observation.boundingBox.cgRect
            let side = min(box.width * size.width, box.height * size.height)
            guard side >= minSide else { continue }
            #if DEBUG
            func drop(_ reason: DropReason) {
                guard keepCrops else { return }
                result.dropped.append(DroppedFace(
                    box: box, side: side, reason: reason,
                    cropPNG: unaligned(image, box: box).flatMap { UIImage(cgImage: $0).pngData() }
                ))
            }
            #endif
            guard let landmarks = observation.landmarks else {
                #if DEBUG
                drop(.noLandmarks)
                #endif
                continue
            }
            let regions = regions(landmarks, imageSize: size)
            guard let selection = FaceAlignment.fivePoints(regions) else {
                #if DEBUG
                switch regions.missingRegion {
                case .pupil: drop(.noPupil)
                case .nose: drop(.noNose)
                case .lips: drop(.noLips)
                case nil: assertionFailure("Missing five points without a missing region")
                }
                #endif
                continue
            }
            guard let transform = FaceAlignment.similarityTransform(from: selection.points, to: template) else {
                #if DEBUG
                drop(.noTransform)
                #endif
                continue
            }
            guard let crop = aligned(image, transform) else {
                #if DEBUG
                drop(.noCrop)
                #endif
                continue
            }
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "face_image": MLFeatureValue(cgImage: crop, constraint: constraint),
            ])
            guard let output = try await model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue
            else { continue }
            result.faces.append(DetectedFace(
                box: box,
                embedding: (0..<output.count).map { output[$0].floatValue }, // Float16 out, Float32 stored
                side: side, alignmentMethod: selection.method,
                cropPNG: keepCrops ? UIImage(cgImage: crop).pngData() : nil
            ))
        }
        return result
    }

    /// Vision only supplies the regions; RedeKit selects the five points and their fallbacks.
    nonisolated private static func regions(
        _ landmarks: FaceObservation.Landmarks2D, imageSize: CGSize
    ) -> FaceAlignment.Landmarks {
        func points(_ region: FaceObservation.Landmarks2D.Region) -> [CGPoint] {
            region.pointsInImageCoordinates(imageSize)
        }
        return FaceAlignment.Landmarks(
            leftPupil: points(landmarks.leftPupil), rightPupil: points(landmarks.rightPupil),
            leftEye: points(landmarks.leftEye), rightEye: points(landmarks.rightEye),
            noseCrest: points(landmarks.noseCrest), nose: points(landmarks.nose),
            outerLips: points(landmarks.outerLips), innerLips: points(landmarks.innerLips)
        )
    }

    #if DEBUG
    /// Unaligned diagnostic crop with 20% padding on every side, clipped to the upright image.
    nonisolated private static func unaligned(_ image: CGImage, box: CGRect) -> CGImage? {
        // Vision is lower-left; CGImage.cropping uses top-left pixel coordinates.
        let rect = CGRect(
            x: box.minX * CGFloat(image.width), y: (1 - box.maxY) * CGFloat(image.height),
            width: box.width * CGFloat(image.width), height: box.height * CGFloat(image.height)
        )
        let padded = rect.insetBy(dx: -rect.width * 0.2, dy: -rect.height * 0.2).integral
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clipped = padded.intersection(bounds)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return image.cropping(to: clipped)
    }
    #endif

    /// Warps the face into the 112×112 crop the model expects.
    nonisolated private static func aligned(_ image: CGImage, _ transform: CGAffineTransform) -> CGImage? {
        let side = Int(FaceAlignment.size)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

/// Analyzes pending photos one at a time, off the main thread, and asks "Quem é?" (RN06).
enum FaceIndex {
    private static var isRunning = false
    private static var needsAnotherPass = false

    static func analyzePending(in context: ModelContext) async {
        guard !Task.isCancelled else { return }
        guard !isRunning else {
            needsAnotherPass = true
            return
        }
        isRunning = true
        defer {
            isRunning = false
            // An import/foreground request made during a cancelled pass still needs its own pass.
            if needsAnotherPass {
                Task { await analyzePending(in: context) }
            }
        }
        repeat {
            needsAnotherPass = false
            let version = FaceAnalyzer.analysisVersion
            let photos = (try? context.fetch(FetchDescriptor<Photo>(predicate: #Predicate { $0.analysisVersion < version }))) ?? []
            for photo in photos {
                guard !Task.isCancelled else { return }
                guard isPending(photo, in: context) else { continue }
                let faces: [FaceAnalyzer.DetectedFace]?
                do {
                    faces = try await FaceAnalyzer.analyze(photo.localIdentifier)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    continue
                }
                guard !Task.isCancelled else { return }
                guard let faces else { continue }
                apply(faces, to: photo, in: context)
            }
        } while needsAnotherPass && !Task.isCancelled
    }

    /// Reanalysis updates matched objects in place and never discards a user's confirmation (RN06).
    static func apply(_ detected: [FaceAnalyzer.DetectedFace], to photo: Photo, in context: ModelContext,
                      allowingGallery: Bool = false) {
        guard isPending(photo, in: context, allowingGallery: allowingGallery) else { return }
        // Stable order also makes equal-IoU matches deterministic across fetches.
        let oldFaces = photo.faces.sorted { $0.id.uuidString < $1.id.uuidString }
        let pairs = FaceMatching.pairs(old: oldFaces.map(\.box), new: detected.map(\.box))
        let matchedOld = Set(pairs.map(\.oldIndex))
        let matchedNew = Set(pairs.map(\.newIndex))

        // Flush user changes before disabling registration, and automatic changes before enabling it.
        context.processPendingChanges()
        let undoManager = context.undoManager
        undoManager?.disableUndoRegistration()
        for pair in pairs {
            let face = oldFaces[pair.oldIndex]
            let replacement = detected[pair.newIndex]
            face.x = replacement.box.minX
            face.y = replacement.box.minY
            face.width = replacement.box.width
            face.height = replacement.box.height
            face.embedding = replacement.embedding.withUnsafeBufferPointer { Data(buffer: $0) }
        }
        for (index, face) in oldFaces.enumerated() where !matchedOld.contains(index) && face.person == nil {
            context.delete(face)
        }
        for (index, face) in detected.enumerated() where !matchedNew.contains(index) {
            context.insert(Face(box: face.box, embedding: face.embedding, photo: photo))
        }
        photo.analysisVersion = FaceAnalyzer.analysisVersion
        photo.analysisDate = .now
        context.processPendingChanges()
        undoManager?.enableUndoRegistration()
        Undo.checkpointAutomaticWork(in: context)
    }

    private static func isPending(_ photo: Photo, in context: ModelContext, allowingGallery: Bool = false) -> Bool {
        // Unsaved deletes keep modelContext. A cascade may mark the tree before marking its photos.
        photo.modelContext === context && !photo.isDeleted && photo.analysisVersion < FaceAnalyzer.analysisVersion
            && (photo.tree.map { $0.modelContext === context && !$0.isDeleted } ?? allowingGallery)
    }

    #if DEBUG
    /// `-reanalysisRepro YES`: exercises the production apply path without PhotoKit or Vision.
    /// A separate in-memory store keeps the user's trees untouched; no save is needed.
    enum ReanalysisRepro {
        static var isRequested: Bool { UserDefaults.standard.bool(forKey: "reanalysisRepro") }

        static func run() {
            do {
                let container = try ModelContainer(
                    for: Tree.self, Person.self,
                    configurations: ModelConfiguration(isStoredInMemoryOnly: true)
                )
                let context = container.mainContext
                context.autosaveEnabled = false
                let tree = Tree(name: "Repro")
                let matchedPerson = Person(name: "Matched")
                let retainedPerson = Person(name: "Retained")
                context.insert(tree)
                context.insert(matchedPerson)
                context.insert(retainedPerson)
                let photo = Photo(localIdentifier: "reanalysis-repro", date: .now,
                                  latitude: nil, longitude: nil, tree: tree)
                context.insert(photo)
                let matched = Face(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
                                   embedding: [1, 0], photo: photo)
                let retained = Face(box: CGRect(x: 0.7, y: 0.7, width: 0.2, height: 0.2),
                                    embedding: [0, 1], photo: photo)
                let removed = Face(box: CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.2),
                                   embedding: [0, 1], photo: photo)
                for face in [matched, retained, removed] { context.insert(face) }
                matched.person = matchedPerson
                retained.person = retainedPerson
                context.processPendingChanges()
                let matchedID = matched.id
                let matchedModelID = matched.persistentModelID
                let retainedID = retained.id
                let retainedBox = retained.box
                let retainedEmbedding = retained.embedding
                let removedID = removed.id
                let startedPending = photo.analysisVersion == 0

                let undo = UndoManager()
                context.undoManager = undo
                tree.name = "User edit"
                context.processPendingChanges()

                let detected = [
                    FaceAnalyzer.DetectedFace(
                        box: CGRect(x: 0.11, y: 0.11, width: 0.21, height: 0.21),
                        embedding: [0.6, 0.8], side: 100, alignmentMethod: .pupils
                    ),
                    FaceAnalyzer.DetectedFace(
                        box: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
                        embedding: [0.8, 0.6], side: 100, alignmentMethod: .pupils
                    )
                ]
                FaceIndex.apply(detected, to: photo, in: context)

                func resultIsIntact() throws -> Bool {
                    let faces = try context.fetch(FetchDescriptor<Face>())
                    let people = try context.fetchCount(FetchDescriptor<Person>())
                    let named = faces.filter { $0.person != nil }.count
                    let added = faces.filter { $0.id != matchedID && $0.id != retainedID }
                    return faces.count == 3 && photo.faces.count == 3 && named == 2
                        && matched.id == matchedID && matched.persistentModelID == matchedModelID
                        && matched.person === matchedPerson && matched.box == detected[0].box
                        && matched.embeddingValues == detected[0].embedding
                        && retained.id == retainedID && retained.person === retainedPerson
                        && retained.box == retainedBox && retained.embedding == retainedEmbedding
                        && !faces.contains { $0.id == removedID }
                        && added.count == 1 && added[0].person == nil
                        && added[0].box == detected[1].box && added[0].embeddingValues == detected[1].embedding
                        && photo.analysisVersion == FaceAnalyzer.analysisVersion
                        && people == 2
                }
                let applied = try resultIsIntact()
                let hadUndo = undo.canUndo
                undo.undo()
                context.processPendingChanges()
                let afterUndo = try resultIsIntact()
                let onlyUserEditUndone = tree.name == "Repro" && !undo.canUndo && undo.canRedo
                undo.redo()
                context.processPendingChanges()
                let afterRedo = try resultIsIntact()
                // Already-current photos must not be applied again, even if given empty detections.
                FaceIndex.apply([], to: photo, in: context)
                let skippedCurrent = try resultIsIntact()
                let faces = try context.fetch(FetchDescriptor<Face>())
                let ok = startedPending && applied && hadUndo && afterUndo && onlyUserEditUndone
                    && afterRedo && tree.name == "User edit" && skippedCurrent
                print("REANALYSIS \(ok ? "ok" : "FAILED") photos=1 faces=\(faces.count) named=\(faces.filter { $0.person != nil }.count) matched=\(applied ? 1 : 0) retained=\(faces.filter { $0.id == retainedID }.count) removed=\(faces.contains { $0.id == removedID } ? 0 : 1) added=\(faces.filter { $0.person == nil }.count) version=\(photo.analysisVersion) undo=\(afterUndo && onlyUserEditUndone) redo=\(afterRedo)")
                exit(ok ? 0 : 1)
            } catch {
                print("REANALYSIS FAILED: \(error)")
                exit(1)
            }
        }
    }
    #endif

    /// Suggestions over every face in the app: RN07 counts moments across trees.
    static func suggestions(faces: [Face], trees: [Tree]) async -> [FaceSuggestion] {
        let samples = faces.compactMap { face -> FaceSample? in
            guard let photoID = face.photo?.localIdentifier else { return nil }
            return FaceSample(
                id: face.id.uuidString, photoID: photoID, embedding: face.embeddingValues,
                personID: face.person?.id.uuidString
            )
        }
        var momentByPhotoID: [String: String] = [:]
        for tree in trees {
            for moment in tree.moments.dated {
                for photoID in moment.photoIDs { momentByPhotoID[photoID] = moment.id }
            }
        }
        return await cluster(samples, momentByPhotoID)
    }

    enum AnalysisOutcome: Equatable {
        case complete
        case waitingForImage
        case failed
        case modelUnavailable(FaceAnalyzer.ModelError)
    }

    private struct PhotoAnalysisKey: Hashable {
        let id: String
        let read: PhotoLibrary.ImageRead
    }

    private typealias PhotoAnalysis = Result<[FaceAnalyzer.DetectedFace]?, any Error>
    private static var photoAnalyses: [PhotoAnalysisKey: Task<PhotoAnalysis, Never>] = [:]
    private static var lastPhotoAnalysis: Task<PhotoAnalysis, Never>?
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AlbertEinstein", category: "FaceAnalysis")

    static func analyzeIfNeeded(
        _ photo: Photo, in context: ModelContext, read: PhotoLibrary.ImageRead = .standard
    ) async throws -> AnalysisOutcome {
        try Task.checkCancellation()
        guard isPending(photo, in: context, allowingGallery: true) else {
            return photo.analysisVersion >= FaceAnalyzer.analysisVersion ? .complete : .waitingForImage
        }
        let key = PhotoAnalysisKey(id: photo.localIdentifier, read: read)
        let previous = photoAnalyses[key]
        let job: Task<PhotoAnalysis, Never>
        if let previous {
            job = previous
        } else {
            let tail = lastPhotoAnalysis
            job = Task {
                _ = await tail?.value
                guard !Task.isCancelled, isPending(photo, in: context, allowingGallery: true) else { return .success(nil) }
                do { return .success(try await FaceAnalyzer.analyze(key.id, read: read)) }
                catch { return .failure(error) }
            }
            lastPhotoAnalysis = job
            photoAnalyses[key] = job
        }
        defer {
            if previous == nil { photoAnalyses[key] = nil }
            if photoAnalyses.isEmpty { lastPhotoAnalysis = nil }
        }
        let result = await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            // Local reads belong to the library scan. A timed read may also have an album caller.
            if read == .local { job.cancel() }
        }
        try Task.checkCancellation()
        if photo.analysisVersion >= FaceAnalyzer.analysisVersion { return .complete }
        switch result {
        case .success(let faces?):
            apply(faces, to: photo, in: context, allowingGallery: true)
            return photo.analysisVersion >= FaceAnalyzer.analysisVersion ? .complete : .waitingForImage
        case .success(nil), .failure(is CancellationError):
            return .waitingForImage
        case .failure(let modelError as FaceAnalyzer.ModelError):
            return .modelUnavailable(modelError)
        case .failure(let error):
            let diagnostic = error as NSError
            logger.error("FACE_ANALYSIS domain=\(diagnostic.domain, privacy: .public) code=\(diagnostic.code)")
            return .failed
        }
    }

    static func gallerySuggestions(faces: [Face], people: [Person]) async -> [FaceSuggestion] {
        let seeds = people.flatMap { person in
            person.faces
                .filter { $0.photo != nil }
                .sorted { ($0.photo?.date ?? .distantPast) > ($1.photo?.date ?? .distantPast) }
                .prefix(8)
        }
        let samples = (faces + seeds).compactMap { face -> FaceSample? in
            guard let photo = face.photo, !photo.isDeleted else { return nil }
            return FaceSample(id: face.id.uuidString, photoID: photo.localIdentifier,
                              embedding: face.embeddingValues, personID: face.person?.id.uuidString)
        }
        let photos = Dictionary(faces.compactMap(\.photo).map { ($0.localIdentifier, $0) },
                                uniquingKeysWith: { first, _ in first })
        let stamps = photos.values.compactMap { photo in
            photo.date.map { date in PhotoStamp(
                id: photo.localIdentifier, date: date,
                coordinate: photo.latitude.flatMap { lat in photo.longitude.map { Coordinate(latitude: lat, longitude: $0) } }
            ) }
        }
        return await clusterGallery(samples, stamps: stamps)
    }

    @concurrent
    nonisolated private static func clusterGallery(_ samples: [FaceSample], stamps: [PhotoStamp]) async -> [FaceSuggestion] {
        let moments = MomentGrouping.group(stamps)
        let index = Dictionary(uniqueKeysWithValues: moments.flatMap { moment in
            moment.photoIDs.map { ($0, moment.id) }
        })
        return FaceClustering.suggestions(for: samples, momentByPhotoID: index)
    }

    static func albumSuggestions(faces: [Face], people: [Person]) async -> [FaceSuggestion] {
        let seeds = people.flatMap(\.faces).filter { $0.person != nil }
        let samples = (faces.filter { $0.person == nil } + seeds).compactMap { face -> FaceSample? in
            guard let photo = face.photo else { return nil }
            return FaceSample(
                id: face.id.uuidString, photoID: photo.localIdentifier, embedding: face.embeddingValues,
                personID: face.person?.id.uuidString
            )
        }
        // Each distinct photo counts here, even when the photos were taken in the same moment.
        return await cluster(samples, [:], minPhotos: 2)
    }
    @concurrent
    nonisolated private static func cluster(
        _ samples: [FaceSample], _ moments: [String: String], minPhotos: Int = FaceClustering.minPhotosForNewPerson
    ) async -> [FaceSuggestion] {
        FaceClustering.suggestions(for: samples, momentByPhotoID: moments, minPhotos: minPhotos)
    }
}
