import SwiftUI

nonisolated enum TreeSpecies: String, CaseIterable, Identifiable, Sendable {
    case ipe, araucaria, figueira, palmeira

    var id: String { rawValue }

    var name: LocalizedStringResource {
        switch self {
        case .ipe: "Ipê"
        case .araucaria: "Araucária"
        case .figueira: "Figueira"
        case .palmeira: "Palmeira"
        }
    }
}

/// Normalized pen strokes, shared by the specimen and its enlarged crown.
nonisolated struct BotanicalTreeDrawing: Sendable {
    struct Input: Hashable, Sendable {
        let species: TreeSpecies
        let moments: Int
        let seed: UInt64

        init(species: TreeSpecies, moments: Int, seed: UInt64) {
            self.species = species
            self.moments = min(30, max(0, moments))
            self.seed = seed
        }
    }

    let wood: Path
    let foliage: Path
    let flowers: Path
    let roots: Path
    let trunkWidth: CGFloat

    @concurrent
    static func prepare(_ input: Input) async -> Self {
        var pen = TreePen(input: input)
        switch input.species {
        case .ipe: pen.ipe()
        case .araucaria: pen.araucaria()
        case .figueira: pen.figueira()
        case .palmeira: pen.palmeira()
        }
        return Self(wood: pen.wood, foliage: pen.foliage, flowers: pen.flowers,
                    roots: pen.roots(), trunkWidth: pen.trunkWidth)
    }
}

/// The cache belongs to the forest, so returning from a tree reuses its prepared ink.
@Observable
final class BotanicalTreeArchive {
    private var drawings: [BotanicalTreeDrawing.Input: BotanicalTreeDrawing] = [:]
    private var pending: [BotanicalTreeDrawing.Input: Task<BotanicalTreeDrawing, Never>] = [:]
    private var revealed: Set<UInt64> = []

    func drawing(for input: BotanicalTreeDrawing.Input) async -> BotanicalTreeDrawing {
        if let drawing = drawings[input] { return drawing }
        let task = pending[input] ?? Task { await BotanicalTreeDrawing.prepare(input) }
        pending[input] = task
        let drawing = await task.value
        drawings[input] = drawing
        pending[input] = nil
        return drawing
    }

    func revealOnce(_ seed: UInt64) -> Bool {
        revealed.insert(seed).inserted
    }
}

extension BotanicalTreeDrawing.Input {
    init(tree: Tree, momentCount: Int) {
        self.init(
            species: TreeSpecies(rawValue: tree.species) ?? .ipe,
            moments: momentCount,
            seed: BotanicalSeed.hash(String(tree.createdAt.timeIntervalSinceReferenceDate.bitPattern))
        )
    }
}

struct BotanicalTreeIllustration: View {
    let input: BotanicalTreeDrawing.Input
    let archive: BotanicalTreeArchive
    var continuesBelowGround = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawing: BotanicalTreeDrawing?
    @State private var progress: CGFloat = 0

    var body: some View {
        Canvas { context, size in
            guard let drawing else { return }
            context.scaleBy(x: size.width / 240, y: size.height / 280)
            var wood = drawing.wood
            if continuesBelowGround {
                var stem = Path()
                stem.move(to: CGPoint(x: 120, y: 260))
                stem.addLine(to: CGPoint(x: 120, y: 281))
                wood.addPath(stem.strokedPath(StrokeStyle(lineWidth: drawing.trunkWidth, lineCap: .round)))
            } else {
                wood.addPath(drawing.roots.strokedPath(StrokeStyle(lineWidth: 0.55, lineCap: .round)))
            }
            // Tapered wood outlines and foliage are prepared once; one halo per color.
            context.fill(wood, with: .color(BotanicalStyle.ink.opacity(0.8)))
            context.strokeGlowing(wood, with: BotanicalStyle.ink.opacity(0.85), lineWidth: 0.35, glow: 0.8)
            context.strokeGlowing(drawing.foliage, with: foliageColor, lineWidth: 0.65, glow: 1.1)
            if !drawing.flowers.isEmpty {
                context.strokeGlowing(drawing.flowers, with: BotanicalStyle.palette[2], lineWidth: 1, glow: 1.1)
            }
            var ground = Path()
            ground.move(to: CGPoint(x: 55, y: 260))
            ground.addQuadCurve(to: CGPoint(x: 185, y: 260), control: CGPoint(x: 120, y: 259.3))
            context.stroke(ground, with: .color(BotanicalStyle.graphite.opacity(0.65)), lineWidth: 0.55)
        }
        .mask { TreeInkReveal(progress: reduceMotion ? 1 : progress) }
        .accessibilityHidden(true)
        .task(id: input) {
            let prepared = await archive.drawing(for: input)
            guard !Task.isCancelled else { return }
            drawing = prepared
            if reduceMotion || !archive.revealOnce(input.seed) {
                progress = 1
            } else {
                withAnimation(.easeOut(duration: 1.35)) { progress = 1 }
            }
        }
        .onChange(of: reduceMotion) {
            if reduceMotion { progress = 1 }
        }
    }

