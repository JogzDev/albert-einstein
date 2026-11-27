import RedeKit
import SwiftUI

/// Cached light paths. Each row owns only the geometry that intersects it, so the view
/// can lazily instantiate a long plate without allocating a full-height drawing surface.
nonisolated struct BotanicalDrawing: Sendable {
    static let rowHeight: CGFloat = 136
    let width: CGFloat
    let rootX: CGFloat
    let rows: [Row]
    let threadLengths: [ThreadID: CGFloat]

    struct Input: Hashable, Sendable {
        let nodes: [NetworkLayout.Point]
        let threads: [NetworkLayout.Thread]
        let width: CGFloat
    }

    struct Stroke: Sendable {
        let id: ThreadID
        let highlighted: Bool
        let path: Path
        let centerline: [CGPoint]
        /// Arc lengths measured from the start of the complete thread, shared across row tiles.
        let distances: [CGFloat]
    }

    struct Band: Sendable {
        let path: Path
        let members: Set<ThreadID>
    }

    struct Row: Sendable {
        var strokes: [Stroke] = []
        var bundles: [Band] = []
    }

    private struct Course {
        let thread: NetworkLayout.Thread
        let route: [NetworkLayout.Point]
        let seed: UInt64
    }

    private struct Segment {
        let course: Course
        let row: Int
        var points: [CGPoint]
    }

    @concurrent
    static func prepare(layout: NetworkLayout, width minimumWidth: CGFloat) async -> BotanicalDrawing {
        let xs: [Double] = layout.threads.flatMap { [$0.lane] + $0.points.map(\.x) } + [0.0]
        let minX = min(xs.min() ?? 0, -1.8)
        let maxX = max(xs.max() ?? 0, 1.8)
        let span = CGFloat(maxX - minX)
        let laneWidth = min(58, max(38, (minimumWidth - 72) / span))
        let width = max(minimumWidth, span * laneWidth + 72)
        let left = (width - span * laneWidth) / 2
        let rootX = left - CGFloat(minX) * laneWidth
        let rowCount = layout.nodes.count
        var rows = Array(repeating: Row(), count: rowCount)
        var threadLengths: [ThreadID: CGFloat] = [:]
        guard rowCount > 0 else { return BotanicalDrawing(width: width, rootX: rootX, rows: rows, threadLengths: threadLengths) }

        let courses = layout.threads.map { thread in
            let key: String
            switch thread.id {
            case .root: key = "root"
            case .person(let id): key = "person/\(id)"
            }
            return Course(thread: thread, route: thread.route, seed: BotanicalSeed.hash(key))
        }
        var segmentsByRow = Array(repeating: [Segment](), count: max(0, rowCount - 1))
        for course in courses {
            for index in 0..<max(0, course.route.count - 1) {
                let row = Int(course.route[index].y / NetworkLayout.rowSpacing)
                guard segmentsByRow.indices.contains(row) else { continue }
                segmentsByRow[row].append(segment(course, index: index, rootX: rootX, laneWidth: laneWidth))
            }
            // A person present in just one moment still has a visible, selectable-by-name thread.
            if course.route.count == 1, let point = course.route.first {
                let row = Int(point.y / NetworkLayout.rowSpacing)
                guard rows.indices.contains(row) else { continue }
                let center = CGPoint(x: rootX + (course.thread.id == .root ? 0 : CGFloat(point.x) * laneWidth), y: CGFloat(row) * rowHeight + rowHeight / 2)
                let points = [CGPoint(x: center.x - 0.7, y: center.y - 11), center, CGPoint(x: center.x + 0.4, y: center.y + 11)]
                let firstLength = hypot(0.7, 11)
                let length = firstLength + hypot(0.4, 11)
                rows[row].strokes.append(Stroke(
                    id: course.thread.id, highlighted: course.thread.isHighlighted,
                    path: lightPath(points), centerline: points, distances: [0, firstLength, length]
                ))
                threadLengths[course.thread.id] = length
            }
        }

        let rowByID = Dictionary(uniqueKeysWithValues: layout.nodes.enumerated().map { ($0.element.momentID, $0.offset) })
        // Long braids open at each supplied lane stop before joining again. This keeps
        // every skipped-row stop intact and keeps absent people away from the stem knots.
        for cord in layout.cords {
            guard let from = rowByID[cord.from], let to = rowByID[cord.to], from < to else { continue }
            let members = cord.members.filter { $0 != .root }
            guard members.count > 1 else { continue }
            for row in from..<to {
                let indices = members.compactMap { id in segmentsByRow[row].firstIndex { $0.course.thread.id == id } }
                guard indices.count == members.count, let first = indices.first else { continue }
                let count = segmentsByRow[row][first].points.count
                var centers: [CGPoint] = []
                for sample in 0..<count {
                    let t = CGFloat(sample) / CGFloat(count - 1)
                    let merge = min(1, min(t, 1 - t) / 0.27)
                    let blend = merge * merge * (3 - 2 * merge)
                    let x = indices.reduce(CGFloat.zero) { $0 + segmentsByRow[row][$1].points[sample].x } / CGFloat(indices.count)
                    let y = segmentsByRow[row][first].points[sample].y
                    centers.append(CGPoint(x: x, y: y))
                    for (slot, index) in indices.enumerated() {
                        let offset = (CGFloat(slot) - CGFloat(indices.count - 1) / 2) * 0.85
                        let originalX = segmentsByRow[row][index].points[sample].x
                        segmentsByRow[row][index].points[sample].x = originalX * (1 - blend) + (x + offset) * blend
                    }
                }
                // The bright cord occupies only the merged middle of the routes.
                let band = Band(path: lightPath(Array(centers[13...35])), members: Set(members))
                rows[row].bundles.append(band)
                rows[row + 1].bundles.append(band)
            }
        }

        for segments in segmentsByRow {
            for segment in segments {
                let thread = segment.course.thread
                var distance = threadLengths[thread.id, default: 0]
                var distances = [distance]
                for index in 1..<segment.points.count {
                    let a = segment.points[index - 1]
                    let b = segment.points[index]
                    distance += hypot(b.x - a.x, b.y - a.y)
                    distances.append(distance)
                }
                threadLengths[thread.id] = distance
                let stroke = Stroke(
                    id: thread.id, highlighted: thread.isHighlighted,
                    path: lightPath(segment.points), centerline: segment.points, distances: distances
                )
                rows[segment.row].strokes.append(stroke)
                rows[segment.row + 1].strokes.append(stroke)
            }
        }
        for index in rows.indices {
            // Two adjoining segments of one color share one halo layer per row.
            let grouped = Dictionary(grouping: rows[index].strokes, by: \.id)
            rows[index].strokes = grouped.map { id, strokes in
                var path = Path()
                for stroke in strokes { path.addPath(stroke.path) }
                let samples = strokes.flatMap { Array(zip($0.centerline, $0.distances)) }.sorted { $0.0.y < $1.0.y }
                return Stroke(id: id, highlighted: strokes[0].highlighted, path: path,
                              centerline: samples.map(\.0), distances: samples.map(\.1))
            }.sorted {
                if rank($0) != rank($1) { return rank($0) < rank($1) }
                if case .person(let a) = $0.id, case .person(let b) = $1.id { return a < b }
                return false
            }
        }
        return BotanicalDrawing(width: width, rootX: rootX, rows: rows, threadLengths: threadLengths)
    }

    private static func rank(_ stroke: Stroke) -> Int {
        stroke.id == .root ? 2 : stroke.highlighted ? 1 : 0
    }

    private static func segment(_ course: Course, index: Int, rootX: CGFloat, laneWidth: CGFloat) -> Segment {
        let route = course.route
        let a = route[index]
        let b = route[index + 1]
        let isRoot = course.thread.id == .root
        let row = Int(a.y / NetworkLayout.rowSpacing)
        let seed = course.seed &+ UInt64(row) &* 131
        // Neighboring tangents soften the repeated S shape while preserving the supplied stops.
        let ax = isRoot ? 0 : CGFloat(a.x) * laneWidth
        let bx = isRoot ? 0 : CGFloat(b.x) * laneWidth
        let before = isRoot ? 0 : CGFloat(route[max(0, index - 1)].x) * laneWidth
        let after = isRoot ? 0 : CGFloat(route[min(route.count - 1, index + 2)].x) * laneWidth
        let tangentA = tangent(before: before, at: ax, after: bx)
        let tangentB = tangent(before: ax, at: bx, after: after)
        let amplitude = (isRoot ? 0.7 : 1.4) * (0.5 + BotanicalSeed.unit(seed, 1))
        let phase = BotanicalSeed.unit(seed, 2) * .pi * 2
        var points: [CGPoint] = []
        for sample in 0...48 {
            let t = CGFloat(sample) / 48
            let t2 = t * t
            let t3 = t2 * t
            let x = (2 * t3 - 3 * t2 + 1) * ax + (t3 - 2 * t2 + t) * tangentA
                + (-2 * t3 + 3 * t2) * bx + (t3 - t2) * tangentB
            let envelope = pow(sin(.pi * t), 2)
            let irregularity = sin(t * .pi * 2 + phase) * amplitude * envelope
            points.append(CGPoint(x: rootX + x + irregularity, y: (CGFloat(row) + t) * rowHeight + rowHeight / 2))
        }
        return Segment(course: course, row: row, points: points)
    }

    private static func tangent(before: CGFloat, at point: CGFloat, after: CGFloat) -> CGFloat {
        let incoming = point - before
        let outgoing = after - point
        guard incoming * outgoing > 0 else { return 0 }
        return min(abs(incoming), abs(outgoing)) * (incoming > 0 ? 1 : -1)
    }

    private static func lightPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        return path
    }
}
