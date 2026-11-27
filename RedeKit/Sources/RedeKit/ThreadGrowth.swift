/// Timing for a replay down a prepared thread, including rows where the person is absent.
public struct ThreadGrowth: Sendable {
    public let firstRow: Double
    public let lastRow: Double
    public let duration: Double

    public init(firstRow: Double, lastRow: Double) {
        self.firstRow = firstRow
        self.lastRow = lastRow
        duration = firstRow == lastRow ? 0.6 : min(6, max(1.2, (lastRow - firstRow) * 0.45))
    }

    /// Matches SwiftUI's timingCurve(1/3, 0, 2/3, 1), whose x coordinate is linear.
    public func progress(at elapsed: Double) -> Double {
        let t = min(1, max(0, elapsed / duration))
        return t * t * (3 - 2 * t)
    }

    public func arrival(at row: Double) -> Double {
        guard lastRow > firstRow else { return duration / 2 }
        let fraction = min(1, max(0, (row - firstRow) / (lastRow - firstRow)))
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<40 {
            let middle = (lower + upper) / 2
            if middle * middle * (3 - 2 * middle) < fraction {
                lower = middle
            } else {
                upper = middle
            }
        }
        return (lower + upper) / 2 * duration
    }
}
