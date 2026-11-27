import Foundation

public struct LayoutMoment: Hashable, Sendable {
    public let id: String
    public let personIDs: Set<String>

    public init(id: String, personIDs: Set<String>) {
        self.id = id
        self.personIDs = personIDs
    }
}

public enum ThreadID: Hashable, Sendable {
    case root
    case person(String)
}

public struct NetworkLayout: Sendable {
    public struct Point: Hashable, Sendable {
        public let momentID: String
        public let x: Double
        public let y: Double
    }

    public struct Thread: Hashable, Sendable, Identifiable {
        public let id: ThreadID
        public let lane: Double
        /// The moments containing this thread, in input order.
        public let points: [Point]
        public let isHighlighted: Bool

        /// The path to draw: the points, plus a stop in the thread's own lane on every row it skips,
        /// so a thread never runs through a moment it isn't part of. Stops have an empty `momentID`.
        public var route: [Point] {
            var route: [Point] = []
            for (previous, point) in zip([nil] + points, points) {
                if let previous {
                    var y = previous.y + NetworkLayout.rowSpacing
                    while y < point.y {
                        route.append(Point(momentID: "", x: lane, y: y))
                        y += NetworkLayout.rowSpacing
                    }
                }
                route.append(point)
            }
            return route
        }
    }

    /// Threads sharing a hop, ordered by lane.
    public struct Cord: Hashable, Sendable {
        public let from: String
        public let to: String
        public let members: [ThreadID]
    }

    public static let rowSpacing: Double = 1
    public static let laneSpacing: Double = 1
    public static let slotSpacing: Double = 0.2
    public static let highlightedCount = 8

    /// One point per unique moment, in input order. Every moment sits on the root's lane (x = 0),
    /// so the root comes down calm like a trunk and people's threads come in to meet it.
    public let nodes: [Point]
    /// The root first, then people in ascending lane order.
    public let threads: [Thread]
    /// Ordered by the input positions of the source and destination moments.
    public let cords: [Cord]

    /// Index zero is closest to the surface. The caller decides the display order.
    /// Empty input produces empty nodes, threads and cords.
    public init(moments: [LayoutMoment]) {
        var seen = Set<String>()
        let moments = moments.filter { seen.insert($0.id).inserted }
        var counts: [String: Int] = [:]
        var affinity: [String: [String: Int]] = [:]
        for moment in moments {
            let people = moment.personIDs.sorted()
            for person in people {
                counts[person, default: 0] += 1
                for companion in people where companion != person {
                    affinity[person, default: [:]][companion, default: 0] += 1
                }
            }
        }
        let rankedPeople = counts.keys.sorted {
            if counts[$0] != counts[$1] { return counts[$0, default: 0] > counts[$1, default: 0] }
            return $0 < $1
        }
        let highlighted = Set(rankedPeople.prefix(Self.highlightedCount))

        // The baseline follows frequency order, alternating +1, -1, +2, -2, ... .
        let baselineLanes = Dictionary(uniqueKeysWithValues: rankedPeople.enumerated().map {
            let distance = $0.offset / 2 + 1
            return ($0.element, $0.offset.isMultiple(of: 2) ? distance : -distance)
        })
        let baselineOrder = rankedPeople.sorted { baselineLanes[$0, default: 0] < baselineLanes[$1, default: 0] }
        let baseline = Self(moments: moments, peopleByLane: baselineOrder, highlighted: highlighted)

        // Greedily place the most frequent companion next to the previous person.
        // Frequency and ID break ties, including the start of a disconnected group.
        var remaining = rankedPeople
        var companionOrder: [String] = []
        while !remaining.isEmpty {
            var bestIndex = 0
            if let previous = companionOrder.last {
                for index in remaining.indices {
                    let score = affinity[previous]?[remaining[index]] ?? 0
                    let bestScore = affinity[previous]?[remaining[bestIndex]] ?? 0
                    if score > bestScore {
                        bestIndex = index
                    }
                }
            }
            companionOrder.append(remaining.remove(at: bestIndex))
        }
        let companion = Self(moments: moments, peopleByLane: companionOrder, highlighted: highlighted)
        self = companion.crossingCount < baseline.crossingCount ? companion : baseline
    }

