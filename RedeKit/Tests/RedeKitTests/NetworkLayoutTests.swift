import Foundation
import Testing
import RedeKit

struct NetworkLayoutTests {
    private func moment(_ id: String, _ people: String...) -> LayoutMoment {
        LayoutMoment(id: id, personIDs: Set(people))
    }

    @Test func emptyInput() {
        let layout = NetworkLayout(moments: [])
        #expect(layout.nodes.isEmpty)
        #expect(layout.threads.isEmpty)
        #expect(layout.cords.isEmpty)
        #expect(layout.crossingCount == 0)
    }

    @Test func singleMomentWithoutPeople() {
        let layout = NetworkLayout(moments: [moment("alone")])
        #expect(layout.nodes.count == 1)
        #expect(layout.nodes[0].momentID == "alone")
        #expect(layout.nodes[0].x == 0)
        #expect(layout.nodes[0].y == 0)
        #expect(layout.threads.count == 1)
        #expect(layout.threads[0].id == .root)
        #expect(layout.threads[0].lane == 0)
        #expect(layout.threads[0].isHighlighted)
        #expect(layout.threads[0].points == layout.nodes)
        #expect(layout.cords.isEmpty)
        #expect(layout.crossingCount == 0)
    }

    @Test func inputOrderAndFirstOccurrenceWin() {
        let layout = NetworkLayout(moments: [
            moment("z", "Ana"), moment("a"), moment("z", "Ignored"), moment("m", "Bruno"),
        ])
        #expect(layout.nodes.map(\.momentID) == ["z", "a", "m"])
        #expect(layout.nodes.map(\.y) == [0, 1, 2])
        #expect(layout.threads[0].points.map(\.momentID) == ["z", "a", "m"])
        #expect(!layout.threads.contains { $0.id == .person("Ignored") })
    }

    @Test func routeWaitsInTheLaneOnSkippedRows() {
        let layout = NetworkLayout(moments: [moment("a", "A"), moment("b"), moment("c"), moment("d", "A")])
        let thread = layout.threads.first { $0.id == .person("A") }!
        #expect(thread.route.map(\.y) == [0, 1, 2, 3])
        #expect(thread.route.map(\.momentID) == ["a", "", "", "d"])
        #expect(thread.route[1].x == thread.lane && thread.route[2].x == thread.lane)
        #expect(layout.threads[0].route == layout.threads[0].points)
    }

    @Test func nodesOnTheRootLaneWithOrderedSlots() {
        let moments = [moment("all", "A", "B", "C", "D", "E"), moment("some", "A", "D"), moment("none")]
        let layout = NetworkLayout(moments: moments)
        #expect(layout.threads.first?.id == .root)
        let people = Array(layout.threads.dropFirst())
        #expect(people.map(\.lane) == people.map(\.lane).sorted())
        for (row, moment) in moments.enumerated() {
            let members = layout.threads.filter {
                $0.id == .root || moment.personIDs.contains(personID(of: $0))
            }.sorted { $0.lane < $1.lane }
            #expect(layout.nodes[row].x == 0)
            for (slot, thread) in members.enumerated() {
                let point = thread.points.first { $0.momentID == moment.id }!
                let expected = (Double(slot) - Double(members.count - 1) / 2) * NetworkLayout.slotSpacing
                #expect(abs(point.x - expected) < 1e-9)
                #expect(point.y == Double(row) * NetworkLayout.rowSpacing)
            }
        }
    }

    private func personID(of thread: NetworkLayout.Thread) -> String {
        if case .person(let id) = thread.id { return id }
        return ""
    }

    @Test func peopleSkipAbsentMoments() {
        let layout = NetworkLayout(moments: [moment("a", "Ana"), moment("b"), moment("c", "Ana"), moment("d", "Solo")])
        let ana = layout.threads.first { $0.id == .person("Ana") }!
        #expect(ana.points.map(\.momentID) == ["a", "c"])
        #expect(ana.points.map(\.y) == [0, 2])
        #expect(layout.threads.first { $0.id == .person("Solo") }?.points.count == 1)
        #expect(layout.threads[0].points.count == 4)
    }

