import Accelerate

public struct FaceSample: Hashable, Sendable, Identifiable {
    public let id: String
    public let photoID: String
    public let embedding: [Float]
    public let personID: String?

    /// Faces too small to compare are dropped before this (RN07, `FaceAnalyzer.minSide` in the app).
    public init(id: String, photoID: String, embedding: [Float], personID: String? = nil) {
        self.id = id
        self.photoID = photoID
        self.embedding = embedding
        self.personID = personID
    }
}

public struct FaceSuggestion: Hashable, Sendable {
    public let personID: String?
    public let faceIDs: [String]
}

public enum FaceClustering {
    /// Average-linkage cosine distance threshold (AdaFace IR-18). Calibrated on the 124 faces of ≥3% of the photo
    /// among 1500 real photos (2026-11-12): complete linkage at 0.55 split the owner into ~10 groups; average linkage
    /// at 0.60 kept 40 of their faces in one clean group; 0.65 merged two different people.
    /// ponytail: recheck with FaceBench now that small faces (down to `FaceAnalyzer.minSide`) come in too.
    public static let maxDistance: Float = 0.60

    /// RN07 (JP, 13/11): someone new is suggested only once their face shows up in this many photos, so a screenshot,
    /// a poster or a passer-by never becomes a "Quem é?". On the 13/11 bench (1500 photos) this kept 7 of 38 groups:
    /// the owner, recurring friends, and one group of dark blobs. Lookalikes of a named person are exempt.
    public static let minPhotosForNewPerson = 5

    /// RN07 (JP, 17/11): a recurring face at a single event can also become a suggestion.
    public static let minPhotosInOneMoment = 8

