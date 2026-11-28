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
        #expect(Set(terminalIDs) == Set(people), "Missing routes: \(Set(people).subtracting(terminalIDs))")
        #expect(layout.people.allSatisfy { $0.portrait.minY > layout.hub.y + AlbumNetworkLayout.rootSize / 2 })
        for root in layout.roots {
            for node in layout.people {
                let obstacle = root.people.contains(node.id) ? node.label : node.bounds
                #expect(!zip(root.points, root.points.dropFirst()).contains {
                    AlbumNetworkLayout.crosses($0, $1, rect: obstacle)
                })
            }
        }
    }

    @Test func elevenPeopleFitTheInitialPhoneViewport() {
        let viewport = CGSize(width: 348, height: 555)
        let people = (0..<11).map { "person-\($0)" }
        let layout = AlbumNetworkLayout(personIDs: people, sharedPhotos: [], viewport: viewport)
        #expect(layout.size == viewport)
        #expect(layout.people.count == 11)
    }

    @Test func focusedPhotosUseOnlyTheirActualParticipants() {
        let graph = AlbumGraph(photos: [
            .init(id: "one", personIDs: ["a", "b"]),
            .init(id: "two", personIDs: ["b", "c"]),
            .init(id: "three", personIDs: ["a", "c"]),
            .init(id: "solo", personIDs: ["b"]),
            .init(id: "pending", personIDs: ["b"], hasUnnamedFaces: true)
        ], ownerIDs: [])
        #expect(graph.focusedPhotos(for: []).isEmpty)
        #expect(graph.focusedPhotos(for: ["b"]).map(\.id) == ["one", "pending", "solo", "two"])
        #expect(graph.focusedPhotos(for: ["b", "c"]).map(\.id) == ["solo", "two"])
        let shared = graph.focusedPhotos(for: ["a", "b", "c"])
        let layout = AlbumNetworkLayout(personIDs: ["a", "b", "c"], sharedPhotos: shared,
                                        viewport: CGSize(width: 350, height: 288))
        #expect(Set(layout.photos.map(\.id)) == ["one", "three", "two", "solo"])
        #expect(layout.roots.count == 7)
        for root in layout.roots {
            guard case let .sharedPhoto(photoID, personID) = root.kind,
                  let photo = shared.first(where: { $0.id == photoID }) else {
                Issue.record("Expected a photo-to-person connection")
                continue
            }
            #expect(photo.personIDs.contains(personID))
            for node in layout.people {
                let obstacle = node.id == personID ? node.label : node.bounds
                #expect(!zip(root.points, root.points.dropFirst()).contains {
                    AlbumNetworkLayout.crosses($0, $1, rect: obstacle)
                })
            }
        }
    }

    @Test func focusedPairUsesTheWidthOfThePhoneAndLeavesRoomForSoloPhotos() {
        let layout = AlbumNetworkLayout(personIDs: ["a", "b"], sharedPhotos: [
            .init(id: "solo-a", personIDs: ["a"]),
            .init(id: "solo-b", personIDs: ["b"]),
            .init(id: "together", personIDs: ["a", "b"])
        ], viewport: CGSize(width: 350, height: 615))
        let left = layout.people[0].portrait.midX
        let right = layout.people[1].portrait.midX
        let group = layout.photos.first { $0.id == "together" }
        #expect(left < layout.center.x && right > layout.center.x)
        #expect(group.map { (left..<right).contains($0.point.x) } == true)
        #expect(group?.point == layout.center)
        let minY = layout.photos.map(\.point.y).min() ?? 0
        let maxY = layout.photos.map(\.point.y).max() ?? 0
        #expect(maxY - minY <= layout.size.height / 3)
        #expect(layout.roots.count == 4)
    }

    @Test func strongCoOccurrencesKeepPortraitsOnTheSameBranch() {
        let names = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let viewport = CGSize(width: 350, height: 600)
        let layout = AlbumNetworkLayout(personIDs: names, sharedPhotos: [], viewport: viewport,
                                        pairCounts: [.init("a", "h"): 5, .init("e", "g"): 3])
        let pair = layout.people.filter { $0.id == "a" || $0.id == "h" }.map(\.point)
        #expect(hypot(pair[0].x - pair[1].x, pair[0].y - pair[1].y) < 125)
        #expect(layout.roots.contains { $0.people.isSuperset(of: ["a", "h"]) })
        for branch in layout.roots {
            #expect(branch.curves.allSatisfy { curve in
                let dx = curve.end.x - curve.start.x, dy = curve.end.y - curve.start.y
                return abs(dx * (curve.first.y - curve.start.y) - dy * (curve.first.x - curve.start.x)) > 0.0001
            })
        }
    }

    @Test func focusedNetworkCentersTheMostSharedPhotoOrTheSinglePortrait() {
        let viewport = CGSize(width: 350, height: 600)
        let layout = AlbumNetworkLayout(personIDs: ["a", "b", "c"], sharedPhotos: [
            .init(id: "two", personIDs: ["a", "b"]),
            .init(id: "three", personIDs: ["a", "b", "c"])
        ], viewport: viewport)
        #expect(layout.featuredPhotoID == "three")
        #expect(layout.photos.first { $0.id == "three" }?.point == layout.center)
        let solo = AlbumNetworkLayout(personIDs: ["a"], sharedPhotos: (0..<12).map {
            .init(id: "\($0)", personIDs: ["a"])
        }, viewport: viewport)
        #expect(solo.people.first?.point == solo.center)
        #expect(solo.photos.count == 12 && solo.roots.count == 12)
    }

    @Test(arguments: [CGSize(width: 361, height: 600), CGSize(width: 740, height: 425)])
    func denseRootNetworkKeepsEveryPersonConnected(viewport: CGSize) {
        let ids = (0..<34).map { "\($0)" }
        let photos = (0..<60).map { index in
            AlbumGraph.Photo(id: "photo-\(index)", personIDs: [
                ids[index % ids.count], ids[(index + 1) % ids.count], ids[(index + 6) % ids.count]
            ])
        }
        let graph = AlbumGraph(photos: photos, ownerIDs: [])
        let layout = AlbumNetworkLayout(personIDs: ids, sharedPhotos: [], viewport: viewport,
                                        pairCounts: graph.sharedPhotoCounts)
        let terminals = layout.roots.compactMap { node -> String? in
            if case let .person(id) = node.kind { return id }
            return nil
        }
        #expect(Set(terminals) == Set(ids), "Missing routes: \(Set(ids).subtracting(terminals))")
        #expect(layout.people.allSatisfy { $0.portrait.minY >= layout.hub.y + AlbumNetworkLayout.rootSize / 2 })
    }

    @Test func selectingAPersonKeepsEveryCompatiblePersonAlreadySelected() {
        let graph = AlbumGraph(photos: [
            .init(id: "one", personIDs: ["a", "owner"]),
            .init(id: "two", personIDs: ["a", "b"]),
            .init(id: "three", personIDs: ["other"])
        ], ownerIDs: ["owner"])
        #expect(graph.selection([], toggling: "a") == ["a"])
        #expect(graph.selection(["a"], toggling: "b") == ["a", "b"])
        #expect(graph.selection(["b"], toggling: "a") == ["b", "a"])
        #expect(graph.selection(["a"], toggling: "owner") == ["a", "owner"])
        #expect(graph.selection(["a", "owner"], toggling: "a") == ["owner"])
        let next = graph.selection(["a", "owner"], toggling: "b")
        #expect(next == ["a", "b"])
        #expect(graph.focusedPhotos(for: next) == [.init(id: "two", personIDs: ["a", "b"])])
        #expect(graph.selection(["b"], toggling: "other") == ["other"])
        #expect(graph.focusedPhotos(for: ["owner"]) == [.init(id: "one", personIDs: ["owner"])])
    }

    @Test func cameraZoomsAboutTheGestureAndKeepsPanInsideTheNetwork() {
        let viewport = CGSize(width: 350, height: 500)
        let content = CGSize(width: 350, height: 1_000)
        let fit = AlbumNetworkCamera.fit(content: content, viewport: viewport)
        #expect(fit.scale == 0.5)
        let anchor = CGPoint(x: 10, y: -80)
        let zoom = fit.moved(magnification: 4, anchor: anchor, content: content, viewport: viewport)
        let visibleBefore = CGPoint(x: fit.center.x + anchor.x / fit.scale,
                                   y: fit.center.y + anchor.y / fit.scale)
        #expect(zoom.screenPosition(of: visibleBefore, in: viewport) == CGPoint(x: 185, y: 170))
        let pan = zoom.moved(translation: CGSize(width: 10_000, height: -10_000), content: content, viewport: viewport)
        #expect(pan.center == CGPoint(x: 87.5, y: 875))
        #expect(pan.moved(magnification: 0.01, content: content, viewport: viewport) == fit)
    }
}
