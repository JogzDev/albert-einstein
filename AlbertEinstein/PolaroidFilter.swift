import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// O "filme" das polaroids: preto lavado, cor mais fria e apagada, um leve brilho, grão e
/// vazamentos de luz. Gera uma cópia uma única vez e a guarda; a foto original não muda.
nonisolated enum PolaroidFilter {
    /// Mais suave que o de um app de filtros, para os rostos continuarem nítidos nas miniaturas.
    /// Contas em sRGB: as curvas e misturas valem para os tons como o olho os vê.
    private static let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
    ])

    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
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

    /// Já pronta, se foi feita antes.
    static func cached(_ image: UIImage, id: String, faces: [CGRect]) -> UIImage? {
        cache.object(forKey: key(image, id, faces) as NSString)
    }

    /// Recorta em torno dos rostos e aplica o filtro, fora da thread principal.
    @concurrent static func print(_ image: UIImage, id: String, faces: [CGRect]) async -> UIImage {
        await queue.print(image, id: id, faces: faces, key: key(image, id, faces))
    }

    private actor RenderQueue {
        private var inFlight: [String: Task<UIImage, Never>] = [:]

        func print(_ image: UIImage, id: String, faces: [CGRect], key: String) async -> UIImage {
            if let done = cache.object(forKey: key as NSString) { return done }
            if let task = inFlight[key] { return await task.value }

            let task = Task.detached(priority: .userInitiated) {
                let square = FaceFraming.cropped(image, faces: faces)
                return apply(to: square, seed: id) ?? square
            }
            inFlight[key] = task
            let result = await task.value
            let pixels = result.size.width * result.scale * result.size.height * result.scale
            cache.setObject(result, forKey: key as NSString, cost: Int(pixels) * 4)
            inFlight[key] = nil
            return result
        }
    }

    static func apply(to image: UIImage, seed: String) -> UIImage? {
        guard let input = CIImage(image: image) else { return nil }
        let extent = input.extent
        let side = min(extent.width, extent.height)

        // brilho difuso
        let bloom = CIFilter.bloom()
        bloom.inputImage = input.clampedToExtent()
        bloom.radius = Float(side * 0.012)
        bloom.intensity = 0.25

        let color = CIFilter.colorControls()
        color.inputImage = bloom.outputImage
        color.saturation = 0.8
        color.contrast = 0.96

        // preto lavado e branco um pouco abaixo do papel
        let curve = CIFilter.toneCurve()
        curve.inputImage = color.outputImage
        curve.point0 = CGPoint(x: 0, y: 0.12)
        curve.point1 = CGPoint(x: 0.25, y: 0.32)
        curve.point2 = CGPoint(x: 0.5, y: 0.53)
        curve.point3 = CGPoint(x: 0.75, y: 0.73)
        curve.point4 = CGPoint(x: 1, y: 0.92)

        // sombra esverdeada
        let tint = CIFilter.colorMatrix()
        tint.inputImage = curve.outputImage
        tint.rVector = CIVector(x: 0.97, y: 0, z: 0, w: 0)
        tint.biasVector = CIVector(x: 0, y: 0.014, z: 0.004, w: 0)
        guard var output = tint.outputImage else { return nil }

        // vazamentos de luz: sempre os mesmos para a mesma foto, nas bordas para poupar os rostos
        var random = Seed(seed)
        let warm = [CIColor(red: 1, green: 0.62, blue: 0.36), CIColor(red: 1, green: 0.78, blue: 0.55),
                    CIColor(red: 0.95, green: 0.55, blue: 0.68)]
        for index in 0..<2 {
            let along = random.next()
            let corner: CGPoint = index == 0
                ? CGPoint(x: extent.minX + (random.next() < 0.5 ? 0.06 : 0.94) * extent.width,
                          y: extent.minY + along * extent.height)
                : CGPoint(x: extent.minX + along * extent.width, y: extent.minY + 0.08 * extent.height)
            let base = warm[Int(random.next() * 2.99)]
            let light = CIFilter.radialGradient()
            light.center = corner
            light.radius0 = 0
            light.radius1 = Float(side * (0.34 + 0.24 * random.next()))
            light.color0 = CIColor(red: base.red * 0.6, green: base.green * 0.6, blue: base.blue * 0.6)
            light.color1 = CIColor(red: 0, green: 0, blue: 0)
            let screen = CIFilter.screenBlendMode()
            screen.inputImage = light.outputImage?.cropped(to: extent)
            screen.backgroundImage = output.cropped(to: extent)
            output = screen.outputImage ?? output
        }

        // grão
        if let noise = CIFilter.randomGenerator().outputImage {
            let grain = CIFilter.colorMatrix()
            // o ruído vem com alfa sorteado, que estoura pontos brancos se não for zerado antes
            grain.inputImage = noise.cropped(to: extent).settingAlphaOne(in: extent)
            let gray = CIVector(x: 0, y: 0.09, z: 0, w: 0)
            grain.rVector = gray
            grain.gVector = gray
            grain.bVector = gray
            grain.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            grain.biasVector = CIVector(x: 0.455, y: 0.455, z: 0.455, w: 1)
            let soft = CIFilter.softLightBlendMode()
            soft.inputImage = grain.outputImage?.cropped(to: extent)
            soft.backgroundImage = output
            output = soft.outputImage ?? output
        }

        guard let cg = context.createCGImage(output, from: extent) else { return nil }
        return UIImage(cgImage: cg, scale: image.scale, orientation: image.imageOrientation)
    }

    /// Números repetíveis a partir de um texto (FNV-1a + SplitMix64).
    private struct Seed {
        private var state: UInt64

        init(_ text: String) {
            state = text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        }

        /// De 0 a 1.
        mutating func next() -> CGFloat {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return CGFloat((z ^ (z >> 31)) % 10_000) / 10_000
        }
    }
}