    public static func suggestions(
        for faces: [FaceSample], momentByPhotoID: [String: String], minPhotos: Int = minPhotosForNewPerson
    ) -> [FaceSuggestion] {
        guard !Task.isCancelled else { return [] }
        var validFaces: [NormalizedFace] = []
        var dimensionCounts: [Int: Int] = [:]
        for face in faces.sorted(by: { $0.id < $1.id }) {
            guard !Task.isCancelled else { return [] }
            guard let embedding = normalize(face.embedding) else { continue }
            validFaces.append(NormalizedFace(sample: face, embedding: embedding))
            dimensionCounts[face.embedding.count, default: 0] += 1
        }
        // Count eligible, finite, nonzero embeddings. Ties favor the smaller dimension.
        guard let dimension = dimensionCounts.keys.sorted().max(by: {
            dimensionCounts[$0]! < dimensionCounts[$1]!
        }) else { return [] }
        var seedPhotos: [String: Set<String>] = [:]
        var samples: [NormalizedFace] = []
        for face in validFaces {
            guard !Task.isCancelled else { return [] }
            guard face.sample.embedding.count == dimension else { continue }
            if let personID = face.sample.personID {
                // Contradictory confirmations in one photo keep only the lowest face ID as a seed.
                guard seedPhotos[personID, default: []].insert(face.sample.photoID).inserted else { continue }
            }
            samples.append(face)
        }

        var groups: [Group] = []
        var groupByPersonID: [String: Int] = [:]
        var groupByFace: [Int] = []
        for face in samples {
            guard !Task.isCancelled else { return [] }
            if let personID = face.sample.personID, let index = groupByPersonID[personID] {
                groups[index].faces.append(face.sample)
                groupByFace.append(index)
            } else {
                if let personID = face.sample.personID {
                    groupByPersonID[personID] = groups.count
                }
                groupByFace.append(groups.count)
                groups.append(Group(personID: face.sample.personID, faces: [face.sample]))
            }
        }

        let count = groups.count
        // One Float per unordered pair, reused from sums to distances. Keep Float arithmetic and
        // accumulation order unchanged: Float16 could change a merge at the 0.60 boundary or a tie.
        var distances = TriangularDistances(count: count)
        for first in samples.indices {
            guard !Task.isCancelled else { return [] }
            for second in (first + 1)..<samples.count {
                if second.isMultiple(of: 256), Task.isCancelled { return [] }
                let left = groupByFace[first]
                let right = groupByFace[second]
                guard left != right else { continue }
                let a = samples[first]
                let b = samples[second]
                let incompatible = a.sample.photoID == b.sample.photoID
                    || (a.sample.personID != nil && b.sample.personID != nil
                        && a.sample.personID != b.sample.personID)
                let distance = incompatible ? Float.infinity : cosineDistance(a.embedding, b.embedding)
                distances[left, right] += distance
            }
        }
        for first in groups.indices {
            guard !Task.isCancelled else { return [] }
            for second in (first + 1)..<count {
                if second.isMultiple(of: 256), Task.isCancelled { return [] }
                // Every cross-group sample pair was counted. The original Float counter stops
                // incrementing at 2^24; preserve that behavior even for extremely large seed groups.
                let pairCount = Float(min(groups[first].faces.count * groups[second].faces.count, 1 << 24))
                distances[first, second] /= pairCount
            }
        }

        // A heap of row minima selects exactly the same global (distance, first, second) minimum
        // as a heap of all pairs. Indexed replacement keeps it bounded to O(n), without stale pairs.
        // O(n² + nd) space, with n(n-1)/2 Floats. Row rescans can take O(n³) time in the worst case;
        // initial cosine distances take O(n²d). No quantization or approximate neighbor search.
        var candidates = PairHeap(capacity: count)
        for first in groups.indices {
            guard !Task.isCancelled else { return [] }
            candidates.setMinimum(minimum(in: first, groups: groups, distances: distances), for: first)
        }

        while let pair = candidates.minimum {
            guard !Task.isCancelled else { return [] }
            let first = pair.first
            let second = pair.second
            let firstSize = Float(groups[first].faces.count)
            let secondSize = Float(groups[second].faces.count)
            groups[first].faces.append(contentsOf: groups[second].faces)
            groups[first].personID = groups[first].personID ?? groups[second].personID
            groups[second].faces.removeAll()
            candidates.setMinimum(nil, for: second)

            for other in groups.indices where other != first && !groups[other].faces.isEmpty {
                if other.isMultiple(of: 256), Task.isCancelled { return [] }
                // Weighted average of the two halves; infinity (a prohibition) survives any average.
                let previous = distances[first, other]
                let updated = (firstSize * previous + secondSize * distances[second, other])
                    / (firstSize + secondSize)
                distances[first, other] = updated
            }
            for row in groups.indices where !groups[row].faces.isEmpty {
                guard !Task.isCancelled else { return [] }
                let previous = candidates.minimum(for: row)
                if row == first || previous?.second == second {
                    // All edges changed, or the best neighbor was removed.
                    candidates.setMinimum(minimum(in: row, groups: groups, distances: distances), for: row)
                } else if row < first {
                    // Only this edge changed. Rescan only if the cached minimum got farther;
                    // an unchanged or smaller minimum cannot lose to any of the unchanged edges.
                    let updated = Pair(first: row, second: first, distance: distances[row, first])
                    if let previous, previous.second == first, updated.distance > previous.distance {
                        candidates.setMinimum(minimum(in: row, groups: groups, distances: distances), for: row)
                    } else if updated.distance <= maxDistance && (previous == nil || updated < previous!) {
                        candidates.setMinimum(updated, for: row)
                    }
                }
            }
        }
        guard !Task.isCancelled else { return [] }

        var suggestions: [FaceSuggestion] = []
        for group in groups {
            guard !Task.isCancelled else { return [] }
            var unconfirmed: [FaceSample] = []
            var moments: Set<MomentKey> = []
            for face in group.faces {
                guard !Task.isCancelled else { return [] }
                guard face.personID == nil else { continue }
                unconfirmed.append(face)
                if let momentID = momentByPhotoID[face.photoID] {
                    moments.insert(.known(momentID))
                } else {
                    moments.insert(.photo(face.photoID))
                }
            }
            guard !unconfirmed.isEmpty else { continue }
            if group.personID == nil {
                let photoCount = Set(unconfirmed.map(\.photoID)).count
                guard photoCount >= minPhotos,
                      moments.count >= 2 || photoCount >= minPhotosInOneMoment else { continue }
            }
            suggestions.append(FaceSuggestion(personID: group.personID, faceIDs: unconfirmed.map(\.id).sorted()))
        }
        suggestions.sort {
            if $0.faceIDs.count != $1.faceIDs.count {
                return $0.faceIDs.count > $1.faceIDs.count
            }
            return $0.faceIDs[0] < $1.faceIDs[0]
        }
        return Task.isCancelled ? [] : suggestions
    }