    private var foliageColor: Color {
        switch input.species {
        case .ipe: BotanicalStyle.palette[0]
        case .araucaria: BotanicalStyle.palette[1]
        case .figueira: BotanicalStyle.palette[4]
        case .palmeira: BotanicalStyle.palette[7]
        }
    }
}

/// The crown occupies the same coordinate system as the root's first row.
struct BotanicalTreeCrown {
    let input: BotanicalTreeDrawing.Input
    let archive: BotanicalTreeArchive
    /// The plate sits above the network, so the tree screen's camera adds it to every row's y.
    static let height: CGFloat = 280

    func plate(width: CGFloat, rootX: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: 24, y: 260))
                path.addLine(to: CGPoint(x: width - 24, y: 260))
            }
            .stroke(BotanicalStyle.graphite.opacity(0.35), lineWidth: 0.5)
            BotanicalTreeIllustration(input: input, archive: archive, continuesBelowGround: true)
                .frame(width: 240, height: 280)
                .position(x: rootX, y: 140)
        }
        .frame(width: width, height: Self.height)
        .accessibilityHidden(true)
    }
}

private struct TreeInkReveal: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: 0, y: rect.height * (1 - progress), width: rect.width, height: rect.height * progress))
    }
}

/// All randomness is consumed during preparation. Rendering only replays paths.
nonisolated private struct TreePen {
    let input: BotanicalTreeDrawing.Input
    let maturity: CGFloat
    let scaleX: CGFloat
    let scaleY: CGFloat
    let trunkWidth: CGFloat
    var wood = Path()
    var foliage = Path()
    var flowers = Path()
    private enum Layer { case wood, foliage, flowers }
    private var salt: UInt64 = 0

    init(input: BotanicalTreeDrawing.Input) {
        self.input = input
        // A seedling at zero, with a gentle logarithmic approach to adulthood at 30 moments.
        let maturity = CGFloat(log1p(Double(input.moments)) / log(31))
        self.maturity = maturity
        scaleX = 0.34 + 0.66 * maturity
        scaleY = 0.30 + 0.70 * maturity
        trunkWidth = 1.0 + 2.4 * maturity
    }

    private mutating func random() -> CGFloat {
        salt += 1
        return BotanicalSeed.unit(input.seed, salt)
    }

    private mutating func stroke(_ path: Path, width: CGFloat, opacity: Double = 0.8, layer: Layer = .wood) {
        let transform = CGAffineTransform(translationX: -120, y: -260)
            .concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))
            .concatenating(CGAffineTransform(translationX: 120, y: 260))
        let scaled = path.applying(transform)
        switch layer {
        case .wood:
            // Preserve pressure and taper while batching every branch into a single light path.
            let outline = scaled.cgPath.copy(strokingWithWidth: max(0.22, width * scaleX) * opacity,
                                             lineCap: .round, lineJoin: .round, miterLimit: 10)
            wood.addPath(Path(outline))
        case .foliage: foliage.addPath(scaled)
        case .flowers: flowers.addPath(scaled)
        }
    }

    /// Separate curved strokes taper a bough like changing pressure on a nib.
    private mutating func limb(_ a: CGPoint, _ b: CGPoint, bend: CGFloat, width: CGFloat) {
        let control = CGPoint(x: (a.x + b.x) / 2 + bend, y: (a.y + b.y) / 2)
        func along(_ t: CGFloat) -> CGPoint {
            CGPoint(
                x: (1 - t) * (1 - t) * a.x + 2 * (1 - t) * t * control.x + t * t * b.x,
                y: (1 - t) * (1 - t) * a.y + 2 * (1 - t) * t * control.y + t * t * b.y
            )
        }
        for index in 0..<9 {
            let t = CGFloat(index) / 9
            var path = Path()
            path.move(to: along(t))
            path.addQuadCurve(to: along(t + 1 / 9), control: along(t + 1 / 18))
            stroke(path, width: width * (1 - t * 0.85), opacity: 1)
        }
    }

    private mutating func leaves(at center: CGPoint, radiusX: CGFloat, radiusY: CGFloat, count: Int) {
        var foliage = Path()
        var hatching = Path()
        for index in 0..<count {
            let angle = random() * .pi * 2
            let radius = sqrt(random())
            let x = center.x + cos(angle) * radiusX * radius
            let y = center.y + sin(angle) * radiusY * radius
            let length = 3 + random() * 5
            let direction = angle + random() * 0.8
            let end = CGPoint(x: x + cos(direction) * length, y: y + sin(direction) * length)
            foliage.move(to: CGPoint(x: x, y: y))
            foliage.addQuadCurve(to: end, control: CGPoint(x: x - sin(direction) * 2, y: y + cos(direction) * 2))
            foliage.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: end.x + sin(direction) * 1.8, y: end.y - cos(direction) * 1.8))
            if index.isMultiple(of: 3) {
                hatching.move(to: CGPoint(x: x - 2, y: y + 3))
                hatching.addLine(to: CGPoint(x: x + 3, y: y - 2))
            }
        }
        stroke(foliage, width: 0.45, layer: .foliage)
        stroke(hatching, width: 0.3, layer: .foliage)
    }

    mutating func ipe() {
        let fork = CGPoint(x: 116, y: 181)
        limb(CGPoint(x: 120, y: 260), fork, bend: -8, width: 4.6)
        let boughs = [CGPoint(x: 78, y: 142), CGPoint(x: 119, y: 124), CGPoint(x: 158, y: 145)]
        for bough in boughs {
            limb(fork, bough, bend: (bough.x - fork.x) * 0.25, width: 3.1)
        }
        let count = 5 + Int(maturity * 5)
        for index in 0..<count {
            let t = CGFloat(index) / CGFloat(count - 1)
            let tip = CGPoint(x: 42 + t * 156 + (random() - 0.5) * 12, y: 91 - sin(t * .pi) * 45 + random() * 28)
            let parent = boughs[min(2, index * 3 / count)]
            let joint = CGPoint(x: parent.x + (tip.x - parent.x) * 0.55, y: parent.y - 14 - random() * 12)
            limb(parent, joint, bend: (t - 0.5) * 12, width: 1.7)
            for twig in 0..<3 {
                let end = CGPoint(x: tip.x + CGFloat(twig - 1) * 12, y: tip.y + random() * 20)
                limb(joint, end, bend: -5 + random() * 10, width: 1.05)
                leaves(at: CGPoint(x: (joint.x + end.x) / 2, y: (joint.y + end.y) / 2), radiusX: 13, radiusY: 12, count: 5 + Int(maturity * 5))
                leaves(at: end, radiusX: 18, radiusY: 16, count: 9 + Int(maturity * 16))
                var flowers = Path()
                for _ in 0..<(2 + Int(maturity * 4)) {
                    let x = end.x + (random() - 0.5) * 30
                    let y = end.y + (random() - 0.5) * 24
                    flowers.move(to: CGPoint(x: x - 1.5, y: y + 2))
                    flowers.addQuadCurve(to: CGPoint(x: x + 2, y: y - 1), control: CGPoint(x: x - 3, y: y - 4))
                    flowers.addLine(to: CGPoint(x: x + 3, y: y + 2))
                }
                stroke(flowers, width: 1.1, layer: .flowers)
            }
        }
        bark(from: CGPoint(x: 120, y: 257), to: fork, count: 4)
    }

    /// A tall bare trunk under a flat-topped cup: lower boughs reach farther, every tuft ends near one level line.
    mutating func araucaria() {
        limb(CGPoint(x: 120, y: 260), CGPoint(x: 119, y: 72), bend: 2, width: 4.4)
        let levels = 2 + Int(maturity * 3)
        for level in 0..<levels {
            let fraction = CGFloat(level) / CGFloat(levels - 1)
            for side: CGFloat in [-1, 1] {
                let start = CGPoint(x: 120, y: 160 - fraction * 56 + (random() - 0.5) * 12)
                let spread = 90 - fraction * 52 + (random() - 0.5) * 18
                let tip = CGPoint(x: 120 + side * spread, y: 58 + random() * 14)
                // A rising arm that sags a little and turns up at the end.
                let control1 = CGPoint(x: start.x + (tip.x - start.x) * (0.3 + random() * 0.2),
                                       y: start.y + (tip.y - start.y) * 0.25 + 4 + random() * 6)
                let control2 = CGPoint(x: start.x + (tip.x - start.x) * 0.85, y: start.y + (tip.y - start.y) * 0.6)
                func along(_ t: CGFloat) -> CGPoint {
                    let u = 1 - t
                    return CGPoint(
                        x: u * u * u * start.x + 3 * u * u * t * control1.x + 3 * u * t * t * control2.x + t * t * t * tip.x,
                        y: u * u * u * start.y + 3 * u * u * t * control1.y + 3 * u * t * t * control2.y + t * t * t * tip.y
                    )
                }
                for index in 0..<6 {
                    let t = CGFloat(index) / 6
                    var piece = Path()
                    piece.move(to: along(t))
                    piece.addQuadCurve(to: along(t + 1 / 6), control: along(t + 1 / 12))
                    stroke(piece, width: (1.9 - fraction * 0.6) * (1 - t * 0.6), opacity: 0.95)
                }
                needles(at: tip, spread: 10 + (1 - fraction) * 5 + random() * 3)
                // A branchlet just inside the tip fills the cup without hiding the arms.
                let base = along(0.72)
                let end = CGPoint(x: base.x + side * 4, y: tip.y + 4 + random() * 6)
                limb(base, end, bend: side * 2, width: 0.7)
                needles(at: end, spread: 7 + random() * 3)
            }
        }
        needles(at: CGPoint(x: 119, y: 66), spread: 11)
        bark(from: CGPoint(x: 120, y: 258), to: CGPoint(x: 119, y: 166), count: 3)
    }

    /// A dome of upturned needles: tallest in the middle, splayed at the edges.
    private mutating func needles(at center: CGPoint, spread: CGFloat) {
        var path = Path()
        for _ in 0..<48 {
            let offset = (random() - 0.5) * 2
            let x = center.x + offset * spread
            let y = center.y + random() * 5
            let height = (5 + random() * 7) * (1 - abs(offset) * 0.55)
            let lean = offset * 6 + (random() - 0.5) * 4
            path.move(to: CGPoint(x: x, y: y))
            path.addQuadCurve(to: CGPoint(x: x + lean, y: y - height), control: CGPoint(x: x + lean * 0.3, y: y - height * 0.6))
        }
        stroke(path, width: 0.5, layer: .foliage)
    }

    mutating func figueira() {
        limb(CGPoint(x: 120, y: 260), CGPoint(x: 114, y: 162), bend: -10, width: 9)
        for side: CGFloat in [-1, 1] {
            limb(CGPoint(x: 120 + side * 13, y: 260), CGPoint(x: 115, y: 197), bend: side * -9, width: 2.8)
        }
        let boughs = [CGPoint(x: 62, y: 166), CGPoint(x: 101, y: 135), CGPoint(x: 143, y: 141), CGPoint(x: 181, y: 167)]
        for bough in boughs {
            limb(CGPoint(x: 114, y: 190), bough, bend: (bough.x - 114) * 0.3, width: 3.9)
        }
        let count = 6 + Int(maturity * 6)
        for index in 0..<count {
            let t = CGFloat(index) / CGFloat(count - 1)
            let end = CGPoint(x: 38 + t * 164, y: 115 - sin(t * .pi) * 43 + random() * 12)
            let parent = boughs[min(3, index * 4 / count)]
            let joint = CGPoint(x: parent.x + (end.x - parent.x) * 0.6, y: parent.y - 16 - random() * 12)
            limb(parent, joint, bend: (t - 0.5) * 16, width: 1.7)
            for twig in 0..<3 {
                let tip = CGPoint(x: end.x + CGFloat(twig - 1) * 10, y: end.y + random() * 16)
                limb(joint, tip, bend: -5, width: 1)
                leaves(at: joint, radiusX: 15, radiusY: 14, count: 5 + Int(maturity * 6))
                leaves(at: tip, radiusX: 20, radiusY: 20, count: 12 + Int(maturity * 17))
            }
            if index.isMultiple(of: 3), maturity > 0.3 {
                limb(joint, CGPoint(x: joint.x - 2, y: 232 + random() * 22), bend: -2, width: 0.5)
            }
        }
        bark(from: CGPoint(x: 120, y: 257), to: CGPoint(x: 114, y: 167), count: 7)
    }

    mutating func palmeira() {
        let crown = CGPoint(x: 131, y: 63)
        limb(CGPoint(x: 120, y: 260), crown, bend: -18, width: 5)
        let count = 5 + Int(maturity * 6)
        for index in 0..<count {
            let angle = -.pi + CGFloat(index) / CGFloat(count - 1) * .pi
            let end = CGPoint(x: crown.x + cos(angle) * (85 + random() * 17), y: 93 + sin(angle) * 70 + random() * 15)
            let control = CGPoint(x: crown.x + (end.x - crown.x) * 0.65, y: min(crown.y, end.y) - 38)
            var frond = Path()
            frond.move(to: crown)
            frond.addQuadCurve(to: end, control: control)
            stroke(frond, width: 1, layer: .foliage)
            var leaflets = Path()
            for step in 2...22 {
                let t = CGFloat(step) / 23
                let p = CGPoint(
                    x: (1 - t) * (1 - t) * crown.x + 2 * (1 - t) * t * control.x + t * t * end.x,
                    y: (1 - t) * (1 - t) * crown.y + 2 * (1 - t) * t * control.y + t * t * end.y
                )
                let dx = 2 * (1 - t) * (control.x - crown.x) + 2 * t * (end.x - control.x)
                let dy = 2 * (1 - t) * (control.y - crown.y) + 2 * t * (end.y - control.y)
                let length = max(1, hypot(dx, dy))
                let reach = sin(t * .pi) * (19 + random() * 10)
                for side: CGFloat in [-1, 1] {
                    let tip = CGPoint(x: p.x - side * dy / length * reach + dx / length * 9,
                                      y: p.y + side * dx / length * reach + 9)
                    leaflets.move(to: p)
                    leaflets.addQuadCurve(to: tip, control: CGPoint(x: (p.x + tip.x) / 2, y: p.y + 7))
                }
            }
            stroke(leaflets, width: 0.5, layer: .foliage)
        }
        var rings = Path()
        for index in 0..<23 {
            let t = CGFloat(index) / 23
            let y = 254 - t * 177
            let x = 120 + 11 * t - 18 * 2 * t * (1 - t)
            rings.move(to: CGPoint(x: x - 2.3, y: y))
            rings.addQuadCurve(to: CGPoint(x: x + 2, y: y - 1), control: CGPoint(x: x, y: y + 2))
        }
        stroke(rings, width: 0.6, opacity: 0.66)
    }

    private mutating func bark(from start: CGPoint, to end: CGPoint, count: Int) {
        var path = Path()
        for index in 0..<count {
            let offset = CGFloat(index) - CGFloat(count - 1) / 2
            path.move(to: CGPoint(x: start.x + offset * 1.3, y: start.y - random() * 12))
            path.addQuadCurve(to: CGPoint(x: end.x + offset * 0.7, y: end.y + random() * 26),
                              control: CGPoint(x: start.x - 10 + offset, y: (start.y + end.y) / 2))
        }
        stroke(path, width: 0.4, opacity: 0.53)
    }

    mutating func roots() -> Path {
        var path = Path()
        for index in 0..<5 {
            let side = CGFloat(index - 2)
            let start = CGPoint(x: 120, y: 260)
            let end = CGPoint(x: 120 + side * (8 + random() * 6), y: 270 + random() * 9)
            path.move(to: start)
            path.addQuadCurve(to: end, control: CGPoint(x: 120 + side * 3, y: 265))
            path.move(to: CGPoint(x: (start.x + end.x) / 2, y: 267))
            path.addLine(to: CGPoint(x: end.x + side * 2, y: end.y - 3))
        }
        return path
    }
}
