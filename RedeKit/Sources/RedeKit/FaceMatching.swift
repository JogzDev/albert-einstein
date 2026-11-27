import CoreGraphics

/// Matches detections from two analysis versions without using identity or embeddings.
public enum FaceMatching {
    public struct Pair: Equatable, Sendable {
        public let oldIndex: Int
        public let newIndex: Int
    }

    /// Highest IoU first across all candidates, using each face at most once. Ties use input order.
    public static func pairs(old: [CGRect], new: [CGRect]) -> [Pair] {
        var candidates: [(pair: Pair, iou: CGFloat)] = []
        for (oldIndex, oldBox) in old.enumerated() {
            for (newIndex, newBox) in new.enumerated() {
                let overlap = oldBox.intersection(newBox)
                guard !overlap.isNull, !overlap.isEmpty else { continue }
                let intersection = overlap.width * overlap.height
                let union = oldBox.width * oldBox.height + newBox.width * newBox.height - intersection
                let iou = intersection / union
                guard iou >= 0.5 else { continue }
                candidates.append((Pair(oldIndex: oldIndex, newIndex: newIndex), iou))
            }
        }
        candidates.sort {
            if $0.iou != $1.iou { return $0.iou > $1.iou }
            if $0.pair.oldIndex != $1.pair.oldIndex { return $0.pair.oldIndex < $1.pair.oldIndex }
            return $0.pair.newIndex < $1.pair.newIndex
        }
        var usedOld: Set<Int> = []
        var usedNew: Set<Int> = []
        var pairs: [Pair] = []
        for candidate in candidates {
            let pair = candidate.pair
            guard !usedOld.contains(pair.oldIndex), !usedNew.contains(pair.newIndex) else { continue }
            usedOld.insert(pair.oldIndex)
            usedNew.insert(pair.newIndex)
            pairs.append(pair)
        }
        return pairs
    }
}
