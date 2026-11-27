import RedeKit
import SwiftUI

/// Geometry, centerlines, arc lengths and tiles are prepared once, away from the main actor.
nonisolated struct RootDrawing: Sendable {
    static let rowHeight: CGFloat = 154
    static let laneWidth: CGFloat = 86
    let width: CGFloat
    let originX: CGFloat
    let rows: [[BotanicalDrawing.Stroke]]
    let lengths: [String: CGFloat]
    let lightPolylines: [RootLightPolyline]

    func x(_ lane: Double) -> CGFloat { originX + CGFloat(lane) * Self.laneWidth }

    @concurrent
    static func prepare(_ layout: RootLayout, minimumWidth: CGFloat,
                        lightColor: SIMD3<Float>?) async -> RootDrawing {
        let xs = layout.roots.map(\.lane) + layout.nodes.map(\.x) + [0]
        let low = min(-1.5, xs.min() ?? 0), high = max(1.5, xs.max() ?? 0)
        let width = max(minimumWidth, CGFloat(high - low) * laneWidth + 112)
        let origin = (width - CGFloat(high + low) * laneWidth) / 2
        var rows = Array(repeating: [BotanicalDrawing.Stroke](), count: layout.bands.count + 1)
        var lengths: [String: CGFloat] = [:]
        var lightPolylines: [RootLightPolyline] = []
        for root in layout.roots {
            var points: [CGPoint] = [], distances: [CGFloat] = []
            var distance: CGFloat = 0
            for (index, pair) in zip(root.route, root.route.dropFirst()).enumerated() {
                let a = CGPoint(x: origin + CGFloat(pair.0.x) * laneWidth, y: CGFloat(pair.0.y) * rowHeight)
                let b = CGPoint(x: origin + CGFloat(pair.1.x) * laneWidth, y: CGFloat(pair.1.y) * rowHeight)
                let seed = BotanicalSeed.hash(root.id) &+ UInt64(index)
                let steps = max(32, Int(ceil(abs(b.y - a.y) / Self.rowHeight * 32)))
                for sample in 0...steps {
                    if index > 0 && sample == 0 { continue }
                    let t = CGFloat(sample) / CGFloat(steps)
                    let eased = t * t * (3 - 2 * t)
                    let wiggle = sin(t * .pi * 2 + CGFloat(BotanicalSeed.unit(seed, 0)) * .pi * 2)
                        * pow(sin(t * .pi), 2) * 1.1
                    let point = CGPoint(x: a.x + (b.x - a.x) * eased + wiggle, y: a.y + (b.y - a.y) * t)
                    if let previous = points.last { distance += hypot(point.x - previous.x, point.y - previous.y) }
                    points.append(point); distances.append(distance)
                }
            }
            lengths[root.id] = distance
            if let lightColor {
                lightPolylines.append(RootLightPolyline(id: root.id, points: points,
                                                       cumulativeLengths: distances, color: lightColor))
            }
            // Each segment belongs to nearby tiles only. A 32pt overscan contains the bloom.
            var samplesByRow: [Int: [Int]] = [:]
            for i in points.indices {
                let lower = max(0, Int(floor((points[i].y - 32) / rowHeight)))
                let upper = min(rows.count - 1, Int(floor((points[i].y + 32) / rowHeight)))
                if lower <= upper { for row in lower...upper { samplesByRow[row, default: []].append(i) } }
            }
            for (row, indices) in samplesByRow {
                guard let first = indices.first, let last = indices.last else { continue }
                let range = max(0, first - 1)...min(points.count - 1, last + 1)
                let samples = Array(points[range])
                var path = Path(); path.addLines(samples)
                rows[row].append(BotanicalDrawing.Stroke(id: .person(root.id), highlighted: true, path: path,
                                                        centerline: samples, distances: Array(distances[range])))
            }
        }
        return RootDrawing(width: width, originX: origin, rows: rows, lengths: lengths,
                           lightPolylines: lightPolylines)
    }
}
