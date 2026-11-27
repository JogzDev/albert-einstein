import Accelerate
import Darwin
import Foundation
import Testing
@testable import RedeKit

struct FaceClusteringTests {
    private func face(
        _ id: String, _ embedding: [Float] = [1, 0], photoID: String? = nil, personID: String? = nil
    ) -> FaceSample {
        FaceSample(id: id, photoID: photoID ?? id, embedding: embedding, personID: personID)
    }

    @Test func twoPeopleAcrossTwoMoments() {
        let faces = [face("b", [0, 2]), face("d", [0, 8]), face("c", [4, 0]), face("a")]
        let suggestions = FaceClustering.suggestions(
            for: faces, momentByPhotoID: ["a": "first", "b": "first", "c": "second", "d": "second"], minPhotos: 1
        )
        #expect(suggestions.map(\.personID) == [nil, nil])
        #expect(suggestions.map(\.faceIDs) == [["a", "c"], ["b", "d"]])
    }

    @Test func newPersonInOneMomentIsNotSuggested() {
        let suggestions = FaceClustering.suggestions(
            for: [face("a"), face("b")], momentByPhotoID: ["a": "same", "b": "same"], minPhotos: 1
        )
        #expect(suggestions.isEmpty)
    }

    @Test func identicalFacesInSamePhotoNeverMerge() {
        #expect(FaceClustering.suggestions(
            for: [face("a", photoID: "shared"), face("b", photoID: "shared")],
            momentByPhotoID: [:], minPhotos: 1
        ).isEmpty)
        let suggestions = FaceClustering.suggestions(
            for: [face("a", photoID: "shared"), face("b", photoID: "shared"), face("c"), face("d")],
            momentByPhotoID: [:], minPhotos: 1
        )
        #expect(suggestions.map(\.faceIDs) == [["a", "c", "d"]])
    }

    @Test func seedSuggestsUnconfirmedFaceWithinOneMoment() {
        let suggestions = FaceClustering.suggestions(
            for: [face("a", [10, 0], personID: "ana"), face("b", [3, 1])],
            momentByPhotoID: ["a": "same", "b": "same"], minPhotos: 1
        )
        #expect(suggestions.count == 1)
        #expect(suggestions.first?.personID == "ana")
        #expect(suggestions.first?.faceIDs == ["b"])
    }

    @Test func differentSeedsNeverMergeEvenThroughUnconfirmedFaces() {
        let suggestions = FaceClustering.suggestions(
            for: [face("a", personID: "ana"), face("b", personID: "bia"), face("c"), face("d")],
            momentByPhotoID: [:], minPhotos: 1
        )
        #expect(suggestions.count == 1)
        #expect(suggestions.first?.personID == "ana")
        #expect(suggestions.first?.faceIDs == ["c", "d"])
    }

    @Test func linkageBreaksLongSimilarityChains() {
        // a-b = 0.2, b-c = 0.4, a-c = 1. The closest pair merges first; c averages 0.7 from it and stays out.
        let suggestions = FaceClustering.suggestions(
            for: [face("a"), face("b", [4, 3]), face("c", [0, 1])], momentByPhotoID: [:], minPhotos: 1
        )
        #expect(suggestions.map(\.faceIDs) == [["a", "b"]])
    }

    @Test func closestPairMergesBeforeLexicographicallyEarlierPair() {
        // a-b = 0.4, b-c = 0.2, a-c = 1.
        let suggestions = FaceClustering.suggestions(
            for: [face("a"), face("b", [3, 4]), face("c", [0, 1])], momentByPhotoID: [:], minPhotos: 1
        )
        #expect(suggestions.map(\.faceIDs) == [["b", "c"]])
    }

    @Test func zeroNonfiniteAndWrongDimensionEmbeddingsAreIgnored() {
        let suggestions = FaceClustering.suggestions(
            for: [
                face("a"), face("b"), face("zero", [0, 0]), face("empty", []),
                face("nan", [.nan, 0]), face("infinite", [.infinity, 0]),
                face("wrong", [1, 0, 0]),
            ], momentByPhotoID: [:], minPhotos: 1
        )
        #expect(suggestions.map(\.faceIDs) == [["a", "b"]])
    }

    @Test func emptyInput() {
        #expect(FaceClustering.suggestions(for: [], momentByPhotoID: [:], minPhotos: 1).isEmpty)
    }

    @Test func distanceThresholdBoundary() {
        // A unit vector at a given cosine distance from [1, 0].
        func at(_ distance: Float) -> [Float] {
            let cosine = 1 - distance
            return [cosine, (1 - cosine * cosine).squareRoot()]
        }
        #expect(FaceClustering.suggestions(
            for: [face("a"), face("b", at(FaceClustering.maxDistance - 0.001))], momentByPhotoID: [:], minPhotos: 1
        ).first?.faceIDs == ["a", "b"])
        #expect(FaceClustering.suggestions(
            for: [face("a"), face("b", at(FaceClustering.maxDistance + 0.001))], momentByPhotoID: [:], minPhotos: 1
        ).isEmpty)
    }

    @Test func allConfirmedFacesActAsOneSeedWithAverageLinkage() {
        // c is 0 from a and 1 from b: the average 0.5 is within reach, though the pair c-b alone is not.
        let suggestion = FaceClustering.suggestions(
            for: [face("a", personID: "ana"), face("b", [0, 1], personID: "ana"), face("c")],
            momentByPhotoID: [:], minPhotos: 1
        ).first
        #expect(suggestion?.personID == "ana")
        #expect(suggestion?.faceIDs == ["c"])
        // d is 1 from a and 2 from b: too far on average.
        #expect(FaceClustering.suggestions(
            for: [face("a", personID: "ana"), face("b", [0, 1], personID: "ana"), face("d", [0, -1])],
            momentByPhotoID: [:], minPhotos: 1
        ).isEmpty)
    }

    @Test func onePersonSeenFromManyAnglesStaysOneGroup() {
        // The owner's own faces vary the most. 0°-40° and 40°-80° are close, 0°-80° is 0.83 apart:
        // complete linkage split them in two groups, the average (0.53) keeps them together.
        func angle(_ degrees: Float) -> [Float] {
            [cos(degrees * .pi / 180), sin(degrees * .pi / 180)]
        }
        let suggestions = FaceClustering.suggestions(
            for: [face("a", angle(0)), face("b", angle(40)), face("c", angle(80))], momentByPhotoID: [:], minPhotos: 1
        )
        #expect(suggestions.map(\.faceIDs) == [["a", "b", "c"]])
    }

    @Test func confirmedFaceAlsoBlocksItsOwnPhoto() {
        #expect(FaceClustering.suggestions(
            for: [face("seed", photoID: "shared", personID: "ana"), face("new", photoID: "shared")],
            momentByPhotoID: [:], minPhotos: 1
        ).isEmpty)
    }

    @Test func conflictingConfirmationsInOnePhotoKeepLowestID() {
        let faces = [
            face("b", [0, 1], photoID: "shared", personID: "ana"),
            face("a", photoID: "shared", personID: "ana"), face("new"),
        ]
        let suggestions = FaceClustering.suggestions(for: faces, momentByPhotoID: [:], minPhotos: 1)
        #expect(suggestions.first?.personID == "ana")
        #expect(suggestions.first?.faceIDs == ["new"])
        #expect(FaceClustering.suggestions(for: faces.reversed(), momentByPhotoID: [:], minPhotos: 1) == suggestions)
    }

    @Test func missingPhotosHaveDistinctMomentsWithoutStringCollisions() {
        #expect(FaceClustering.suggestions(
            for: [face("a"), face("b")], momentByPhotoID: ["a": "b"], minPhotos: 1
        ).first?.faceIDs == ["a", "b"])
    }

    @Test func resultsAreSortedAndIndependentOfInputOrder() {
        let faces = [face("z"), face("y"), face("x"), face("a", [0, 1]), face("b", [0, 1])]
        let expected = FaceClustering.suggestions(for: faces, momentByPhotoID: [:], minPhotos: 1)
        #expect(expected.map(\.faceIDs) == [["x", "y", "z"], ["a", "b"]])
        #expect(FaceClustering.suggestions(for: faces.reversed(), momentByPhotoID: [:], minPhotos: 1) == expected)
        let tied = [face("a"), face("b", [3, 4]), face("c", [-7, 24])]
        #expect(FaceClustering.suggestions(for: tied, momentByPhotoID: [:], minPhotos: 1)
            == FaceClustering.suggestions(for: tied.reversed(), momentByPhotoID: [:], minPhotos: 1))
    }

    @Test func extremeFiniteNormsAreNormalized() {
        #expect(FaceClustering.suggestions(
            for: [face("a", [.greatestFiniteMagnitude, 0]), face("b", [.leastNonzeroMagnitude, 0])],
            momentByPhotoID: [:], minPhotos: 1
        ).first?.faceIDs == ["a", "b"])
    }

    @Test func dimensionTieIsDeterministic() {
        let faces = [face("a", [1, 0]), face("b", [2, 0]), face("c", [1, 0, 0]), face("d", [2, 0, 0])]
        #expect(FaceClustering.suggestions(for: faces, momentByPhotoID: [:], minPhotos: 1).first?.faceIDs == ["a", "b"])
    }

    @Test func newPersonNeedsFivePhotos() {
        let moments = ["p1": "m1", "p2": "m1", "p3": "m2", "p4": "m2", "p5": "m2"]
        func faces(_ count: Int) -> [FaceSample] {
            (1...count).map { FaceSample(id: "f\($0)", photoID: "p\($0)", embedding: [1, 0]) }
        }
        #expect(FaceClustering.suggestions(for: faces(4), momentByPhotoID: moments).isEmpty)
        #expect(FaceClustering.suggestions(for: faces(5), momentByPhotoID: moments).map(\.faceIDs)
            == [["f1", "f2", "f3", "f4", "f5"]])
    }

    @Test func fivePhotosInOneMomentAreStillNotSuggested() {
        let faces = (1...5).map { FaceSample(id: "f\($0)", photoID: "p\($0)", embedding: [1, 0]) }
        let moments = Dictionary(uniqueKeysWithValues: faces.map { ($0.photoID, "party") })
        #expect(FaceClustering.suggestions(for: faces, momentByPhotoID: moments).isEmpty)
    }

    @Test(arguments: [7, 8])
    func singleMomentNeedsEightDistinctPhotos(count: Int) {
        let faces = (1...count).map { FaceSample(id: "f\($0)", photoID: "p\($0)", embedding: [1, 0]) }
        let moments = Dictionary(uniqueKeysWithValues: faces.map { ($0.photoID, "party") })
        let suggestions = FaceClustering.suggestions(for: faces, momentByPhotoID: moments)
        #expect(suggestions.count == (count == 8 ? 1 : 0))
        if count == 8 { #expect(suggestions.first?.faceIDs.count == 8) }
    }

    @Test func eightFacesInFourPhotosDoNotSuggestANewPerson() {
        let faces = (0..<8).map {
            FaceSample(id: "f\($0)", photoID: "p\($0 / 2)", embedding: [1, 0])
        }
        let moments = Dictionary(faces.map { ($0.photoID, "party") }, uniquingKeysWith: { first, _ in first })
        #expect(FaceClustering.suggestions(for: faces, momentByPhotoID: moments).isEmpty)
    }

    @Test func lookalikeOfNamedPersonIgnoresTheMinimum() {
        let faces = [
            FaceSample(id: "a", photoID: "p1", embedding: [1, 0], personID: "ana"),
            FaceSample(id: "b", photoID: "p2", embedding: [1, 0]),
        ]
        let suggestions = FaceClustering.suggestions(for: faces, momentByPhotoID: ["p1": "m", "p2": "m"])
        #expect(suggestions.map(\.personID) == ["ana"])
        #expect(suggestions.map(\.faceIDs) == [["b"]])
    }

    @Test(arguments: 0..<6, 0..<20)
    func matchesOriginalForSeededRandomInputs(shape: Int, seed: Int) {
        var random = SeededRandom(state: UInt64(seed))
        let dimension = 12
        let count = 30 + Int(random.next() % 71)
        var faces: [FaceSample] = []
        var moments: [String: String] = [:]
        for index in 0..<count {
            let person = index % 6
            var embedding = (0..<dimension).map { _ in random.component() }
            if shape != 1 { // Separated identities; shape 1 is unstructured noise.
                embedding = embedding.map { $0 * 0.12 }
                embedding[person] += 1
            }
            if shape == 4 { // Ties, chains and distances immediately around the threshold.
                let distances: [Float] = [0, 0.2, 0.4, Float(0.60).nextDown, 0.60, Float(0.60).nextUp, 1, 2]
                let cosine = 1 - distances[Int(random.next() % UInt64(distances.count))]
                embedding = [cosine, max(0, 1 - cosine * cosine).squareRoot()]
            }
            if shape == 5 { // Mixed dimensions, invalid vectors and extreme finite norms.
                switch index % 9 {
                case 0: embedding = []
                case 1: embedding = [.nan, 0]
                case 2: embedding = [.infinity, 0]
                case 3: embedding = [0, 0]
                case 4: embedding = [.greatestFiniteMagnitude, 0]
                case 5: embedding = [.leastNonzeroMagnitude, 0]
                case 6: embedding = [1, 0, 0]
                default: embedding = [random.component(), random.component()]
                }
            }
            // Shared photos also exercise incompatible pairs and contradictory confirmations.
            let photoID = "photo-\(index / 2)"
            let personID = (shape == 2 || shape == 5) && index % 4 < 2 ? "person-\(person % 3)" : nil
            faces.append(face("face-\(index)", embedding, photoID: photoID, personID: personID))
            if shape == 3 {
                moments[photoID] = "only-moment"
            } else if index % 5 != 0 {
                // Some moments deliberately have the same string as a missing photo ID.
                moments[photoID] = "photo-\(index % 7)"
            }
        }
        // Fisher-Yates with our fixed PRNG, independent of Swift's randomized hashing.
        for index in stride(from: faces.count - 1, through: 1, by: -1) {
            faces.swapAt(index, Int(random.next() % UInt64(index + 1)))
        }
        let expected = ReferenceFaceClustering.suggestions(for: faces, momentByPhotoID: moments)
        #expect(FaceClustering.suggestions(for: faces, momentByPhotoID: moments, minPhotos: 1) == expected)
        #expect(FaceClustering.suggestions(for: faces.reversed(), momentByPhotoID: moments, minPhotos: 1) == expected)
        if shape == 3 {
            let byID = Dictionary(uniqueKeysWithValues: faces.map { ($0.id, $0) })
            for suggestion in expected {
                #expect(Set(suggestion.faceIDs.compactMap { byID[$0]?.photoID }).count >= 8)
            }
        }
    }

    @Test func alreadyCancelledTaskReturnsNoSuggestions() async {
        let faces = [face("a"), face("b")]
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return FaceClustering.suggestions(for: faces, momentByPhotoID: [:], minPhotos: 1)
        }
        #expect(await task.value.isEmpty)
    }

    @Test func cancellationDuringLargeClusteringReturnsPromptly() async throws {
        var embedding = Array(repeating: Float.zero, count: 512)
        embedding[0] = 1
        let faces = (0..<6_000).map { face("face-\($0)", embedding) }
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let task = Task.detached {
            continuation.yield(())
            continuation.finish()
            return FaceClustering.suggestions(for: faces, momentByPhotoID: [:], minPhotos: 1)
        }
        defer { task.cancel() }
        for await _ in started { break }
        // Allow the synchronous work to start, then cancel from a different executor.
        try await Task.sleep(for: .milliseconds(50))
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        #expect(await task.value.isEmpty)
        #expect(start.duration(to: clock.now) < .seconds(2))
    }

    private struct SeededRandom {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var value = state
            value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
            value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
            return value ^ (value >> 31)
        }

        mutating func component() -> Float {
            Float(next() >> 40) / Float(1 << 24) * 2 - 1
        }
    }

    // REDEKIT_BENCHMARK=1 swift test -c release --filter thousandFacesWith512Dimensions
    // For isolated peak RSS, select one COUNT (1000/3000/6000), GROUPS (1/2/10/100) and
    // IMPLEMENTATION (reference/current) via REDEKIT_BENCHMARK_<suffix> environment variables.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["REDEKIT_BENCHMARK"] == "1"))
    func thousandFacesWith512Dimensions() {
        let environment = ProcessInfo.processInfo.environment
        let counts = environment["REDEKIT_BENCHMARK_COUNT"].flatMap(Int.init).map { [$0] }
            ?? [1_000, 3_000, 6_000]
        let groupCounts = environment["REDEKIT_BENCHMARK_GROUPS"].flatMap(Int.init).map { [$0] }
            ?? [1, 2, 10, 100]
        let useReference = environment["REDEKIT_BENCHMARK_IMPLEMENTATION"] == "reference"
        for count in counts {
            for groupCount in groupCounts {
                // Run each case in a separate process to measure its own peak RSS. The defaults also
                // support a single invocation for timing/validation (RSS then includes earlier cases).
                let faces = (0..<count).map { index in
                    var embedding = Array(repeating: Float.zero, count: 512)
                    embedding[index % groupCount] = 10
                    embedding[(groupCount + index / groupCount) % 512] += 1
                    return face(String(format: "%04d", index), embedding)
                }
                let clock = ContinuousClock()
                let start = clock.now
                let suggestions = useReference
                    ? ReferenceFaceClustering.suggestions(for: faces, momentByPhotoID: [:])
                    : FaceClustering.suggestions(for: faces, momentByPhotoID: [:], minPhotos: 1)
                let elapsed = start.duration(to: clock.now)
                var usage = rusage()
                let status = getrusage(RUSAGE_SELF, &usage)
                #expect(status == 0)
                let implementation = useReference ? "reference" : "current"
                #if DEBUG
                let configuration = "debug"
                #else
                let configuration = "release"
                #endif
                print("FaceClustering benchmark: \(implementation), \(configuration), \(count) × 512, "
                    + "\(groupCount) groups, \(elapsed), peak RSS \(usage.ru_maxrss) bytes")
                #expect(suggestions.count == groupCount)
                #expect(suggestions.flatMap(\.faceIDs).count == count)
                if count == 1_000 { #expect(elapsed < .seconds(2)) }
            }
        }
    }
}

