import Testing
@testable import RedeKit

struct AlbumGraphTests {
    @Test func countsDistinctSharedPhotosAndKeepsSoloPhotos() {
        let graph = AlbumGraph(photos: [
            .init(id: "1", personIDs: ["ana", "bia", "jp"]),
            .init(id: "1", personIDs: ["ana", "bia"]),
            .init(id: "2", personIDs: ["ana", "bia"]),
            .init(id: "3", personIDs: ["bia"]),
            .init(id: "4", personIDs: ["jp", "caio"])
        ], ownerIDs: ["jp"])

        #expect(graph.nodeIDs == ["ana", "bia", "caio"])
        #expect(graph.connections == [.init("ana", "bia"): 2])
        #expect(graph.photoIDsByPerson["bia"] == ["1", "2", "3"])
        #expect(graph.photoIDsByPerson["jp"] == ["1", "4"])
        #expect(graph.photoIDsByPerson["caio"] == ["4"])
    }

    @Test func focusKeepsOnlyPhotosWithEverySelectedPerson() {
        let graph = AlbumGraph(photos: [
            .init(id: "1", personIDs: ["ana", "bia", "jp"]),
            .init(id: "2", personIDs: ["ana", "bia"]),
            .init(id: "3", personIDs: ["bia"]),
            .init(id: "4", personIDs: [])
        ], ownerIDs: ["jp"])

        #expect(graph.photoIDs(containingAll: []) == nil)
        #expect(graph.photoIDs(containingAll: ["bia"]) == ["1", "2", "3"])
        #expect(graph.photoIDs(containingAll: ["ana", "bia"]) == ["1", "2"])
        #expect(graph.photoIDs(containingAll: ["jp", "bia"]) == ["1"])
        #expect(graph.photoIDs(containingAll: ["ana", "caio"]) == [])
    }

    @Test func layoutKeepsEverySlotDistinctAcrossRings() {
        let positions = (0..<60).map(AlbumGraphLayout.position)
        #expect(Set(positions).count == 60)
        #expect(positions.prefix(6).allSatisfy { abs(($0 * $0).sum() - 106 * 106) < 0.001 })
        #expect(positions.dropFirst(6).allSatisfy { ($0 * $0).sum() > 106 * 106 })
    }
}
