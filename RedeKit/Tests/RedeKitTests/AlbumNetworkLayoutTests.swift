import Foundation
import Testing
@testable import RedeKit

struct AlbumNetworkLayoutTests {
    @Test(arguments: [CGSize(width: 348, height: 288), CGSize(width: 780, height: 460)])
    func labelsAndPortraitsFitInDenseNetworks(viewport: CGSize) {
        let people = (0..<24).map { "person-\($0)" }
        let layout = AlbumNetworkLayout(personIDs: people, sharedPhotos: [], viewport: viewport)
        let frame = CGRect(origin: .zero, size: layout.size).insetBy(dx: 8, dy: 8)
        #expect(layout.people.map(\.id) == people)
        #expect(layout.photos.isEmpty)
        for (index, node) in layout.people.enumerated() {
            #expect(frame.contains(node.portrait))
            #expect(frame.contains(node.label))
            #expect(!layout.people.dropFirst(index + 1).contains { $0.bounds.intersects(node.bounds) })
        }
        let terminalIDs = layout.roots.compactMap { root -> String? in
            if case let .person(id) = root.kind { return id }
            return nil
        }
        #expect(Set(terminalIDs) == Set(people))
        for root in layout.roots {
            for node in layout.people where !root.people.contains(node.id) {
                #expect(!zip(root.points, root.points.dropFirst()).contains {
                    AlbumNetworkLayout.crosses($0, $1, rect: node.bounds)
                })
            }
        }
    }

    @Test func elevenPeopleFitTheInitialPhoneViewport() {
        let viewport = CGSize(width: 348, height: 288)
        let people = (0..<11).map { "person-\($0)" }
        let layout = AlbumNetworkLayout(personIDs: people, sharedPhotos: [], viewport: viewport)
        #expect(layout.size == viewport)
        #expect(layout.people.count == 11)
    }

    @Test func sharedPhotosUseOnlyTheirActualParticipants() {
        let graph = AlbumGraph(photos: [
            .init(id: "one", personIDs: ["a", "b"]),
            .init(id: "two", personIDs: ["b", "c"]),
            .init(id: "three", personIDs: ["a", "c"]),
            .init(id: "solo", personIDs: ["b"])
        ], ownerIDs: [])
        #expect(graph.sharedPhotos(containingAll: []).isEmpty)
        #expect(graph.sharedPhotos(containingAll: ["a", "b", "c"]).isEmpty)
        #expect(graph.sharedPhotos(containingAll: ["b", "c"]).map(\.id) == ["two"])
        let shared = graph.sharedPhotos(containingAll: ["b"])
        let layout = AlbumNetworkLayout(personIDs: ["a", "b", "c"], sharedPhotos: shared,
                                        viewport: CGSize(width: 350, height: 288))
        #expect(layout.photos.map(\.id) == ["one", "two"])
        #expect(layout.roots.count == 4)
        for root in layout.roots {
            guard case let .sharedPhoto(photoID, personID) = root.kind,
                  let photo = shared.first(where: { $0.id == photoID }) else {
                Issue.record("Expected a photo-to-person connection")
                continue
            }
            #expect(photo.personIDs.contains(personID))
            for node in layout.people where node.id != personID {
                #expect(!zip(root.points, root.points.dropFirst()).contains {
                    AlbumNetworkLayout.crosses($0, $1, rect: node.bounds)
                })
            }
        }
    }
}