// Frozen B2 baseline: the complete production implementation before the memory/cancellation changes.
// Keep its arithmetic and merge order independent of the optimized implementation.
// Eligibility below follows the RN07 single-moment exception approved on 17/11.
private enum ReferenceFaceClustering {
    /// Average-linkage cosine distance threshold (AdaFace IR-18). Calibrated on the 124 faces of ≥3% of the photo
    /// among 1500 real photos (2026-11-12): complete linkage at 0.55 split the owner into ~10 groups; average linkage
    /// at 0.60 kept 40 of their faces in one clean group; 0.65 merged two different people.
    /// ponytail: recheck with FaceBench now that small faces (down to `FaceAnalyzer.minSide`) come in too.
    public static let maxDistance: Float = 0.60

    public static func suggestions(
        for faces: [FaceSample], momentByPhotoID: [String: String]
    ) -> [FaceSuggestion] {
        let validFaces = faces.sorted { $0.id < $1.id }
            .compactMap { face -> NormalizedFace? in
                guard let embedding = normalize(face.embedding) else { return nil }
                return NormalizedFace(sample: face, embedding: embedding)
            }
        let dimensionCounts = Dictionary(grouping: validFaces) { $0.sample.embedding.count }
            .mapValues(\.count)
        // Count eligible, finite, nonzero embeddings. Ties favor the smaller dimension.
        guard let dimension = dimensionCounts.keys.sorted().max(by: {
            dimensionCounts[$0]! < dimensionCounts[$1]!
        }) else { return [] }
        var seedPhotos: [String: Set<String>] = [:]
        let samples = validFaces.filter { face in
            guard face.sample.embedding.count == dimension else { return false }
            guard let personID = face.sample.personID else { return true }
            // Contradictory confirmations in one photo keep only the lowest face ID as a seed.
            return seedPhotos[personID, default: []].insert(face.sample.photoID).inserted
        }

        var groups: [Group] = []
        var groupByPersonID: [String: Int] = [:]
        var groupByFace: [Int] = []
        for face in samples {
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
        var sums = Array(repeating: Float.zero, count: count * count)
        var pairCounts = Array(repeating: Float.zero, count: count * count)
        for first in samples.indices {
            for second in (first + 1)..<samples.count {
                let left = groupByFace[first]
                let right = groupByFace[second]
                guard left != right else { continue }
                let a = samples[first]
                let b = samples[second]
                let incompatible = a.sample.photoID == b.sample.photoID
                    || (a.sample.personID != nil && b.sample.personID != nil
                        && a.sample.personID != b.sample.personID)
                let distance = incompatible ? Float.infinity : cosineDistance(a.embedding, b.embedding)
                for index in [left * count + right, right * count + left] {
                    sums[index] += distance
                    pairCounts[index] += 1
                }
            }
        }
        // Average linkage: one person's faces vary a lot (light, angle, age), so no single pair may veto a merge.
        var distances = zip(sums, pairCounts).map { $1 == 0 ? Float.infinity : $0 / $1 }

        // ponytail: O(n²(d + log n)) time, O(n² + nd) space for n faces of dimension d.
        // Replace the dense matrix/lazy heap when larger imports exceed the memory or latency budget.
        var pairs: [Pair] = []
        for first in groups.indices {
            for second in (first + 1)..<count {
                let distance = distances[first * count + second]
                if distance <= maxDistance {
                    pairs.append(Pair(first: first, second: second, distance: distance))
                }
            }
        }
        var candidates = PairHeap(pairs)
        var activeCount = count

        while activeCount > 1, let pair = candidates.removeMinimum() {
            let first = pair.first
            let second = pair.second
            guard !groups[first].faces.isEmpty, !groups[second].faces.isEmpty,
                  pair.distance == distances[first * count + second] else { continue }

            let firstSize = Float(groups[first].faces.count)
            let secondSize = Float(groups[second].faces.count)
            groups[first].faces.append(contentsOf: groups[second].faces)
            groups[first].personID = groups[first].personID ?? groups[second].personID
            groups[second].faces.removeAll()
            activeCount -= 1

            for other in groups.indices where other != first && !groups[other].faces.isEmpty {
                // Weighted average of the two halves; infinity (a prohibition) survives any average.
                let previous = distances[first * count + other]
                let updated = (firstSize * previous + secondSize * distances[second * count + other])
                    / (firstSize + secondSize)
                distances[first * count + other] = updated
                distances[other * count + first] = updated
                if updated != previous && updated <= maxDistance {
                    candidates.insert(Pair(
                        first: min(first, other), second: max(first, other), distance: updated
                    ))
                }
            }
        }

        return groups.compactMap { group -> FaceSuggestion? in
            let unconfirmed = group.faces.filter { $0.personID == nil }
            guard !unconfirmed.isEmpty else { return nil }
            if group.personID == nil {
                let moments = Set(unconfirmed.map { face -> MomentKey in
                    if let momentID = momentByPhotoID[face.photoID] {
                        return .known(momentID)
                    }
                    return .photo(face.photoID)
                })
                guard moments.count >= 2 || Set(unconfirmed.map(\.photoID)).count >= 8 else { return nil }
            }
            return FaceSuggestion(personID: group.personID, faceIDs: unconfirmed.map(\.id).sorted())
        }.sorted {
            if $0.faceIDs.count != $1.faceIDs.count {
                return $0.faceIDs.count > $1.faceIDs.count
            }
            return $0.faceIDs[0] < $1.faceIDs[0]
        }
    }

    private static func normalize(_ embedding: [Float]) -> [Double]? {
        // Double avoids overflow or underflow when squaring finite Float components.
        var squaredNorm = 0.0
        for value in embedding {
            guard value.isFinite else { return nil }
            squaredNorm += Double(value) * Double(value)
        }
        guard squaredNorm > 0 else { return nil }
        let norm = squaredNorm.squareRoot()
        return embedding.map { Double($0) / norm }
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

    private struct PairHeap {
        private var pairs: [Pair]

        init(_ pairs: [Pair]) {
            self.pairs = pairs
            for index in stride(from: pairs.count / 2 - 1, through: 0, by: -1) {
                siftDown(from: index)
            }
        }

        mutating func insert(_ pair: Pair) {
            pairs.append(pair)
            var index = pairs.count - 1
            while index > 0 {
                let parent = (index - 1) / 2
                guard pairs[index] < pairs[parent] else { break }
                pairs.swapAt(index, parent)
                index = parent
            }
        }

        mutating func removeMinimum() -> Pair? {
            guard let minimum = pairs.first else { return nil }
            let last = pairs.removeLast()
            guard !pairs.isEmpty else { return minimum }
            pairs[0] = last
            siftDown(from: 0)
            return minimum
        }

        private mutating func siftDown(from start: Int) {
            var index = start
            while index * 2 + 1 < pairs.count {
                var child = index * 2 + 1
                if child + 1 < pairs.count && pairs[child + 1] < pairs[child] {
                    child += 1
                }
                guard pairs[child] < pairs[index] else { break }
                pairs.swapAt(index, child)
                index = child
            }
        }
    }
}
