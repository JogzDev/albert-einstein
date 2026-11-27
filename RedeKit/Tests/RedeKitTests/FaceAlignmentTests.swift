import CoreGraphics
import Testing
import RedeKit

struct FaceAlignmentTests {
    private let eyes = [CGPoint(x: 20, y: 80), CGPoint(x: 80, y: 80)]
    private let crest = [CGPoint(x: 50, y: 75), CGPoint(x: 50, y: 60)]
    private let lips = [
        CGPoint(x: 50, y: 30), CGPoint(x: 70, y: 35),
        CGPoint(x: 50, y: 40), CGPoint(x: 30, y: 35),
    ]

    @Test func pupilsAndOriginalRegionsTakePrecedence() throws {
        let selection = try #require(FaceAlignment.fivePoints(.init(
            leftPupil: [eyes[1], .zero], rightPupil: [eyes[0], .zero],
            leftEye: [.zero], rightEye: [.zero], noseCrest: crest, nose: [.zero],
            outerLips: lips, innerLips: [.zero]
        )))
        #expect(selection.method == .pupils)
        #expect(selection.points == [eyes[0], eyes[1], crest[1], lips[3], lips[1]])
    }

    @Test(arguments: [false, true])
    func missingPupilUsesOnlyItsEyeRegion(bothMissing: Bool) throws {
        let selection = try #require(FaceAlignment.fivePoints(.init(
            leftPupil: [], rightPupil: bothMissing ? [] : [eyes[1]],
            leftEye: [CGPoint(x: 18, y: 79), CGPoint(x: 22, y: 81)],
            rightEye: bothMissing ? [CGPoint(x: 76, y: 78), CGPoint(x: 84, y: 82)] : [.zero],
            noseCrest: crest, outerLips: lips
        )))
        #expect(selection.method == .regions)
        #expect(selection.points == [eyes[0], eyes[1], crest[1], lips[3], lips[1]])
    }

    @Test func missingOuterLipsUsesInnerExtremes() throws {
        let selection = try #require(FaceAlignment.fivePoints(.init(
            leftPupil: [eyes[0]], rightPupil: [eyes[1]], noseCrest: crest, innerLips: lips
        )))
        #expect(selection.method == .regions)
        #expect(selection.points == [eyes[0], eyes[1], crest[1], lips[3], lips[1]])
    }

    @Test func missingCrestUsesFarthestNosePoint() throws {
        let selection = try #require(FaceAlignment.fivePoints(.init(
            leftPupil: [eyes[0]], rightPupil: [eyes[1]], nose: crest, outerLips: lips
        )))
        #expect(selection.method == .regions)
        #expect(selection.points == [eyes[0], eyes[1], crest[1], lips[3], lips[1]])
    }

    @Test(arguments: [CGFloat(-65), 0, 37, 75])
    func rotatedRegionsKeepNoseAndMouthOrder(degrees: CGFloat) throws {
        let angle = degrees * .pi / 180
        let rotation = CGAffineTransform(
            a: cos(angle), b: sin(angle), c: -sin(angle), d: cos(angle), tx: 130, ty: 70
        )
        let selection = try #require(FaceAlignment.fivePoints(.init(
            leftEye: [eyes[0].applying(rotation)], rightEye: [eyes[1].applying(rotation)],
            nose: crest.map { $0.applying(rotation) }, innerLips: lips.map { $0.applying(rotation) }
        )))
        let expected = [eyes[0], eyes[1], crest[1], lips[3], lips[1]].map { $0.applying(rotation) }
        #expect(selection.method == .regions)
        #expect(selection.points == expected)
        let target = FaceAlignment.template.map { CGPoint(x: $0.x, y: FaceAlignment.size - $0.y) }
        let baseline = try #require(FaceAlignment.similarityTransform(
            from: [eyes[0], eyes[1], crest[1], lips[3], lips[1]], to: target
        ))
        let actual = try #require(FaceAlignment.similarityTransform(from: selection.points, to: target))
        expectTransform(actual, near: rotation.inverted().concatenating(baseline))
    }

    @Test func missingRegionsReturnNilAndFirstReason() {
        var landmarks = FaceAlignment.Landmarks()
        #expect(FaceAlignment.fivePoints(landmarks) == nil)
        #expect(landmarks.missingRegion == .pupil)
        landmarks.leftPupil = [eyes[0]]
        #expect(FaceAlignment.fivePoints(landmarks) == nil)
        #expect(landmarks.missingRegion == .pupil)
        landmarks.rightEye = [eyes[1]]
        #expect(FaceAlignment.fivePoints(landmarks) == nil)
        #expect(landmarks.missingRegion == .nose)
        landmarks.nose = crest
        #expect(FaceAlignment.fivePoints(landmarks) == nil)
        #expect(landmarks.missingRegion == .lips)
        landmarks.innerLips = lips
        #expect(FaceAlignment.fivePoints(landmarks) != nil)
        #expect(landmarks.missingRegion == nil)
    }

    /// Frozen pre-B6 selector: exact equality protects the already calibrated path, including ties and ordering.
    private func originalFivePoints(_ landmarks: FaceAlignment.Landmarks) -> [CGPoint]? {
        guard let a = landmarks.leftPupil.first, let b = landmarks.rightPupil.first else { return nil }
        let (leftEye, rightEye) = a.x <= b.x ? (a, b) : (b, a)
        let eyesMid = CGPoint(x: (leftEye.x + rightEye.x) / 2, y: (leftEye.y + rightEye.y) / 2)
        let axis = CGPoint(x: rightEye.x - leftEye.x, y: rightEye.y - leftEye.y)
        func along(_ p: CGPoint) -> CGFloat { p.x * axis.x + p.y * axis.y }
        func distanceToEyes(_ p: CGPoint) -> CGFloat { hypot(p.x - eyesMid.x, p.y - eyesMid.y) }
        guard let noseTip = landmarks.noseCrest.max(by: { distanceToEyes($0) < distanceToEyes($1) }),
              let leftMouth = landmarks.outerLips.min(by: { along($0) < along($1) }),
              let rightMouth = landmarks.outerLips.max(by: { along($0) < along($1) })
        else { return nil }
        return [leftEye, rightEye, noseTip, leftMouth, rightMouth]
    }

    @Test(arguments: [CGFloat(-130), -65, 0, 37, 90, 170])
    func originalPathIsExactlyUnchanged(degrees: CGFloat) throws {
        let angle = degrees * .pi / 180
        let transform = CGAffineTransform(
            a: 1.73 * cos(angle), b: 1.73 * sin(angle),
            c: -1.73 * sin(angle), d: 1.73 * cos(angle), tx: 230.71, ty: -81.32
        )
        let landmarks = FaceAlignment.Landmarks(
            leftPupil: [eyes[1].applying(transform)], rightPupil: [eyes[0].applying(transform)],
            leftEye: [.zero], rightEye: [.zero],
            noseCrest: (crest + [crest[1]]).map { $0.applying(transform) }, nose: [.zero],
            outerLips: (lips + [lips[1]]).map { $0.applying(transform) }, innerLips: [.zero]
        )
        let original = try #require(originalFivePoints(landmarks))
        let selection = try #require(FaceAlignment.fivePoints(landmarks))
        #expect(selection.method == .pupils)
        #expect(selection.points == original)
        let target = FaceAlignment.template.map { CGPoint(x: $0.x, y: FaceAlignment.size - $0.y) }
        #expect(FaceAlignment.similarityTransform(from: selection.points, to: target)
            == FaceAlignment.similarityTransform(from: original, to: target))
    }

    private func expectTransform(
        _ actual: CGAffineTransform, near expected: CGAffineTransform, tolerance: CGFloat = 1e-9
    ) {
        #expect(abs(actual.a - expected.a) < tolerance)
        #expect(abs(actual.b - expected.b) < tolerance)
        #expect(abs(actual.c - expected.c) < tolerance)
        #expect(abs(actual.d - expected.d) < tolerance)
        #expect(abs(actual.tx - expected.tx) < tolerance)
        #expect(abs(actual.ty - expected.ty) < tolerance)
    }

    private func expectMapping(
        _ source: [CGPoint], to target: [CGPoint], using transform: CGAffineTransform,
        tolerance: CGFloat = 1e-9
    ) {
        for (point, expected) in zip(source, target) {
            let actual = point.applying(transform)
            #expect(abs(actual.x - expected.x) < tolerance)
            #expect(abs(actual.y - expected.y) < tolerance)
        }
    }

    @Test func templateToItselfIsIdentity() throws {
        #expect(FaceAlignment.size == 112)
        let transform = try #require(FaceAlignment.similarityTransform(from: FaceAlignment.template))
        expectTransform(transform, near: .identity)
    }

    @Test(arguments: [CGFloat(-65), 0, 37, 170])
    func recoversKnownRotationScaleAndTranslation(degrees: CGFloat) throws {
        let angle = degrees * .pi / 180
        let applied = CGAffineTransform(
            a: 2.4 * cos(angle), b: 2.4 * sin(angle),
            c: -2.4 * sin(angle), d: 2.4 * cos(angle), tx: 230, ty: -81
        )
        let source = FaceAlignment.template.map { $0.applying(applied) }
        let transform = try #require(FaceAlignment.similarityTransform(from: source))
        expectTransform(transform, near: applied.inverted())
        expectMapping(source, to: FaceAlignment.template, using: transform)

        let forward = try #require(FaceAlignment.similarityTransform(
            from: FaceAlignment.template, to: source
        ))
        expectTransform(forward, near: applied)
    }

    @Test func smallNoiseStaysNearExpectedAlignment() throws {
        let applied = CGAffineTransform(a: 1.2, b: 1.6, c: -1.6, d: 1.2, tx: 120, ty: -40)
        let noise: [CGPoint] = [
            CGPoint(x: 0.04, y: -0.03), CGPoint(x: -0.02, y: 0.05),
            CGPoint(x: 0.01, y: 0.02), CGPoint(x: -0.05, y: -0.01),
            CGPoint(x: 0.03, y: -0.04),
        ]
        let source = zip(FaceAlignment.template, noise).map { point, offset in
            let transformed = point.applying(applied)
            return CGPoint(x: transformed.x + offset.x, y: transformed.y + offset.y)
        }
        let transform = try #require(FaceAlignment.similarityTransform(from: source))
        expectTransform(transform, near: applied.inverted(), tolerance: 0.05)
        expectMapping(source, to: FaceAlignment.template, using: transform, tolerance: 0.04)
    }

    @Test func twoPointsHaveExactSolution() throws {
        let source = [CGPoint(x: -3, y: 8), CGPoint(x: 7, y: -4)]
        let target = [CGPoint(x: 17, y: -21), CGPoint(x: -8, y: 31)]
        let transform = try #require(FaceAlignment.similarityTransform(from: source, to: target))
        expectMapping(source, to: target, using: transform)
        #expect(transform.a * transform.d - transform.b * transform.c > 0)
    }

    @Test func reflectedSourceStillProducesProperSimilarity() throws {
        let source = FaceAlignment.template.map { CGPoint(x: FaceAlignment.size - $0.x, y: $0.y) }
        let transform = try #require(FaceAlignment.similarityTransform(from: source))
        #expect(transform.a * transform.d - transform.b * transform.c > 0)
        #expect(abs(transform.a - transform.d) < 1e-9)
        #expect(abs(transform.b + transform.c) < 1e-9)

        // For a reflection, the corrected Umeyama scale uses the difference of
        // the singular values. Here covariance is diagonal with values (-4, 1).
        let rectangle = [
            CGPoint(x: -2, y: -1), CGPoint(x: 2, y: -1),
            CGPoint(x: 2, y: 1), CGPoint(x: -2, y: 1),
        ]
        let reflected = rectangle.map { CGPoint(x: -$0.x, y: $0.y) }
        let corrected = try #require(FaceAlignment.similarityTransform(from: rectangle, to: reflected))
        expectTransform(corrected, near: CGAffineTransform(a: -0.6, b: 0, c: 0, d: -0.6, tx: 0, ty: 0))

        // Equal singular values cancel under the reflection correction, giving zero scale.
        let square = rectangle.map { CGPoint(x: $0.x / 2, y: $0.y) }
        let mirroredSquare = square.map { CGPoint(x: -$0.x, y: $0.y) }
        let collapsed = try #require(FaceAlignment.similarityTransform(from: square, to: mirroredSquare))
        expectTransform(collapsed, near: CGAffineTransform(a: 0, b: 0, c: 0, d: 0, tx: 0, ty: 0))
    }

    @Test func invalidCountsAndCoincidentSourceReturnNil() {
        #expect(FaceAlignment.similarityTransform(from: []) == nil)
        #expect(FaceAlignment.similarityTransform(from: [], to: []) == nil)
        #expect(FaceAlignment.similarityTransform(from: [CGPoint(x: 1, y: 2)], to: [.zero]) == nil)
        #expect(FaceAlignment.similarityTransform(from: Array(FaceAlignment.template.prefix(2))) == nil)
        #expect(FaceAlignment.similarityTransform(from: FaceAlignment.template, to: [.zero]) == nil)
        #expect(FaceAlignment.similarityTransform(from: Array(repeating: .zero, count: 5)) == nil)
        #expect(FaceAlignment.similarityTransform(
            from: Array(repeating: CGPoint(x: 0.1, y: 0.3), count: 5)
        ) == nil)
    }

    @Test func bottomLeftCoordinatesMapToFlippedTemplate() throws {
        let applied = CGAffineTransform(a: -1.8, b: 0.7, c: -0.7, d: -1.8, tx: 350, ty: 270)
        let source = FaceAlignment.template.map { point in
            let topLeft = point.applying(applied)
            return CGPoint(x: topLeft.x, y: 480 - topLeft.y)
        }
        let target = FaceAlignment.template.map { CGPoint(x: $0.x, y: FaceAlignment.size - $0.y) }
        let transform = try #require(FaceAlignment.similarityTransform(from: source, to: target))
        expectMapping(source, to: target, using: transform)
        #expect(transform.a * transform.d - transform.b * transform.c > 0)
    }
}