    @Test(arguments: [1, 2, 3, 5]) func balancedConsecutiveLanes(personCount: Int) {
        let people = Set((0..<personCount).map { "person-\($0)" })
        let layout = NetworkLayout(moments: [LayoutMoment(id: "all", personIDs: people)])
        let lanes = layout.threads.dropFirst().map(\.lane)
        #expect(Set(lanes).count == personCount)
        #expect(!lanes.contains(0))
        #expect(lanes.allSatisfy { ($0 / NetworkLayout.laneSpacing).rounded() == $0 / NetworkLayout.laneSpacing })
        let negative = lanes.filter { $0 < 0 }
        let positive = lanes.filter { $0 > 0 }
        #expect(abs(negative.count - positive.count) <= 1)
        #expect(negative == (0..<negative.count).map { Double($0 - negative.count) * NetworkLayout.laneSpacing })
        #expect(positive == (0..<positive.count).map { Double($0 + 1) * NetworkLayout.laneSpacing })
    }

    @Test func highlightingUsesFrequencyThenID() {
        let people = Set((0..<9).map { "p\($0)" })
        let frequency = NetworkLayout(moments: [
            LayoutMoment(id: "all", personIDs: people),
            LayoutMoment(id: "repeat", personIDs: people.subtracting(["p0"])),
            // Ignored duplicates must affect neither counts nor highlights.
            LayoutMoment(id: "all", personIDs: ["p0"]),
        ])
        #expect(frequency.threads[0].isHighlighted)
        #expect(frequency.threads.filter(\.isHighlighted).count == 9)
        #expect(frequency.threads.first { $0.id == .person("p0") }?.isHighlighted == false)
        let tied = NetworkLayout(moments: [LayoutMoment(id: "all", personIDs: people)])
        let highlighted = Set(tied.threads.dropFirst().filter(\.isHighlighted).map { personID(of: $0) })
        #expect(highlighted == people.subtracting(["p8"]))
    }

    @Test func sharedHopsFormMaximalCordsInLaneOrder() {
        let layout = NetworkLayout(moments: [moment("z", "Ana", "Bruno"), moment("a", "Ana", "Bruno")])
        #expect(layout.cords.count == 1)
        #expect(layout.cords[0].from == "z")
        #expect(layout.cords[0].to == "a")
        #expect(layout.cords[0].members == layout.threads.sorted { $0.lane < $1.lane }.map(\.id))
        #expect(Set(layout.cords[0].members) == [.root, .person("Ana"), .person("Bruno")])
        #expect(layout.crossingCount == 0)
    }

    @Test func cordsCanSkipRowsAndAreSortedByInputPosition() {
        let layout = NetworkLayout(moments: [
            moment("z", "A", "B", "C"), moment("x", "C"), moment("a", "A", "B", "C"),
        ])
        #expect(layout.cords.map { [$0.from, $0.to] } == [["z", "x"], ["z", "a"], ["x", "a"]])
        #expect(Set(layout.cords[0].members) == [.root, .person("C")])
        #expect(Set(layout.cords[1].members) == [.person("A"), .person("B")])
        #expect(Set(layout.cords[2].members) == [.root, .person("C")])
    }

    @Test func disconnectedInterleavedGroupsHaveNoCrossings() {
        let moments = (0..<12).map { index in
            LayoutMoment(id: String(index), personIDs: index.isMultiple(of: 2) ? ["A", "B"] : ["C", "D"])
        }
        let layout = NetworkLayout(moments: moments)
        #expect(layout.crossingCount == 0)
        #expect(referenceCrossings(points: layout.threads.map(referenceRoute)) == 0)
    }

    @Test func deterministicAcrossSetInsertionOrders() {
        let moments = randomMoments()
        let reordered = moments.map { moment in
            var people = Set<String>()
            for person in moment.personIDs.sorted().reversed() { people.insert(person) }
            return LayoutMoment(id: moment.id, personIDs: people)
        }
        let first = NetworkLayout(moments: moments)
        for _ in 0..<3 {
            let second = NetworkLayout(moments: reordered)
            #expect(first.nodes == second.nodes)
            #expect(first.threads == second.threads)
            #expect(first.cords == second.cords)
            #expect(first.crossingCount == second.crossingCount)
        }
    }

