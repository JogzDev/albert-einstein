import Photos
import SwiftUI

/// O recorte quadrado de uma foto para a polaroid: sempre o maior quadrado possível (nunca sobra
/// espaço vazio), deslizado para mostrar o máximo de rostos inteiros.
nonisolated enum FaceFraming {
    /// Em fração da foto, com origem no alto à esquerda. `faces` vem do Vision (origem embaixo).
    static func crop(imageSize: CGSize, faces: [CGRect]) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let side = min(imageSize.width, imageSize.height)
        let size = CGSize(width: side / imageSize.width, height: side / imageSize.height)
        // só um dos eixos sobra para deslizar
        let horizontal = size.width < size.height
        let length = horizontal ? size.width : size.height
        let spans: [(CGFloat, CGFloat)] = faces.map {
            horizontal ? ($0.minX, $0.maxX) : (1 - $0.maxY, 1 - $0.minY)
        }
        var start = (1 - length) / 2
        if !spans.isEmpty {
            let middle = (spans.map(\.0).min()! + spans.map(\.1).max()!) / 2 - length / 2
            let options = [middle] + spans.flatMap { [$0.0, $0.1 - length] }
            func clamped(_ x: CGFloat) -> CGFloat { min(max(x, 0), 1 - length) }
            func score(_ x: CGFloat) -> (Int, CGFloat, CGFloat) {
                let seen = spans.map { max(0, min($0.1, x + length) - max($0.0, x)) / max($0.1 - $0.0, 0.0001) }
                // primeiro rostos inteiros, depois o quanto se vê deles, depois o mais centrado
                return (seen.filter { $0 > 0.999 }.count, seen.reduce(0, +), -abs(x - clamped(middle)))
            }
            let candidates = options.map { option in
                let position = clamped(option)
                return (position: position, score: score(position))
            }
            start = candidates.max { $0.score < $1.score }?.position ?? start
        }
        return horizontal ? CGRect(x: start, y: 0, width: size.width, height: 1)
                          : CGRect(x: 0, y: start, width: 1, height: size.height)
    }

    static func cropped(_ image: UIImage, faces: [CGRect]) -> UIImage {
        let side = min(image.size.width, image.size.height)
        guard side > 0, image.size.width != image.size.height else { return image }
        let crop = crop(imageSize: image.size, faces: faces)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(at: CGPoint(x: -crop.minX * image.size.width, y: -crop.minY * image.size.height))
        }
    }
}

/// A foto de um item, já recortada e filtrada para a polaroid. Ocupa o espaço que receber.
struct FramedPhoto: View {
    let id: String
    let faces: [CGRect]
    var side: CGFloat = 600
    @State private var image: UIImage?

    private struct Request: Equatable {
        let id: String
        let faces: [CGRect]
        let side: CGFloat
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.black.opacity(0.75)
                        .overlay { Image(systemName: "photo").foregroundStyle(.white.opacity(0.6)) }
                }
            }
            .clipped()
            .task(id: Request(id: id, faces: faces, side: side)) {
                image = nil
                guard !id.hasPrefix("synthetic-"),
                      let full = await PhotoLibrary.image(for: id, size: CGSize(width: side, height: side),
                                                          contentMode: .aspectFit), !Task.isCancelled else { return }
                let result = await PolaroidFilter.print(full, id: id, faces: faces)
                guard !Task.isCancelled else { return }
                image = result
            }
    }
}
