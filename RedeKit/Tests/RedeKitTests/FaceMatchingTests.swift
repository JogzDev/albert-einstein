import CoreGraphics
import Testing
@testable import RedeKit

struct FaceMatchingTests {
    private func box(_ x: CGFloat, _ y: CGFloat = 0) -> CGRect {
        CGRect(x: x, y: y, width: 1, height: 1)
    }

    @Test func noOldFaces() {
        #expect(FaceMatching.pairs(old: [], new: [box(0), box(2)]).isEmpty)
    }

    @Test func slightlyShiftedFacesKeepTheirMatches() {
        let pairs = FaceMatching.pairs(old: [box(0), box(2)], new: [box(2.1), box(0.1)])
        #expect(Set(pairs.map(\.oldIndex)) == [0, 1])
        #expect(pairs.contains(.init(oldIndex: 0, newIndex: 1)))
        #expect(pairs.contains(.init(oldIndex: 1, newIndex: 0)))
    }

    @Test func additionalFaceRemainsUnmatched() {
        #expect(FaceMatching.pairs(old: [box(0)], new: [box(3), box(0)]) == [
            .init(oldIndex: 0, newIndex: 1)
        ])
    }

    @Test func missingFaceRemainsUnmatched() {
        #expect(FaceMatching.pairs(old: [box(0), box(3)], new: [box(3)]) == [
            .init(oldIndex: 1, newIndex: 0)
        ])
        #expect(FaceMatching.pairs(old: [box(0)], new: []).isEmpty)
    }

    @Test func neighboringFacesTakeGloballyHighestOverlapFirst() {
        // An old-face-first greedy pass takes new[0] for old[0] (IoU ~0.82), swapping identities.
        // old[1] has the stronger claim (IoU 1); old[0] then takes new[1] (IoU ~0.67).
        #expect(FaceMatching.pairs(old: [box(0.1), box(0)], new: [box(0), box(0.3)]) == [
            .init(oldIndex: 1, newIndex: 0), .init(oldIndex: 0, newIndex: 1)
        ])
    }

    @Test func overlapBelowHalfIsRejected() {
        #expect(FaceMatching.pairs(old: [box(0)], new: [box(0.34)]).isEmpty)
    }

    @Test func overlapExactlyHalfIsAccepted() {
        #expect(FaceMatching.pairs(
            old: [CGRect(x: 0, y: 0, width: 3, height: 1)],
            new: [CGRect(x: 1, y: 0, width: 3, height: 1)]
        ) == [.init(oldIndex: 0, newIndex: 0)])
    }

    @Test func equalOverlapsUseEachFaceOnceInStableOrder() {
        #expect(FaceMatching.pairs(old: [box(0), box(0)], new: [box(0), box(0)]) == [
            .init(oldIndex: 0, newIndex: 0), .init(oldIndex: 1, newIndex: 1)
        ])
    }

    @Test func emptyAndDisjointBoxesDoNotMatch() {
        #expect(FaceMatching.pairs(old: [.zero, box(0)], new: [.zero, box(3)]).isEmpty)
    }
}
