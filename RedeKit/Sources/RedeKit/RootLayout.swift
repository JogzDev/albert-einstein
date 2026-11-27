import Foundation

/// Confirmed presence is supplied per photo, never as a union over a moment.
public struct RootPhoto: Hashable, Sendable {
    public let id: String
    public let date: Date?
    public let personIDs: Set<String>
    public init(id: String, date: Date?, personIDs: Set<String>) {
        self.id = id; self.date = date; self.personIDs = personIDs
    }
}

public struct RootMoment: Hashable, Sendable {
    public let id: String
    public let date: Date?
    public let photos: [RootPhoto]
    public init(id: String, date: Date?, photos: [RootPhoto]) {
        self.id = id; self.date = date; self.photos = photos
    }
}

/// A finite, deterministic layout. Coordinates are in lanes and time bands, newest first.
public struct RootLayout: Hashable, Sendable {
    public struct Node: Hashable, Sendable, Identifiable {
        public let id: String
        public let momentID: String
        public let personIDs: Set<String>
        public let photoIDs: [String]
        public let date: Date?
        public let x: Double
        public let y: Double
        /// Distinct known calendar days in this mini album. Undated photos add no day.
        public let dayCount: Int
    }
    public struct Band: Hashable, Sendable, Identifiable {
        public let id: String
        public let date: Date?
        public let nodes: [Node]
    }
    public struct Point: Hashable, Sendable {
        public let x: Double
        public let y: Double
        public let nodeID: String?
    }
    public struct Root: Hashable, Sendable, Identifiable {
        public let id: String
        public let lane: Double
        public let dayCount: Int
        public let nodeIDs: [String]
        /// Starts at the trunk, opens to the lane, visits only evidenced appearances.
        public let route: [Point]
    }
    public let bands: [Band]
    public let roots: [Root]
    public var nodes: [Node] { bands.flatMap(\.nodes) }
    public var lanes: [String: Double] { Dictionary(uniqueKeysWithValues: roots.map { ($0.id, $0.lane) }) }

    /// Planting order is part of the input: appending a person preserves all earlier lanes.
    /// Cached lanes also preserve positions across imports/renaming. The owner always owns zero.
    public init(moments: [RootMoment], plantedIDs: [String], ownerID: String?,
                previousLanes: [String: Double] = [:], calendar: Calendar = .current) {
        var seen = Set<String>()
        let people = ((ownerID.map { [$0] } ?? []) + plantedIDs).filter { seen.insert($0).inserted }
        let planted = Set(people)
        var affinity: [String: [String: Set<Date>]] = [:]
        var days: [String: Set<Date>] = [:]
        for photo in moments.flatMap(\.photos) {
            let members = photo.personIDs.intersection(planted)
            guard let date = photo.date else { continue }
            let day = calendar.startOfDay(for: date)
            for person in members {
                days[person, default: []].insert(day)
                for other in members where other != person {
                    affinity[person, default: [:]][other, default: []].insert(day)
                }
            }
        }
        var lanes: [String: Double] = [:]
        if let ownerID { lanes[ownerID] = 0 }
        for id in people where id != ownerID {
            if let lane = previousLanes[id], lane != 0, !lanes.values.contains(lane) { lanes[id] = lane }
        }
        for id in people where lanes[id] == nil {
            let anchor = lanes.keys.sorted {
                let a = affinity[id]?[$0]?.count ?? 0, b = affinity[id]?[$1]?.count ?? 0
                return a == b ? $0 < $1 : a > b
            }.first
            let center = anchor.flatMap { lanes[$0] } ?? 0
            let candidates = (-people.count...people.count).filter { $0 != 0 && !lanes.values.contains(Double($0)) }
            let positiveCount = lanes.values.filter { $0 > 0 }.count
            let negativeCount = lanes.values.filter { $0 < 0 }.count
            let preferRight = positiveCount <= negativeCount
            let best = candidates.sorted {
                let a = abs(Double($0) - center), b = abs(Double($1) - center)
                if a != b { return a < b }
                if ($0 > 0) != ($1 > 0) { return ($0 > 0) == preferRight }
                return abs($0) < abs($1)
            }.first ?? 1
            lanes[id] = Double(best)
        }
        var momentSeen = Set<String>(), photoSeen = Set<String>()
        let ordered = moments.filter { momentSeen.insert($0.id).inserted }.sorted {
            if $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            return $0.id < $1.id
        }
        var bands: [Band] = []
        for moment in ordered {
            var groups: [Set<String>: [RootPhoto]] = [:]
            for photo in moment.photos where photoSeen.insert(photo.id).inserted {
                let members = photo.personIDs.intersection(planted)
                if !members.isEmpty { groups[members, default: []].append(photo) }
            }
            guard !groups.isEmpty else { continue }
            let keys = groups.keys.sorted {
                let a = $0.reduce(0.0) { $0 + lanes[$1, default: 0] } / Double($0.count)
                let b = $1.reduce(0.0) { $0 + lanes[$1, default: 0] } / Double($1.count)
                return a == b ? $0.sorted().lexicographicallyPrecedes($1.sorted()) : a < b
            }
            let desired = keys.map { members in members.reduce(0.0) { $0 + lanes[$1, default: 0] } / Double(members.count) }
            // Separate covers while retaining the participants' barycenter for an isolated meeting.
            var xs = desired
            for i in xs.indices.dropFirst() { xs[i] = max(xs[i], xs[i - 1] + 1.35) }
            let correction = (zip(xs, desired).reduce(0.0) { $0 + $1.0 - $1.1 }) / Double(xs.count)
            let y = Double(bands.count) + 1
            let nodes = keys.enumerated().map { index, members in
                let photos = groups[members]!.sorted {
                    $0.date == $1.date ? $0.id < $1.id : ($0.date ?? .distantPast) < ($1.date ?? .distantPast)
                }
                // Length prefixes prevent collisions even when identifiers contain separators.
                let parts = [moment.id] + members.sorted()
                let id = parts.map { "\($0.utf8.count):\($0)" }.joined()
                return Node(id: id, momentID: moment.id, personIDs: members, photoIDs: photos.map(\.id),
                            date: moment.date, x: xs[index] - correction, y: y,
                            dayCount: Set(photos.compactMap { $0.date.map { calendar.startOfDay(for: $0) } }).count)
            }
            bands.append(Band(id: moment.id, date: moment.date, nodes: nodes))
        }
        self.bands = bands
        roots = people.map { id in
            let lane = lanes[id, default: 0]
            let appearances = bands.flatMap(\.nodes).filter { $0.personIDs.contains(id) }
            var route = [Point(x: 0, y: 0, nodeID: nil), Point(x: lane, y: 0.45, nodeID: nil)]
            var lastY = 0.45
            for band in bands {
                let visits = band.nodes.filter { $0.personIDs.contains(id) }
                guard !visits.isEmpty else { continue }
                let y = visits[0].y
                // A lane stop on both sides of each encounter avoids false shared stretches.
                if y - 0.3 > lastY { route.append(Point(x: lane, y: y - 0.3, nodeID: nil)) }
                for (index, node) in visits.enumerated() {
                    if index > 0 { route.append(Point(x: lane, y: y, nodeID: nil)) }
                    route.append(Point(x: node.x, y: y, nodeID: node.id))
                }
                route.append(Point(x: lane, y: y + 0.3, nodeID: nil))
                lastY = y + 0.3
            }
            return Root(id: id, lane: lane, dayCount: days[id]?.count ?? 0,
                        nodeIDs: appearances.map(\.id), route: route)
        }.sorted { $0.lane < $1.lane }
    }
}
