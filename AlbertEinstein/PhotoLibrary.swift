import Photos
import RedeKit
import SwiftData
import UIKit

/// The only place that talks to PhotoKit.
enum PhotoLibrary {
    nonisolated static var hasFullAccess: Bool {
        PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
    }

    /// Keep observing while a tree or a moment is open too. Coalesce bursts without losing a retry.
    nonisolated static func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // Only full access can remove anything (RN01). Touching PhotoKit before that would bring up
            // the permission prompt at launch, or the limited-library alert on every launch.
            // ponytail: access granted mid-session starts observing on the next launch; foregrounding still reconciles.
            if hasFullAccess {
                let observer = PhotoLibraryObserver(continuation)
                PHPhotoLibrary.shared().register(observer)
                continuation.onTermination = { _ in PHPhotoLibrary.shared().unregisterChangeObserver(observer) }
            }
            continuation.yield(()) // Reconcile on launch, after registration so there is no observation gap.
        }
    }

    /// One metadata-only batch, off MainActor even with the app's default actor isolation.
    /// Nil means absence cannot be interpreted as deletion (limited, denied, or access changed mid-fetch).
    @concurrent
    nonisolated static func missingIdentifiers(in ids: [String]) async -> Set<String>? {
        // An unavailable library (iCloud account switch, restore) would make every photo look deleted.
        guard hasFullAccess, PHPhotoLibrary.shared().unavailabilityReason == nil else { return nil }
        #if DEBUG
        let started = Date.now
        assert(!Thread.isMainThread)
        #endif
        let options = PHFetchOptions()
        options.includeHiddenAssets = true // Hiding a photo in Photos is not deleting it.
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
        var missing = Set(ids)
        assets.enumerateObjects { asset, _, _ in missing.remove(asset.localIdentifier) }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "galleryRepro") {
            print("GALLERY batch=\(ids.count) ms=\(Int(Date.now.timeIntervalSince(started) * 1000))")
        }
        #endif
        guard hasFullAccess, PHPhotoLibrary.shared().unavailabilityReason == nil else { return nil }
        return missing
    }

    #if DEBUG
    @concurrent
    nonisolated static func firstIdentifierForRepro() async -> String? {
        let options = PHFetchOptions()
        options.fetchLimit = 1
        return PHAsset.fetchAssets(with: .image, options: options).firstObject?.localIdentifier
    }

    static var accessForRepro: String {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: "authorized"
        case .limited: "limited"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "notDetermined"
        @unknown default: "unknown"
        }
    }
    #endif

    /// Degraded images arrive first. Ending iteration cancels the underlying PhotoKit request.
    /// Images live only in memory, and a missing/offline asset simply ends the stream (RN01).
    nonisolated static func images(
        for localIdentifier: String, size: CGSize, isNetworkAccessAllowed: Bool = true
    ) -> AsyncStream<UIImage> {
        requestedImages(for: localIdentifier, size: size, contentMode: .aspectFit,
                        deliveryMode: .opportunistic, isNetworkAccessAllowed: isNetworkAccessAllowed)
    }

    nonisolated private static func requestedImages(
        for localIdentifier: String, size: CGSize, contentMode: PHImageContentMode,
        deliveryMode: PHImageRequestOptionsDeliveryMode, isNetworkAccessAllowed: Bool
    ) -> AsyncStream<UIImage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            #if DEBUG
            if localIdentifier.hasPrefix("synthetic-") {
                continuation.finish()
                return
            }
            #endif
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
                continuation.finish()
                return
            }
            let request = PhotoImageRequest()
            continuation.onTermination = { _ in request.cancel() }
            let options = PHImageRequestOptions()
            options.deliveryMode = deliveryMode
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = isNetworkAccessAllowed
            let id = PHImageManager.default().requestImage(
                for: asset, targetSize: size, contentMode: contentMode, options: options
            ) { image, info in
                let degraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                let cancelled = info?[PHImageCancelledKey] as? Bool ?? false
                if let image, !cancelled, !degraded || deliveryMode == .opportunistic { continuation.yield(image) }
                if !degraded || cancelled || info?[PHImageErrorKey] != nil {
                    continuation.finish()
                }
            }
            request.register(id)
        }
    }

    /// Reading dates and places of picked photos needs library access; the picker alone does not grant it.
    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    nonisolated enum ImageRead: Hashable, Sendable {
        case standard
        case local
        case timedNetwork
    }

    @concurrent
    nonisolated static func image(
        for localIdentifier: String, size: CGSize, contentMode: PHImageContentMode, read: ImageRead = .standard
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let stream = requestedImages(for: localIdentifier, size: size, contentMode: contentMode,
                                     deliveryMode: .highQualityFormat, isNetworkAccessAllowed: read != .local)
        if read == .standard { return await stream.first { _ in true } }
        return await withTaskGroup(of: UIImage?.self) { group in
            group.addTask { await stream.first { _ in true } }
            group.addTask {
                try? await Task.sleep(for: .seconds(4))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    nonisolated static func thumbnail(for localIdentifier: String, side: CGFloat) async -> UIImage? {
        await image(for: localIdentifier, size: CGSize(width: side, height: side), contentMode: .aspectFill)
    }

    /// The photo with its orientation applied, longest side at most `maxSide` pixels.
    nonisolated static func uprightImage(
        for localIdentifier: String, maxSide: CGFloat, read: ImageRead = .standard
    ) async -> CGImage? {
        guard let image = await image(for: localIdentifier, size: CGSize(width: maxSide, height: maxSide),
                                      contentMode: .aspectFit, read: read)
        else { return nil }
        if image.imageOrientation == .up, let cgImage = image.cgImage { return cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }.cgImage
    }

    /// A square-ish crop around a face box (normalized, lower-left origin), with some margin.
    @concurrent
    nonisolated static func faceCrop(for localIdentifier: String, box: CGRect) async -> UIImage? {
        guard let image = await uprightImage(for: localIdentifier, maxSide: 800) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let rect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
            .insetBy(dx: -box.width * w * 0.3, dy: -box.height * h * 0.3)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        return image.cropping(to: rect).map(UIImage.init(cgImage:))
    }

    nonisolated static var canRead: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    nonisolated struct GalleryReference: Sendable {
        let id: String
        let date: Date?
        let latitude: Double?
        let longitude: Double?

        #if DEBUG && targetEnvironment(simulator)
        init(id: String, date: Date?, latitude: Double?, longitude: Double?) {
            self.id = id
            self.date = date
            self.latitude = latitude
            self.longitude = longitude
        }
        #endif

        init(_ asset: PHAsset) {
            id = asset.localIdentifier
            date = asset.creationDate
            latitude = asset.location?.coordinate.latitude
            longitude = asset.location?.coordinate.longitude
        }
    }

    @concurrent
    nonisolated static func unseenImages(excluding known: Set<String>, limit: Int) async -> [GalleryReference]? {
        guard canRead, PHPhotoLibrary.shared().unavailabilityReason == nil else { return nil }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var result: [GalleryReference] = []
        for index in 0..<assets.count {
            if Task.isCancelled || result.count == limit { break }
            let asset = assets.object(at: index)
            guard !known.contains(asset.localIdentifier), !asset.mediaSubtypes.contains(.photoScreenshot) else { continue }
            result.append(GalleryReference(asset))
        }
        return canRead && PHPhotoLibrary.shared().unavailabilityReason == nil ? result : nil
    }

    /// Stage the reference on MainActor before suspending for analysis. The picker and scan share it.
    static func indexReference(_ id: String, asset: GalleryReference?, in context: ModelContext) throws -> Photo? {
        var descriptor = FetchDescriptor<Photo>(predicate: #Predicate { $0.localIdentifier == id })
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first { return existing }
        guard let asset else { return nil }
        let photo = Photo(localIdentifier: id, date: asset.date, latitude: asset.latitude,
                          longitude: asset.longitude, tree: nil)
        stageReferences([photo], in: context)
        return photo
    }

    private static func stageReferences(_ photos: [Photo], in context: ModelContext) {
        guard !photos.isEmpty else { return }
        context.processPendingChanges()
        let manager = context.undoManager
        manager?.disableUndoRegistration()
        for photo in photos { context.insert(photo) }
        context.processPendingChanges()
        manager?.enableUndoRegistration()
    }

    static func albumCandidates(_ ids: [String], in context: ModelContext) throws -> [Photo] {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var candidates: [String: GalleryReference] = [:]
        assets.enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image, !asset.mediaSubtypes.contains(.photoScreenshot) else { return }
            candidates[asset.localIdentifier] = GalleryReference(asset)
        }
        var seen = Set<String>()
        let selected = ids.compactMap { id in seen.insert(id).inserted ? candidates[id] : nil }
        return try stageAlbumReferences(selected, in: context)
    }

    static func stageAlbumReferences(_ selected: [GalleryReference], in context: ModelContext) throws -> [Photo] {
        guard !selected.isEmpty else { return [] }

        let selectedIDs = selected.map(\.id)
        let existing = try context.fetch(FetchDescriptor<Photo>(predicate: #Predicate { selectedIDs.contains($0.localIdentifier) }))
        let byID = Dictionary(existing.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var newReferences: [Photo] = []
        let ordered = selected.map { asset in
            if let photo = byID[asset.id] { return photo }
            let photo = Photo(localIdentifier: asset.id, date: asset.date, latitude: asset.latitude,
                              longitude: asset.longitude, tree: nil)
            newReferences.append(photo)
            return photo
        }
        stageReferences(newReferences, in: context)
        return ordered
    }


    struct ImportResult {
        var added = 0
        /// Photos already in another tree (RN02): the UI asks before moving them.
        var inOtherTrees: [Photo] = []
        /// Picked but unreadable, e.g. outside a limited-access selection.
        var unreadable = 0
    }

    /// Adds picked photos to `tree`. Never duplicates a photo (RN02) and never copies pixels (RN01).
    static func importPhotos(_ ids: [String], into tree: Tree, context: ModelContext) throws -> ImportResult {
        let ids = Array(Set(ids))
        let existing = try context.fetch(FetchDescriptor<Photo>(predicate: #Predicate { ids.contains($0.localIdentifier) }))
        let existingIDs = Set(existing.map(\.localIdentifier))
        var result = ImportResult()
        result.inOtherTrees = existing.filter { $0.tree != nil && $0.tree != tree }
        for photo in existing where photo.tree == nil { photo.tree = tree }

        let newIDs = ids.filter { !existingIDs.contains($0) }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: newIDs, options: nil)
        var screenshots = 0
        assets.enumerateObjects { asset, _, _ in
            // JP (13/11): screenshots never enter the network. The picker already hides them; this covers other paths.
            guard !asset.mediaSubtypes.contains(.photoScreenshot) else {
                screenshots += 1
                return
            }
            context.insert(reference(to: asset, in: tree))
        }
        result.added = assets.count - screenshots
        result.unreadable = newIDs.count - assets.count
        return result
    }

    private static func reference(to asset: PHAsset, in tree: Tree?) -> Photo {
        let coordinate = asset.location?.coordinate
        return Photo(
            localIdentifier: asset.localIdentifier, date: asset.creationDate,
            latitude: coordinate?.latitude, longitude: coordinate?.longitude, tree: tree
        )
    }
}

/// PhotoKit calls this on its own queue. Only the stream crosses back to MainActor.
nonisolated private final class PhotoLibraryObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let continuation: AsyncStream<Void>.Continuation

    init(_ continuation: AsyncStream<Void>.Continuation) { self.continuation = continuation }

    func photoLibraryDidChange(_ changeInstance: PHChange) { continuation.yield(()) }
}

/// PhotoKit can finish synchronously, before returning its request ID, or on a background queue.
nonisolated private final class PhotoImageRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var id: PHImageRequestID?
    private var cancelled = false

    func register(_ id: PHImageRequestID) {
        lock.lock()
        self.id = id
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { PHImageManager.default().cancelImageRequest(id) }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let requestID = id
        id = nil
        lock.unlock()
        if let requestID { PHImageManager.default().cancelImageRequest(requestID) }
    }
}

extension Tree {
    /// Dated photos grouped by RN04; undated photos come back apart, each one its own moment.
    // ponytail: recomputed on every render, cache when trees reach thousands of photos (RN11).
    var moments: (dated: [Moment], undated: [String]) {
        let stamps = photos.compactMap { photo in
            photo.date.map { date in
                PhotoStamp(
                    id: photo.localIdentifier,
                    date: date,
                    coordinate: photo.latitude.flatMap { lat in photo.longitude.map { Coordinate(latitude: lat, longitude: $0) } }
                )
            }
        }
        let undated = photos.filter { $0.date == nil }.map(\.localIdentifier).sorted()
        return (MomentGrouping.group(stamps), undated)
    }
}
