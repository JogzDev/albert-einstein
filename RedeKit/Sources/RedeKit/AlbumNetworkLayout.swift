import Foundation

/// Places the album's roots and routes photo connections around other portraits and their names.
public struct AlbumNetworkLayout: Sendable {
    public static let portraitSize: CGFloat = 44
    public static let rootSize: CGFloat = 60
    public static let photoSize: CGFloat = 44
    private static let columnPitch: CGFloat = 82
    private static let rowPitch: CGFloat = 68

    public struct PersonNode: Identifiable, Sendable {
        public let id: String
        public let portrait: CGRect
        public let label: CGRect
        var bounds: CGRect { portrait.union(label) }
        var point: CGPoint { CGPoint(x: portrait.midX, y: portrait.midY) }
    }

    public struct PhotoNode: Identifiable, Sendable {
        public let id: String
        public let point: CGPoint
    }

    public struct Root: Identifiable, Sendable {
        public enum Kind: Sendable, Equatable {
            case stem
            case person(String)
            case sharedPhoto(photoID: String, personID: String)
        }

        public let id: Int
        public let kind: Kind
        public let people: Set<String>
        public let points: [CGPoint]
    }

    public let size: CGSize
    public let center: CGPoint
    public let people: [PersonNode]
    public let photos: [PhotoNode]
    public let roots: [Root]

    public init(personIDs: [String], sharedPhotos: [AlbumGraph.Photo], viewport: CGSize, margin: CGFloat = 8) {
        let personIDs = Self.unique(personIDs)
        let visiblePeople = Set(personIDs)
        let sharedPhotos = sharedPhotos.filter { $0.personIDs.intersection(visiblePeople).count > 1 }
        let expanded = !sharedPhotos.isEmpty
        let seats = personIDs.count + sharedPhotos.count
        let width = max(viewport.width, 2 * Self.columnPitch + 2 * margin)
        let columns = max(2, Int((width - 2 * margin) / Self.columnPitch))
        var rows = max(2, Int((viewport.height - 2 * margin) / Self.rowPitch))
        var height: CGFloat
        var slots: [CGPoint]
        var middle: CGPoint
        repeat {
            height = max(viewport.height, CGFloat(rows) * Self.rowPitch + 2 * margin)
            middle = CGPoint(x: width / 2, y: height / 2)
            slots = Self.slots(columns: columns, rows: rows, size: CGSize(width: width, height: height),
                               margin: margin, avoid: expanded ? .null : Self.box(at: middle, side: Self.rootSize + 10))
            rows += 1
        } while slots.count < seats
        size = CGSize(width: width, height: height)
        center = middle

        var nodes: [PersonNode] = []
        for (index, id) in personIDs.enumerated() {
            // Successive people spread around the trunk and keep their places until another row is needed.
            let angle = -.pi / 3 + Double(index) * 2.399963
            func score(_ point: CGPoint) -> Double {
                let x = (point.x - middle.x) / width
                let y = (point.y - middle.y) / height
                let delta = atan2(y, x) - angle
                let preference = index.isMultiple(of: 3) ? 0.40 : 0.27
                return abs(atan2(sin(delta), cos(delta))) + 1.8 * abs(hypot(x, y) - preference)
            }
            let slot = slots.indices.min { score(slots[$0]) < score(slots[$1]) }!
            nodes.append(Self.person(id: id, at: slots.remove(at: slot), center: middle))
        }
        people = nodes
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var photoNodes: [PhotoNode] = []
        for photo in sharedPhotos {
            let endpoints = photo.personIDs.sorted().compactMap { byID[$0]?.point }
            let x = endpoints.reduce(0) { $0 + $1.x } / CGFloat(endpoints.count)
            let y = endpoints.reduce(0) { $0 + $1.y } / CGFloat(endpoints.count)
            let target = CGPoint(x: x, y: y)
            let slot = slots.indices.min { Self.distance(slots[$0], target) < Self.distance(slots[$1], target) }!
            photoNodes.append(PhotoNode(id: photo.id, point: slots.remove(at: slot)))
        }
        photos = photoNodes

        var paths: [Root] = []
        func add(_ kind: Root.Kind, people: Set<String>, from: CGPoint, to: CGPoint, avoiding obstacles: [CGRect]) {
            if let points = Self.route(from, to, avoiding: obstacles) {
                paths.append(Root(id: paths.count, kind: kind, people: people, points: points))
            }
        }
        if expanded {
            for (photo, node) in zip(sharedPhotos, photoNodes) {
                let otherPhotos = photoNodes.filter { $0.id != photo.id }.map { Self.box(at: $0.point, side: Self.photoSize) }
                for id in photo.personIDs.sorted() {
                    guard let person = byID[id] else { continue }
                    let obstacles = nodes.filter { $0.id != id }.map(\.bounds) + otherPhotos
                    add(.sharedPhoto(photoID: photo.id, personID: id), people: [id],
                        from: node.point, to: person.point, avoiding: obstacles)
                }
            }
        } else {
            let quadrants = Dictionary(grouping: nodes) { node in
                (node.point.x >= middle.x ? 1 : 0) + (node.point.y >= middle.y ? 2 : 0)
            }
            for quadrant in quadrants.keys.sorted() {
                let branches = quadrants[quadrant, default: []]
                let mean = branches.reduce(CGPoint.zero) { sum, node in
                    CGPoint(x: sum.x + node.point.x, y: sum.y + node.point.y)
                }
                let count = CGFloat(branches.count)
                let spread = CGPoint(x: mean.x / count - middle.x, y: mean.y / count - middle.y)
                let tip = CGPoint(x: middle.x + spread.x * 0.40 - spread.y * 0.08,
                                  y: middle.y + spread.y * 0.40 + spread.x * 0.08)
                let fork = branches.count > 1 && !nodes.contains { $0.bounds.insetBy(dx: -8, dy: -8).contains(tip) }
                    ? tip : middle
                if fork != middle {
                    add(.stem, people: Set(branches.map(\.id)), from: middle, to: fork, avoiding: nodes.map(\.bounds))
                }
                for node in branches {
                    add(.person(node.id), people: [node.id], from: fork, to: node.point,
                        avoiding: nodes.filter { $0.id != node.id }.map(\.bounds))
                }
            }
        }
        roots = paths
    }