    @Test func randomLayoutNeverWorsensBaselineAndReportsTiming() {
        let moments = randomMoments()
        var counts: [String: Int] = [:]
        for moment in moments {
            for person in moment.personIDs { counts[person, default: 0] += 1 }
        }
        let ranked = counts.keys.sorted {
            if counts[$0] != counts[$1] { return counts[$0, default: 0] > counts[$1, default: 0] }
            return $0 < $1
        }
        var lanes: [String: Double] = [:]
        for (index, person) in ranked.enumerated() {
            lanes[person] = Double(index / 2 + 1) * (index.isMultiple(of: 2) ? 1 : -1)
        }
        let baseline = referenceCrossings(points: referencePoints(moments: moments, lanes: lanes))
        let layout = NetworkLayout(moments: moments)
        let independentCount = referenceCrossings(points: layout.threads.map(referenceRoute))
        #expect(layout.crossingCount == independentCount)
        #expect(layout.crossingCount > 0)
        #expect(layout.crossingCount <= baseline)

        let clock = ContinuousClock()
        var timings: [Duration] = []
        for _ in 0..<7 {
            let start = clock.now
            let measured = NetworkLayout(moments: moments)
            timings.append(start.duration(to: clock.now))
            #expect(measured.nodes == layout.nodes)
        }
        timings.sort()
        print("NetworkLayout init, 500 moments / 40 people, 7 runs: median \(timings[3]), min \(timings[0]), max \(timings[6]); crossings \(layout.crossingCount), baseline \(baseline)")
    }

    private struct Generator {
        var state: UInt64 = 0xAE_2026

        mutating func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 32) % UInt64(limit))
        }
    }

    private func randomMoments() -> [LayoutMoment] {
        var generator = Generator()
        return (0..<500).map { row in
            let count = generator.next(5)
            var people = Set<String>()
            while people.count < count { people.insert(String(format: "p%02d", generator.next(40))) }
            return LayoutMoment(id: "m\(row)", personIDs: people)
        }
    }

    private struct SamplePoint {
        let row: Int
        let x: Double
        var isMoment = true
    }

    /// Independent of `Thread.route`: a lane stop on every skipped row.
    private func referenceRoute(_ thread: NetworkLayout.Thread) -> [SamplePoint] {
        referenceRoute(thread.points.map { SamplePoint(row: Int($0.y), x: $0.x) }, lane: thread.lane)
    }

    private func referenceRoute(_ points: [SamplePoint], lane: Double) -> [SamplePoint] {
        guard let first = points.first else { return [] }
        var route = [first]
        for (from, to) in zip(points, points.dropFirst()) {
            for row in stride(from: from.row + 1, to: to.row, by: 1) {
                route.append(SamplePoint(row: row, x: lane, isMoment: false))
            }
            route.append(to)
        }
        return route
    }

    private func referencePoints(moments: [LayoutMoment], lanes: [String: Double]) -> [[SamplePoint]] {
        let people = lanes.keys.sorted { lanes[$0]! < lanes[$1]! }
        var points = Array(repeating: [SamplePoint](), count: people.count + 1)
        let allLanes = [0.0] + people.map { lanes[$0]! }
        for (row, moment) in moments.enumerated() {
            let members = ([0] + people.indices.filter { moment.personIDs.contains(people[$0]) }.map { $0 + 1 })
                .sorted { allLanes[$0] < allLanes[$1] }
            for (slot, member) in members.enumerated() {
                points[member].append(SamplePoint(
                    row: row, x: (Double(slot) - Double(members.count - 1) / 2) * NetworkLayout.slotSpacing
                ))
            }
        }
        return points.indices.map { referenceRoute(points[$0], lane: allLanes[$0]) }
    }

    // Independent quadratic oracle, deliberately without the production overlap sweep.
    private func referenceCrossings(points: [[SamplePoint]]) -> Int {
        let hops = points.flatMap { Array(zip($0, $0.dropFirst())) }
        var count = 0
        for firstIndex in hops.indices {
            let first = hops[firstIndex]
            for second in hops.dropFirst(firstIndex + 1) {
                let top = max(first.0.row, second.0.row)
                let bottom = min(first.1.row, second.1.row)
                guard top < bottom else { continue }
                // Same moments at both ends = one cord. Lane stops never form a cord.
                let isCord = first.0.row == second.0.row && first.1.row == second.1.row
                    && [first.0, first.1, second.0, second.1].allSatisfy(\.isMoment)
                guard !isCord else { continue }
                func interpolated(_ hop: (SamplePoint, SamplePoint), at row: Int) -> Double {
                    if row == hop.0.row { return hop.0.x }
                    if row == hop.1.row { return hop.1.x }
                    return (Double(hop.1.row - row) * hop.0.x + Double(row - hop.0.row) * hop.1.x)
                        / Double(hop.1.row - hop.0.row)
                }
                let above = interpolated(first, at: top) - interpolated(second, at: top)
                let below = interpolated(first, at: bottom) - interpolated(second, at: bottom)
                if above * below < 0 { count += 1 }
            }
        }
        return count
    }
}
