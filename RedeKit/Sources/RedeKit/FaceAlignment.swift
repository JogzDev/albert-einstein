import CoreGraphics

public enum FaceAlignment {
    public enum Method: String, Sendable {
        case pupils
        /// At least one eye, nose or mouth region replaced a missing original landmark.
        case regions
    }

    public enum MissingRegion: Sendable {
        case pupil, nose, lips
    }

    /// Points in image coordinates, all using the same origin. Empty arrays mean unavailable regions.
    public struct Landmarks: Sendable {
        public var leftPupil, rightPupil, leftEye, rightEye: [CGPoint]
        public var noseCrest, nose, outerLips, innerLips: [CGPoint]

        public init(
            leftPupil: [CGPoint] = [], rightPupil: [CGPoint] = [],
            leftEye: [CGPoint] = [], rightEye: [CGPoint] = [],
            noseCrest: [CGPoint] = [], nose: [CGPoint] = [],
            outerLips: [CGPoint] = [], innerLips: [CGPoint] = []
        ) {
            self.leftPupil = leftPupil
            self.rightPupil = rightPupil
            self.leftEye = leftEye
            self.rightEye = rightEye
            self.noseCrest = noseCrest
            self.nose = nose
            self.outerLips = outerLips
            self.innerLips = innerLips
        }

        /// First unrecoverable region, in selection order; a missing pupil is recoverable with its eye region.
        public var missingRegion: MissingRegion? {
            if (leftPupil.isEmpty && leftEye.isEmpty) || (rightPupil.isEmpty && rightEye.isEmpty) { return .pupil }
            if noseCrest.isEmpty && nose.isEmpty { return .nose }
            if outerLips.isEmpty && innerLips.isEmpty { return .lips }
            return nil
        }
    }

    public struct FivePoints: Sendable {
        public let points: [CGPoint]
        public let method: Method
    }

    /// Eyes, nose tip and mouth corners in template order (left as seen in the image).
    /// The original pupil/crest/outer-lip path keeps exactly the same operations and ordering.
    public static func fivePoints(_ landmarks: Landmarks) -> FivePoints? {
        func center(_ points: [CGPoint]) -> CGPoint? {
            guard !points.isEmpty else { return nil }
            let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
            return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
        }
        guard let a = landmarks.leftPupil.first ?? center(landmarks.leftEye),
              let b = landmarks.rightPupil.first ?? center(landmarks.rightEye)
        else { return nil }
        let (leftEye, rightEye) = a.x <= b.x ? (a, b) : (b, a)
        let eyesMid = CGPoint(x: (leftEye.x + rightEye.x) / 2, y: (leftEye.y + rightEye.y) / 2)
        let axis = CGPoint(x: rightEye.x - leftEye.x, y: rightEye.y - leftEye.y)
        func along(_ p: CGPoint) -> CGFloat { p.x * axis.x + p.y * axis.y }
        func distanceToEyes(_ p: CGPoint) -> CGFloat { hypot(p.x - eyesMid.x, p.y - eyesMid.y) }

        // Rotation-proof: farthest nose point from the eyes, and lip extremes along the eye line.
        let nose = landmarks.noseCrest.isEmpty ? landmarks.nose : landmarks.noseCrest
        let lips = landmarks.outerLips.isEmpty ? landmarks.innerLips : landmarks.outerLips
        guard let noseTip = nose.max(by: { distanceToEyes($0) < distanceToEyes($1) }),
              let leftMouth = lips.min(by: { along($0) < along($1) }),
              let rightMouth = lips.max(by: { along($0) < along($1) })
        else { return nil }
        let usedRegions = landmarks.leftPupil.isEmpty || landmarks.rightPupil.isEmpty
            || landmarks.noseCrest.isEmpty || landmarks.outerLips.isEmpty
        return FivePoints(
            points: [leftEye, rightEye, noseTip, leftMouth, rightMouth],
            method: usedRegions ? .regions : .pupils
        )
    }

    public static let size: CGFloat = 112
    /// ArcFace 5-point template for a 112×112 crop, in pixels with a top-left origin:
    /// left eye, right eye, nose tip, left mouth corner, right mouth corner ("left" as seen in the image).
    public static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014),
        CGPoint(x: 56.0252, y: 71.7366), CGPoint(x: 41.5493, y: 92.3655),
        CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// Least-squares similarity (rotation + uniform scale + translation, never a reflection)
    /// that maps `points[i]` onto `target[i]` (Umeyama 1991).
    /// Returns nil if the counts differ, there are fewer than 2 points, or the source points are all the same.
    /// If the optimal scale is zero, the returned transform collapses points to the target centroid.
    public static func similarityTransform(
        from points: [CGPoint], to target: [CGPoint] = template
    ) -> CGAffineTransform? {
        guard points.count == target.count, points.count >= 2 else { return nil }

        // Accumulate offsets to preserve precision for points far from the origin.
        let sourceAnchor = points[0]
        let targetAnchor = target[0]
        var sourceMean = CGPoint.zero
        var targetMean = CGPoint.zero
        for index in points.indices {
            sourceMean.x += points[index].x - sourceAnchor.x
            sourceMean.y += points[index].y - sourceAnchor.y
            targetMean.x += target[index].x - targetAnchor.x
            targetMean.y += target[index].y - targetAnchor.y
        }
        let count = CGFloat(points.count)
        sourceMean.x = sourceAnchor.x + sourceMean.x / count
        sourceMean.y = sourceAnchor.y + sourceMean.y / count
        targetMean.x = targetAnchor.x + targetMean.x / count
        targetMean.y = targetAnchor.y + targetMean.y / count

        var sourceVariance: CGFloat = 0
        var dot: CGFloat = 0
        var cross: CGFloat = 0
        for index in points.indices {
            let sourceX = points[index].x - sourceMean.x
            let sourceY = points[index].y - sourceMean.y
            let targetX = target[index].x - targetMean.x
            let targetY = target[index].y - targetMean.y
            sourceVariance += sourceX * sourceX + sourceY * sourceY
            dot += sourceX * targetX + sourceY * targetY
            cross += sourceX * targetY - sourceY * targetX
        }
        guard sourceVariance > 0 else { return nil }

        // In 2D, Umeyama's determinant-corrected SVD reduces to these two terms:
        // dot = covariance trace, cross = covariance[1, 0] - covariance[0, 1].
        // The corrected singular-value sum is hypot(dot, cross). Dividing by the
        // source variance gives scale, and normalizing (dot, cross) gives rotation.
        // Combining them directly avoids an SVD and enforces [a, -b; b, a],
        // whose determinant is a² + b², even for reflected input (zero at zero scale).
        let a = dot / sourceVariance
        let b = cross / sourceVariance
        return CGAffineTransform(
            a: a, b: b, c: -b, d: a,
            tx: targetMean.x - a * sourceMean.x + b * sourceMean.y,
            ty: targetMean.y - b * sourceMean.x - a * sourceMean.y
        )
    }
}