    private static func minimum(in row: Int, groups: [Group], distances: TriangularDistances) -> Pair? {
        var minimum: Pair?
        for other in (row + 1)..<groups.count {
            if other.isMultiple(of: 256), Task.isCancelled { return nil }
            guard !groups[other].faces.isEmpty else { continue }
            let pair = Pair(first: row, second: other, distance: distances[row, other])
            if pair.distance <= maxDistance && (minimum == nil || pair < minimum!) {
                minimum = pair
            }
        }
        return minimum
    }

    private static func normalize(_ embedding: [Float]) -> [Double]? {
        // Double avoids overflow or underflow when squaring finite Float components.
        var squaredNorm = 0.0
        for (index, value) in embedding.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled { return nil }
            guard value.isFinite else { return nil }
            squaredNorm += Double(value) * Double(value)
        }
        guard squaredNorm > 0 else { return nil }
        let norm = squaredNorm.squareRoot()
        var normalized: [Double] = []
        normalized.reserveCapacity(embedding.count)
        for (index, value) in embedding.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled { return nil }
            normalized.append(Double(value) / norm)
        }
        return normalized
    }

    private static func cosineDistance(_ first: [Double], _ second: [Double]) -> Float {
        Float(max(0, min(2, 1 - vDSP.dot(first, second))))
    }

    private struct NormalizedFace {
        let sample: FaceSample
        let embedding: [Double]
    }

    private struct Group {
        var personID: String?
        var faces: [FaceSample]
    }

    // Keep missing-photo moments distinct from actual moment IDs with the same string.
    private enum MomentKey: Hashable {
        case known(String)
        case photo(String)
    }

    private struct Pair: Comparable {
        let first: Int
        let second: Int
        let distance: Float

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.first != rhs.first { return lhs.first < rhs.first }
            return lhs.second < rhs.second
        }
    }

    private struct TriangularDistances {
        private var values: [Float]
        private let rowOffsets: [Int]

        init(count: Int) {
            rowOffsets = (0..<count).map { $0 * (2 * count - $0 - 1) / 2 }
            values = Array(repeating: 0, count: count * max(0, count - 1) / 2)
        }

        subscript(first: Int, second: Int) -> Float {
            get { values[rowOffsets[min(first, second)] + abs(first - second) - 1] }
            set { values[rowOffsets[min(first, second)] + abs(first - second) - 1] = newValue }
        }
    }

    private struct PairHeap {
        private var pairs: [Pair] = []
        private var positions: [Int]

        init(capacity: Int) {
            positions = Array(repeating: -1, count: capacity)
            pairs.reserveCapacity(capacity)
        }

        var minimum: Pair? { pairs.first }

        func minimum(for row: Int) -> Pair? {
            let index = positions[row]
            return index < 0 ? nil : pairs[index]
        }

        mutating func setMinimum(_ pair: Pair?, for row: Int) {
            let index = positions[row]
            if let pair {
                if index < 0 {
                    positions[row] = pairs.count
                    pairs.append(pair)
                    siftUp(from: pairs.count - 1)
                } else {
                    let previous = pairs[index]
                    pairs[index] = pair
                    if pair < previous {
                        siftUp(from: index)
                    } else {
                        siftDown(from: index)
                    }
                }
            } else if index >= 0 {
                swap(index, pairs.count - 1)
                pairs.removeLast()
                positions[row] = -1
                if index < pairs.count {
                    let updatedIndex = siftUp(from: index)
                    siftDown(from: updatedIndex)
                }
            }
        }

        private mutating func swap(_ first: Int, _ second: Int) {
            pairs.swapAt(first, second)
            positions[pairs[first].first] = first
            positions[pairs[second].first] = second
        }

        @discardableResult
        private mutating func siftUp(from start: Int) -> Int {
            var index = start
            while index > 0 {
                let parent = (index - 1) / 2
                guard pairs[index] < pairs[parent] else { break }
                swap(index, parent)
                index = parent
            }
            return index
        }

        private mutating func siftDown(from start: Int) {
            var index = start
            while index * 2 + 1 < pairs.count {
                var child = index * 2 + 1
                if child + 1 < pairs.count && pairs[child + 1] < pairs[child] {
                    child += 1
                }
                guard pairs[child] < pairs[index] else { break }
                swap(index, child)
                index = child
            }
        }
    }
}
