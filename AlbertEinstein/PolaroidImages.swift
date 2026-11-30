import UIKit

/// Recortes quadrados das polaroids, já com o filtro (`PolaroidFilter`), para mostrar e compartilhar.
nonisolated enum PolaroidImages {
    private final class Crop {
        weak var source: UIImage?
        let image: UIImage

        init(source: UIImage, image: UIImage) {
            self.source = source
            self.image = image
        }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, Crop> = {
        let cache = NSCache<NSString, Crop>()
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()

    private static let queue = RenderQueue()

    private static func key(_ image: UIImage, _ id: String, _ faces: [CGRect]) -> String {
        let boxes = faces.map { "\($0.minX),\($0.minY),\($0.width),\($0.height)" }.joined(separator: ";")
        let width = Int(image.size.width * image.scale)
        let height = Int(image.size.height * image.scale)
        return "\(id)|\(width)x\(height)|\(image.imageOrientation.rawValue)|\(boxes)"
    }

    /// Reuse an available crop when laying out a view.
    static func cached(_ image: UIImage, id: String, faces: [CGRect]) -> UIImage? {
        cached(image, key: key(image, id, faces))
    }

    private static func cached(_ image: UIImage, key: String) -> UIImage? {
        guard let crop = cache.object(forKey: key as NSString), crop.source === image else { return nil }
        return crop.image
    }

    /// Crop around faces outside the main actor.
    @concurrent static func prepare(_ image: UIImage, id: String, faces: [CGRect]) async -> UIImage {
        await queue.prepare(image, id: id, faces: faces, key: key(image, id, faces))
    }

    private actor RenderQueue {
        private struct Request: Hashable {
            let key: String
            let source: ObjectIdentifier
        }

        private var inFlight: [Request: Task<UIImage, Never>] = [:]

        func prepare(_ image: UIImage, id: String, faces: [CGRect], key: String) async -> UIImage {
            // PhotoKit may replace a preview with a sharper image of the same dimensions.
            if let done = PolaroidImages.cached(image, key: key) { return done }
            let request = Request(key: key, source: ObjectIdentifier(image))
            if let task = inFlight[request] { return await task.value }

            let task = Task.detached(priority: .userInitiated) {
                let square = FaceFraming.cropped(image, faces: faces)
                return PolaroidFilter.apply(to: square, seed: id) ?? square
            }
            inFlight[request] = task
            let result = await task.value
            let pixels = result.size.width * result.scale * result.size.height * result.scale
            cache.setObject(Crop(source: image, image: result), forKey: key as NSString, cost: Int(pixels) * 4)
            inFlight[request] = nil
            return result
        }
    }

}
