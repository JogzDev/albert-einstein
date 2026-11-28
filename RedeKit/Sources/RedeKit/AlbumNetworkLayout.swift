import Foundation

/// Deterministic geometry shared by the touch network and its television presentation.
public struct AlbumNetworkLayout: Sendable {
    public static let portraitSize: CGFloat = 44
    public static let rootSize: CGFloat = 60
    public static let photoSize: CGFloat = 44
    private static let featuredSize: CGFloat = 64
    private static let columnPitch: CGFloat = 82
    private static let rowPitch: CGFloat = 72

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
        public let side: CGFloat
    }

    public struct Curve: Sendable, Equatable {
        public let start: CGPoint
        public let first: CGPoint
        public let second: CGPoint
        public let end: CGPoint

        var samples: [CGPoint] {
            let steps = max(8, Int(ceil(AlbumNetworkLayout.distance(start, end) / 10)))
            return (0...steps).map { index in
                let t = CGFloat(index) / CGFloat(steps), s = 1 - t
                let a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
                return CGPoint(x: a * start.x + b * first.x + c * second.x + d * end.x,
                               y: a * start.y + b * first.y + c * second.y + d * end.y)
            }
        }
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
        public let curves: [Curve]
        var points: [CGPoint] { curves.flatMap(\.samples) }
    }

    public let size: CGSize
    public let center: CGPoint
    public let hub: CGPoint
    public let people: [PersonNode]
    public let photos: [PhotoNode]
    public let featuredPhotoID: String?
    public let roots: [Root]

    public init(personIDs: [String], sharedPhotos: [AlbumGraph.Photo], viewport: CGSize, margin: CGFloat = 8,
                pairCounts: [AlbumGraph.Pair: Int] = [:]) {
        var seen = Set<String>()
        let ids = personIDs.filter { seen.insert($0).inserted }
        let focus = sharedPhotos.filter { !$0.personIDs.isDisjoint(with: seen) }
        if focus.isEmpty {
            self = Self.overview(ids, weights: pairCounts, viewport: viewport, margin: margin)
        } else {
            self = Self.focus(ids, photos: focus, viewport: viewport, margin: margin)
        }
    }

    private init(size: CGSize, hub: CGPoint, people: [PersonNode], photos: [PhotoNode], featuredPhotoID: String? = nil,
                 roots: [Root]) {
        self.size = size
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        self.hub = hub
        self.people = people
        self.photos = photos
        self.featuredPhotoID = featuredPhotoID
        self.roots = roots
    }

    private static func overview(_ ids: [String], weights: [AlbumGraph.Pair: Int], viewport: CGSize,
                                 margin: CGFloat) -> Self {
        let width = max(viewport.width, 2 * columnPitch + 2 * margin)
        let bands = min(max(1, (ids.count + 1) / 2), max(1, Int((width - 2 * margin) / (2 * columnPitch))))
        let groups = connectedGroups(ids, count: bands, weights: weights)
        let bandWidth = (width - 2 * margin) / CGFloat(bands)
        let depth = max(1, groups.map { ($0.count + 1) / 2 }.max() ?? 1)
        let firstY = margin + 130 + min(40, max(0, (width - 390) * 0.08))
        let height = max(viewport.height, firstY + CGFloat(depth - 1) * rowPitch + margin + 71)
        let step = max(rowPitch, min(116, (height - firstY - margin - 71) / CGFloat(max(1, depth - 1))))
        let hub = CGPoint(x: width / 2, y: margin + rootSize / 2 + 6)
        let size = CGSize(width: width, height: height)
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
        let halfChannel = max(5, min(15, bandWidth / 2 - 76))
        var nodes: [PersonNode] = []
        var lanes: [ClosedRange<CGFloat>] = []
        for (band, group) in groups.enumerated() {
            let bandStart = margin + CGFloat(band) * bandWidth
            let midpoint = bandStart + bandWidth / 2
            let left = (bandStart + 38)...(midpoint - halfChannel - 36)
            let right = (midpoint + halfChannel + 36)...(bandStart + bandWidth - 38)
            for (index, id) in group.enumerated() {
                let lane = index.isMultiple(of: 2) ? left : right
                let x = (lane.lowerBound + lane.upperBound) / 2
                let stagger: CGFloat = index.isMultiple(of: 2) ? -12 : 19
                let y = firstY + CGFloat(index / 2) * step + stagger + sin(Double(band) * 2.9) * 12
                nodes.append(person(id, at: CGPoint(x: x, y: y)))
                lanes.append(lane)
            }
        }

        // The stems have their own empty channels. Move the leaves freely in the remaining space.
        for index in nodes.indices {
            let node = nodes[index]
            let drift = CGPoint(x: sin(Double(index) * 2.07 + 0.8) * 26,
                                y: cos(Double(index) * 1.87) * min(17, (step - 60) / 2))
            for fraction in [1.0, 0.56] {
                let lane = lanes[index]
                let x = max(lane.lowerBound, min(lane.upperBound, node.point.x + drift.x * fraction))
                let next = person(node.id, at: CGPoint(x: x, y: node.point.y + drift.y * fraction))
                if bounds.contains(next.bounds), !nodes.indices.contains(where: {
                    $0 != index && nodes[$0].bounds.insetBy(dx: -3, dy: -3).intersects(next.bounds)
                }) {
                    nodes[index] = next
                    break
                }
            }
        }

        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let startY = max(hub.y + 27, (nodes.map(\.portrait.minY).min() ?? firstY) - 19)
        var roots: [Root] = []
        for (band, ids) in groups.enumerated() {
            let bandCenter = margin + (CGFloat(band) + 0.5) * bandWidth
            let amplitude = halfChannel - 1
            let phase = Double(band) * 1.6 + 0.8
            let rate = 2 * .pi / (166 + Double(band % 3) * 21)
            func wave(_ y: CGFloat) -> CGFloat { bandCenter + amplitude * sin(rate * (y - startY) + phase) }
            func slope(_ y: CGFloat) -> CGFloat { amplitude * rate * cos(rate * (y - startY) + phase) }
            func inChannel(_ x: CGFloat) -> CGFloat { max(bandCenter - halfChannel, min(bandCenter + halfChannel, x)) }

            var junction = CGPoint(x: wave(startY), y: startY)
            let spread = junction.x - hub.x
            let rise = junction.y - hub.y
            let first = CGPoint(x: hub.x + spread * 0.42 + (spread >= 0 ? -7 : 7), y: hub.y + rise * 0.12)
            let tangent = rise * 0.46
            let second = CGPoint(x: junction.x - slope(startY) * tangent, y: junction.y - tangent)
            roots.append(Root(id: roots.count, kind: .stem, people: Set(ids),
                              curves: [Curve(start: hub, first: first, second: second, end: junction)]))
            let leaves = ids.compactMap { byID[$0] }.sorted { ($0.point.y, $0.id) < ($1.point.y, $1.id) }
            for (offset, leaf) in leaves.enumerated() {
                let forkY = max(leaf.point.y - 15, junction.y)
                if forkY - junction.y > 2 {
                    let fork = CGPoint(x: wave(forkY), y: forkY)
                    let span = (forkY - junction.y) / 3
                    let first = CGPoint(x: inChannel(junction.x + slope(junction.y) * span), y: junction.y + span)
                    let second = CGPoint(x: inChannel(fork.x - slope(fork.y) * span), y: fork.y - span)
                    let branch = Curve(start: junction, first: first, second: second, end: fork)
                    roots.append(Root(id: roots.count, kind: .stem, people: Set(leaves[offset...].map(\.id)),
                                      curves: [branch]))
                    junction = fork
                }
                let avoiding = nodes.map { $0.id == leaf.id ? $0.label : $0.bounds }
                if !add(.person(leaf.id), people: [leaf.id], from: junction, to: leaf.point, avoiding: avoiding,
                        bounds: bounds, roots: &roots), junction != hub {
                    add(.person(leaf.id), people: [leaf.id], from: hub, to: leaf.point, avoiding: avoiding,
                        bounds: bounds, roots: &roots)
                }
            }
        }
        return Self(size: size, hub: hub, people: nodes, photos: [], roots: roots)
    }

    /// Fill each branch with the best-linked people first. Keep the album order for ties.
    private static func connectedGroups(_ ids: [String], count: Int, weights: [AlbumGraph.Pair: Int]) -> [[String]] {
        var waiting = ids
        var groups: [[String]] = []
        for band in 0..<count where !waiting.isEmpty {
            let countHere = (waiting.count + count - band - 1) / (count - band)
            var group: [String] = []
            var strongest = waiting.map { id in
                waiting.lazy.filter { $0 != id }.map { weights[.init(id, $0), default: 0] }.max() ?? 0
            }
            var affinity = Array(repeating: 0, count: waiting.count)
            for _ in 0..<countHere {
                guard let best = affinity.indices.max(by: {
                    (affinity[$0], strongest[$0], -$0) < (affinity[$1], strongest[$1], -$1)
                }) else { break }
                let chosen = waiting.remove(at: best)
                group.append(chosen)
                affinity.remove(at: best)
                strongest.remove(at: best)
                for index in waiting.indices {
                    affinity[index] += weights[.init(chosen, waiting[index]), default: 0]
                }
            }
            groups.append(group)
        }
        return groups
    }

    private static func focus(_ ids: [String], photos: [AlbumGraph.Photo], viewport: CGSize, margin: CGFloat) -> Self {
        let featured = ids.count > 1 ? photos.enumerated().filter { $0.element.personIDs.count > 1 }
            .max { ($0.element.personIDs.count, -$0.offset) < ($1.element.personIDs.count, -$1.offset) }?.element : nil
        let remainingPhotos = photos.filter { $0.id != featured?.id }
        let width = max(viewport.width, 2 * columnPitch + 2 * margin)
        let columns = max(2, Int((width - 2 * margin) / columnPitch))
        var rows = max(4, (ids.count + remainingPhotos.count + columns - 1) / columns)
        var height: CGFloat
        var middle: CGPoint
        var anchored: [PersonNode]
        var slots: [CGPoint]
        repeat {
            let gridHeight = max(rows < 6 ? 280 : 0, CGFloat(rows) * rowPitch) + 2 * margin
            height = max(viewport.height, gridHeight)
            middle = CGPoint(x: width / 2, y: height / 2)
            anchored = []
            if ids.count == 1 { anchored = [person(ids[0], at: middle)] }
            if ids.count == 2 {
                let span = min((width - 2 * margin) * 0.31, (width - 2 * margin) / 2 - 38)
                anchored = [person(ids[0], at: CGPoint(x: middle.x - span, y: middle.y - 16)),
                            person(ids[1], at: CGPoint(x: middle.x + span, y: middle.y + 14))]
            }
            let protected = anchored.map(\.bounds) + (featured == nil ? [] : [box(at: middle, side: featuredSize)])
            slots = focusSlots(columns: columns, rows: rows, size: CGSize(width: width, height: gridHeight),
                               top: (height - gridHeight) / 2, margin: margin).filter { point in
                let seat = person("", at: point).bounds.insetBy(dx: -5, dy: -5)
                return !protected.contains { $0.intersects(seat) }
            }
            rows += 1
        } while slots.count < ids.count - anchored.count + remainingPhotos.count

        let size = CGSize(width: width, height: height)
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
        var nodes = anchored
        for (index, id) in ids.dropFirst(anchored.count).enumerated() {
            let angle = -.pi / 2 + Double(index) * 2.399963
            let target = CGPoint(x: middle.x + cos(angle) * width * 0.29,
                                 y: middle.y + sin(angle) * min(150, height * 0.24))
            nodes.append(person(id, at: removeNearest(target, from: &slots)))
        }
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var prints: [PhotoNode] = featured.map { [.init(id: $0.id, point: middle, side: featuredSize)] } ?? []
        for (index, photo) in remainingPhotos.enumerated() {
            let endpoints = photo.personIDs.sorted().compactMap { byID[$0]?.point }
            guard !endpoints.isEmpty else { continue }
            let angle = Double(index) * 2.399963 + 0.52
            let count = CGFloat(endpoints.count)
            let mean = CGPoint(x: endpoints.reduce(0) { $0 + $1.x } / count,
                               y: endpoints.reduce(0) { $0 + $1.y } / count)
            let target: CGPoint
            if ids.count == 1 {
                let radius = min(width * 0.42, 74 + sqrt(CGFloat(index)) * 15)
                target = CGPoint(x: middle.x + cos(angle) * radius, y: middle.y + sin(angle) * radius * 1.24)
            } else if endpoints.count > 1 {
                target = CGPoint(x: mean.x + cos(angle) * 32, y: mean.y + sin(angle) * 43)
            } else {
                let dx = mean.x - middle.x, dy = mean.y - middle.y
                let reach = 59 / max(1, hypot(dx, dy))
                target = CGPoint(x: mean.x + dx * reach + cos(angle) * 22,
                                 y: mean.y + dy * reach + sin(angle) * 67)
            }
            prints.append(.init(id: photo.id, point: removeNearest(target, from: &slots), side: photoSize))
        }
        let photoByID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var roots: [Root] = []
        for print in prints {
            guard let photo = photoByID[print.id] else { continue }
            let otherPhotos = prints.filter { $0.id != print.id }.map { box(at: $0.point, side: $0.side) }
            for id in photo.personIDs.sorted() {
                guard let person = byID[id] else { continue }
                let obstacles = nodes.map { $0.id == id ? $0.label : $0.bounds } + otherPhotos
                add(.sharedPhoto(photoID: photo.id, personID: id), people: [id], from: person.point,
                    to: print.point, avoiding: obstacles, bounds: bounds, roots: &roots)
            }
        }
        return Self(size: size, hub: middle, people: nodes, photos: prints, featuredPhotoID: featured?.id, roots: roots)
    }

    private static func focusSlots(columns: Int, rows: Int, size: CGSize, top: CGFloat, margin: CGFloat) -> [CGPoint] {
        let pitchX = (size.width - 2 * margin) / CGFloat(columns)
        let pitchY = (size.height - 2 * margin) / CGFloat(rows)
        return (0..<rows).flatMap { row in
            (0..<columns).map { column in
                let dx = sin(Double(row * 7 + column * 3)) * min(19, (pitchX - 76) / 2)
                let dy = sin(Double(row * 3 - column * 7)) * min(16, (pitchY - 66) / 2)
                return CGPoint(x: margin + (CGFloat(column) + 0.5) * pitchX + dx,
                               y: top + margin + (CGFloat(row) + 0.5) * pitchY + dy)
            }
        }.filter { person("", at: $0).bounds.maxY <= top + size.height - margin }
    }

    private static func removeNearest(_ target: CGPoint, from slots: inout [CGPoint]) -> CGPoint {
        let index = slots.indices.min { distance(slots[$0], target) < distance(slots[$1], target) }!
        return slots.remove(at: index)
    }

    private static func person(_ id: String, at point: CGPoint) -> PersonNode {
        PersonNode(id: id, portrait: box(at: point, side: portraitSize),
                   label: CGRect(x: point.x - 36, y: point.y + 25, width: 72, height: 16))
    }

    @discardableResult
    private static func add(_ kind: Root.Kind, people: Set<String>, from start: CGPoint, to end: CGPoint,
                            avoiding obstacles: [CGRect], bounds: CGRect, roots: inout [Root]) -> Bool {
        var clearance = obstacles.map { $0.insetBy(dx: -3, dy: -3) }
        func clear(_ a: CGPoint, _ b: CGPoint, in obstacles: [CGRect]) -> Bool {
            !obstacles.contains { crosses(a, b, rect: $0) }
        }
        func fits(_ curve: Curve) -> Bool {
            let points = curve.samples
            return points.allSatisfy(bounds.contains) && zip(points, points.dropFirst()).allSatisfy {
                clear($0, $1, in: clearance)
            }
        }
        let sign: CGFloat = roots.count.isMultiple(of: 2) ? 1 : -1
        func flowing(_ a: CGPoint, _ b: CGPoint) -> Curve? {
            let length = distance(a, b)
            guard length > 0 else { return nil }
            let dx = b.x - a.x, dy = b.y - a.y
            let sway = min(55, length * 0.30) * sign
            for bend in [sway, -sway, sway * 0.52, -sway * 0.52, sway * 0.20, -sway * 0.20, sway * 0.035, -sway * 0.035] {
                let nx = -dy / length * bend, ny = dx / length * bend
                let curve = Curve(start: a,
                                  first: CGPoint(x: a.x + dx * 0.27 + nx, y: a.y + dy * 0.27 + ny),
                                  second: CGPoint(x: a.x + dx * 0.66 - nx * 0.68, y: a.y + dy * 0.66 - ny * 0.68),
                                  end: b)
                if fits(curve) { return curve }
            }
            return nil
        }
        if let natural = flowing(start, end) {
            roots.append(Root(id: roots.count, kind: kind, people: people, curves: [natural]))
            return true
        }

        var points = route(start, end, around: obstacles.map { $0.insetBy(dx: -7, dy: -7) }, in: bounds)
            ?? route(start, end, around: clearance, in: bounds)
        if points == nil {
            clearance = obstacles.map { $0.insetBy(dx: -1, dy: -1) }
            points = route(start, end, around: clearance, in: bounds)
        }
        guard let points else { return false }
        var curves: [Curve] = []
        var cursor = start
        for index in points.indices.dropFirst().dropLast() {
            let corner = points[index]
            let a = points[index - 1], b = points[index + 1]
            let into = interpolate(corner, a, min(0.38, 16 / max(1, distance(corner, a))))
            let out = interpolate(corner, b, min(0.38, 16 / max(1, distance(corner, b))))
            let turn = Curve(start: into, first: interpolate(into, corner, 2.0 / 3),
                             second: interpolate(out, corner, 2.0 / 3), end: out)
            if fits(turn), let before = flowing(cursor, into) {
                curves += [before, turn]
                cursor = out
            } else if let leg = flowing(cursor, corner) {
                curves.append(leg)
                cursor = corner
            } else {
                return false
            }
        }
        guard let tail = flowing(cursor, end) else { return false }
        curves.append(tail)
        roots.append(Root(id: roots.count, kind: kind, people: people, curves: curves))
        return true
    }

    private static func interpolate(_ a: CGPoint, _ b: CGPoint, _ ratio: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio)
    }

    private static func route(_ start: CGPoint, _ end: CGPoint, around obstacles: [CGRect], in bounds: CGRect) -> [CGPoint]? {
        let corners = obstacles.flatMap { obstacle -> [CGPoint] in
            let box = obstacle.insetBy(dx: -1, dy: -1)
            return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                    CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)]
        }.filter { point in bounds.contains(point) && !obstacles.contains { $0.contains(point) } }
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
                if length < best[next], !obstacles.contains(where: { crosses(points[current], points[next], rect: $0) }) {
                    best[next] = length
                    parent[next] = current
                    open.insert(next)
                }
            }
        }
        return nil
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

    private static func box(at point: CGPoint, side: CGFloat) -> CGRect {
        CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
