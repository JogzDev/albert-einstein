import Foundation
import Testing
@testable import RedeKit

struct RootLayoutTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private func photo(_ id: String, _ people: Set<String>, offset: Double = 0) -> RootPhoto {
        RootPhoto(id: id, date: date.addingTimeInterval(offset), personIDs: people)
    }
    private func layout(_ photos: [RootPhoto], planted: [String] = ["eu", "pai", "vo", "mae"]) -> RootLayout {
        RootLayout(moments: [RootMoment(id: "churrasco", date: date, photos: photos)], plantedIDs: planted, ownerID: "eu")
    }
    @Test func barbecueRequiresSamePhoto() {
        let result = layout([photo("a", ["vo"]), photo("b", ["pai"]),
                             photo("c", ["vo", "pai"]), photo("d", ["pai", "eu"])])
        #expect(result.nodes.count == 4)
        #expect(result.nodes.first { $0.personIDs == ["vo", "pai"] }?.photoIDs == ["c"])
        #expect(!result.nodes.contains { $0.personIDs == ["vo", "pai", "eu"] })
        let eu = result.roots.first { $0.id == "eu" }!
        #expect(eu.lane == 0)
        #expect(eu.nodeIDs.count == 1)
        #expect(eu.route.compactMap(\.nodeID) == eu.nodeIDs)
    }
    @Test func groupIsOneNodeAndExactSetsPartitionPhotos() {
        let result = layout([photo("a", ["eu", "pai", "mae"]), photo("b", ["mae", "pai", "eu"]),
                             photo("c", ["pai", "mae"]), photo("empty", []), photo("unknown", ["x"])])
        #expect(result.nodes.count == 2)
        #expect(result.nodes.first { $0.personIDs.count == 3 }?.photoIDs == ["a", "b"])
        #expect(result.nodes.flatMap(\.photoIDs).sorted() == ["a", "b", "c"])
        #expect(result.nodes.allSatisfy { $0.dayCount == 1 })
        #expect(result.roots.first { $0.id == "pai" }?.dayCount == 1)
    }
    @Test func plantingKeepsEarlierLanes() {
        let moments = [RootMoment(id: "m", date: date, photos: [photo("a", ["eu", "pai", "vo", "mae"])])]
        let before = RootLayout(moments: moments, plantedIDs: ["eu", "pai", "mae"], ownerID: "eu")
        let after = RootLayout(moments: moments, plantedIDs: ["eu", "pai", "mae", "vo"], ownerID: "eu")
        for root in before.roots { #expect(after.lanes[root.id] == root.lane) }
        #expect(after.roots.first { $0.id == "eu" }?.lane == 0)
    }
    @Test func datesAndDaysAndTrunk() {
        let moments = [RootMoment(id: "old", date: date, photos: [photo("a", ["pai"])]),
                       RootMoment(id: "new", date: date.addingTimeInterval(86400), photos: [photo("b", ["pai"], offset: 86400)]),
                       RootMoment(id: "undated", date: nil, photos: [RootPhoto(id: "c", date: nil, personIDs: ["pai"])])]
        let result = RootLayout(moments: moments, plantedIDs: ["pai"], ownerID: nil)
        #expect(result.bands.map(\.id) == ["new", "old", "undated"])
        #expect(result.roots[0].dayCount == 2)
        #expect(result.roots[0].route.first?.x == 0)
        #expect(result.roots[0].route.first?.y == 0)
        #expect(zip(result.roots[0].route, result.roots[0].route.dropFirst()).allSatisfy { $0.y <= $1.y })
    }
    @Test func scaleTwelveRootsThreeHundredMoments() {
        let people = (0..<12).map { "p\($0)" }
        let moments = (0..<300).map { index in
            RootMoment(id: "m\(index)", date: date.addingTimeInterval(Double(index) * 86400), photos: [
                photo("a\(index)", Set(people.filter { (Int($0.dropFirst())! + index) % 3 == 0 }), offset: Double(index) * 86400),
                photo("b\(index)", [people[index % 12]], offset: Double(index) * 86400)
            ])
        }
        let start = ContinuousClock.now
        let result = RootLayout(moments: moments, plantedIDs: people, ownerID: people[0])
        let elapsed = start.duration(to: .now)
        print("ROOT_LAYOUT 12 x 300: \(elapsed)")
        #expect(result.bands.count == 300)
        #expect(result.roots.count == 12)
        #expect(elapsed < .seconds(2))
        #expect(result == RootLayout(moments: moments.reversed(), plantedIDs: people, ownerID: people[0]))
    }
}

