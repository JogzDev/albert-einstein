import Foundation
import Testing
@testable import RedeKit

struct FaceLabelLayoutTests {
    @Test func neighbouringNamesReserveSeparateSpace() {
        let image = CGRect(x: 10, y: 20, width: 340, height: 210)
        let faces = [CGRect(x: 88, y: 90, width: 47, height: 46),
                     CGRect(x: 155, y: 71, width: 34, height: 36),
                     CGRect(x: 209, y: 79, width: 29, height: 34),
                     CGRect(x: 232, y: 151, width: 35, height: 35)]
        let badges = FaceLabelLayout.place(faces: faces, sizes: Array(repeating: CGSize(width: 75, height: 20), count: 4),
                                           in: image).compactMap { $0 }
        #expect(badges.count == 4)
        for (index, badge) in badges.enumerated() {
            #expect(image.contains(badge))
            #expect(!faces.contains { $0.intersects(badge) })
            #expect(!badges.dropFirst(index + 1).contains { $0.intersects(badge) })
        }
    }

    @Test func crowdedPhotoKeepsItsFaceTouchTargetWithoutAnObscuringLabel() {
        let image = CGRect(x: 0, y: 0, width: 80, height: 80)
        let faces = [CGRect(x: 3, y: 3, width: 74, height: 74)]
        #expect(FaceLabelLayout.place(faces: faces, sizes: [CGSize(width: 75, height: 20)], in: image) == [nil])
    }
}