    private struct HopSpan: Hashable {
        let from: Int
        let to: Int
    }

    private init(moments: [LayoutMoment], peopleByLane: [String], highlighted: Set<String>) {
        guard !moments.isEmpty else {
            nodes = []
            threads = []
            cords = []
            return
        }
        let negativeCount = peopleByLane.count / 2
        let lanes = [0.0] + peopleByLane.indices.map { index in
            let lane = index < negativeCount ? index - negativeCount : index - negativeCount + 1
            return Double(lane) * Self.laneSpacing
        }
        let threadIndex = Dictionary(uniqueKeysWithValues: peopleByLane.enumerated().map {
            ($0.element, $0.offset + 1)
        })
        var nodes: [Point] = []
        var points = Array(repeating: [Point](), count: lanes.count)
        for (row, moment) in moments.enumerated() {
            let members = ([0] + moment.personIDs.compactMap { threadIndex[$0] }).sorted {
                lanes[$0] < lanes[$1]
            }
            let y = Double(row) * Self.rowSpacing
            nodes.append(Point(momentID: moment.id, x: 0, y: y))
            for (slot, member) in members.enumerated() {
                let offset = Double(slot) - Double(members.count - 1) / 2
                points[member].append(Point(momentID: moment.id, x: offset * Self.slotSpacing, y: y))
            }
        }
        self.nodes = nodes
        threads = [Thread(id: .root, lane: 0, points: points[0], isHighlighted: true)]
            + peopleByLane.enumerated().map { index, person in
                Thread(
                    id: .person(person), lane: lanes[index + 1], points: points[index + 1],
                    isHighlighted: highlighted.contains(person)
                )
            }

        let rowByID = Dictionary(uniqueKeysWithValues: moments.enumerated().map { ($0.element.id, $0.offset) })
        var membersBySpan: [HopSpan: [ThreadID]] = [:]
        for thread in threads.sorted(by: { $0.lane < $1.lane }) {
            for (from, to) in zip(thread.points, thread.points.dropFirst()) {
                let span = HopSpan(from: rowByID[from.momentID]!, to: rowByID[to.momentID]!)
                membersBySpan[span, default: []].append(thread.id)
            }
        }
        let spans = membersBySpan.keys.filter { membersBySpan[$0]!.count >= 2 }.sorted {
            if $0.from != $1.from { return $0.from < $1.from }
            return $0.to < $1.to
        }
        // There is one maximal cord per span, so a third sorting key is unnecessary.
        cords = spans.map {
            Cord(from: moments[$0.from].id, to: moments[$0.to].id, members: membersBySpan[$0]!)
        }
    }

    private struct Hop {
        let from: Point
        let to: Point

        func x(at y: Double) -> Double {
            // Preserve exact endpoints so touching never becomes a strict sign change.
            if y == from.y { return from.x }
            if y == to.y { return to.x }
            let remaining = to.y - y
            let elapsed = y - from.y
            return (remaining * from.x + elapsed * to.x) / (to.y - from.y)
        }
    }

    /// Pairs of route segments whose horizontal order strictly reverses during a positive overlap.
    /// Segments sharing both endpoint moments belong to the same cord and are excluded.
    public var crossingCount: Int {
        let hops = threads.flatMap { thread in
            zip(thread.route, thread.route.dropFirst()).map { Hop(from: $0, to: $1) }
        }.sorted { $0.from.y < $1.from.y }
        var count = 0
        for (index, first) in hops.enumerated() {
            for second in hops.dropFirst(index + 1) {
                if second.from.y >= first.to.y { break }
                if !first.from.momentID.isEmpty, !first.to.momentID.isEmpty,
                   first.from.momentID == second.from.momentID,
                   first.to.momentID == second.to.momentID { continue }
                let top = second.from.y
                let bottom = min(first.to.y, second.to.y)
                let topDifference = first.x(at: top) - second.x(at: top)
                let bottomDifference = first.x(at: bottom) - second.x(at: bottom)
                if (topDifference < 0 && bottomDifference > 0)
                    || (topDifference > 0 && bottomDifference < 0) {
                    count += 1
                }
            }
        }
        return count
    }
}