extension RootLayoutTests {
    @Test func burstDoesNotIncreaseWeightAndUnplantedPersonDoesNotCreateGroup() {
        let photos = (0..<100).map { photo("burst\($0)", ["pai", "vo", "unplanted"], offset: Double($0)) }
            + [photo("tomorrow", ["pai", "vo"], offset: 86400)]
        let result = layout(photos)
        #expect(result.nodes.count == 1)
        #expect(result.nodes[0].personIDs == ["pai", "vo"])
        #expect(result.nodes[0].dayCount == 2)
        #expect(result.roots.first { $0.id == "pai" }?.dayCount == 2)
        #expect(result.roots.first { $0.id == "eu" }?.nodeIDs.isEmpty == true)
        #expect(result.nodes[0].photoIDs.count == 101)
    }
    @Test func cachedLanesSurviveImportAndEachNodeHasItsOwnRouteStop() {
        let moments = [RootMoment(id: "m", date: date, photos: [photo("a", ["pai", "vo"]), photo("b", ["pai", "eu"])])]
        let result = RootLayout(moments: moments, plantedIDs: ["eu", "pai", "vo"], ownerID: "eu",
                                previousLanes: ["pai": -3, "vo": 2])
        #expect(result.lanes == ["eu": 0, "pai": -3, "vo": 2])
        let pai = result.roots.first { $0.id == "pai" }!
        let visits = pai.route.enumerated().filter { $0.element.nodeID != nil }
        #expect(visits.count == 2)
        let between = pai.route[(visits[0].offset + 1)..<visits[1].offset]
        #expect(between.contains { $0.x == pai.lane && $0.nodeID == nil })
        for root in result.roots {
            #expect(Set(root.route.compactMap(\.nodeID)) == Set(result.nodes.filter { $0.personIDs.contains(root.id) }.map(\.id)))
        }
    }
    @Test func emptyTreeKeepsOwnerAtTrunkWithoutInventingNodes() {
        let result = RootLayout(moments: [], plantedIDs: [], ownerID: "eu")
        #expect(result.nodes.isEmpty && result.bands.isEmpty)
        #expect(result.roots.count == 1)
        #expect(result.roots[0].id == "eu" && result.roots[0].lane == 0 && result.roots[0].dayCount == 0)
    }

    @Test(arguments: [[String](), ["pai"]])
    func existingOwnerIsPlantedWithoutStoredPlanting(_ planted: [String]) {
        let moments = [
            RootMoment(id: "together", date: date, photos: [photo("a", ["eu", "pai"])]),
            RootMoment(id: "absent", date: date.addingTimeInterval(-86400),
                       photos: [photo("b", ["pai"], offset: -86400)])
        ]
        let result = RootLayout(moments: moments, plantedIDs: planted, ownerID: "eu")
        let explicitlyPlanted = RootLayout(moments: moments, plantedIDs: ["eu"] + planted, ownerID: "eu")
        #expect(result == explicitlyPlanted)
        #expect(result.lanes["eu"] == 0)
        let ownerNodes = result.nodes.filter { $0.personIDs.contains("eu") }
        #expect(ownerNodes.flatMap(\.photoIDs) == ["a"])
        #expect(result.roots.first { $0.id == "eu" }?.route.compactMap(\.nodeID) == ownerNodes.map(\.id))
    }
}