    private static func slots(columns: Int, rows: Int, size: CGSize, margin: CGFloat, avoid hub: CGRect) -> [CGPoint] {
        let pitchX = (size.width - 2 * margin) / CGFloat(columns)
        let pitchY = (size.height - 2 * margin) / CGFloat(rows)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var points: [CGPoint] = []
        for row in 0..<rows {
            for column in 0..<columns {
                let staggerX = sin(Double(row * 7 + column * 3)) * min(18, (pitchX - 82) / 2)
                let staggerY = sin(Double(row * 3 - column * 7)) * min(16, (pitchY - 68) / 2)
                let point = CGPoint(x: margin + (CGFloat(column) + 0.5) * pitchX + staggerX,
                                    y: margin + (CGFloat(row) + 0.5) * pitchY + staggerY)
                if !person(id: "", at: point, center: center).bounds.intersects(hub) { points.append(point) }
            }
        }
        return points
    }

    private static func person(id: String, at point: CGPoint, center: CGPoint) -> PersonNode {
        let above: CGFloat = point.y < center.y ? -1 : 1
        let portrait = box(at: CGPoint(x: point.x, y: point.y - 9 * above), side: portraitSize)
        let label = CGRect(x: point.x - 36, y: point.y + 21 * above - 8, width: 72, height: 16)
        return PersonNode(id: id, portrait: portrait, label: label)
    }

    static func crosses(_ a: CGPoint, _ b: CGPoint, rect: CGRect) -> Bool {
        guard min(a.x, b.x) <= rect.maxX, max(a.x, b.x) >= rect.minX,
              min(a.y, b.y) <= rect.maxY, max(a.y, b.y) >= rect.minY else { return false }
        if rect.contains(a) || rect.contains(b) { return true }
        let dx = b.x - a.x, dy = b.y - a.y
        if dx != 0 {
            for x in [rect.minX, rect.maxX] {
                let t = (x - a.x) / dx
                if (0...1).contains(t), (rect.minY...rect.maxY).contains(a.y + t * dy) { return true }
            }
        }
        if dy != 0 {
            for y in [rect.minY, rect.maxY] {
                let t = (y - a.y) / dy
                if (0...1).contains(t), (rect.minX...rect.maxX).contains(a.x + t * dx) { return true }
            }
        }
        return false
    }

    private static func route(_ start: CGPoint, _ end: CGPoint, avoiding rectangles: [CGRect]) -> [CGPoint]? {
        let obstacles = rectangles.map { $0.insetBy(dx: -4, dy: -4) }
        func clear(_ a: CGPoint, _ b: CGPoint) -> Bool { !obstacles.contains { crosses(a, b, rect: $0) } }
        let dx = end.x - start.x, dy = end.y - start.y
        let bend = min(0.14, 14 / max(1, distance(start, end)))
        let curved = [start,
                      CGPoint(x: start.x + dx * 0.29 - dy * bend, y: start.y + dy * 0.29 + dx * bend),
                      CGPoint(x: start.x + dx * 0.69 + dy * bend * 0.44, y: start.y + dy * 0.69 - dx * bend * 0.44),
                      end]
        if zip(curved, curved.dropFirst()).allSatisfy({ clear($0, $1) }) { return curved }
        if clear(start, end) { return [start, end] }

        // Use obstacle corners only when the natural curve would pass through another node.
        let corners = obstacles.flatMap { obstacle -> [CGPoint] in
            let boundary = obstacle.insetBy(dx: -1, dy: -1)
            return [CGPoint(x: boundary.minX, y: boundary.minY), CGPoint(x: boundary.maxX, y: boundary.minY),
                    CGPoint(x: boundary.minX, y: boundary.maxY), CGPoint(x: boundary.maxX, y: boundary.maxY)]
        }.filter { point in !obstacles.contains { $0.contains(point) } }
        let points = [start, end] + corners
        var best = Array(repeating: CGFloat.infinity, count: points.count)
        var parent = Array(repeating: -1, count: points.count)
        var open: Set<Int> = [0]
        var visited: Set<Int> = []
        best[0] = 0
        while let current = open.min(by: {
            (best[$0] + distance(points[$0], end), $0) < (best[$1] + distance(points[$1], end), $1)
        }) {
            if current == 1 {
                var path: [CGPoint] = []
                var index = current
                while index >= 0 {
                    path.append(points[index])
                    index = parent[index]
                }
                return path.reversed()
            }
            open.remove(current)
            visited.insert(current)
            for next in points.indices where !visited.contains(next) {
                let length = best[current] + distance(points[current], points[next])
                if length < best[next], clear(points[current], points[next]) {
                    best[next] = length
                    parent[next] = current
                    open.insert(next)
                }
            }
        }
        return nil
    }

    private static func box(at point: CGPoint, side: CGFloat) -> CGRect {
        CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private static func unique(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }
    }
}
