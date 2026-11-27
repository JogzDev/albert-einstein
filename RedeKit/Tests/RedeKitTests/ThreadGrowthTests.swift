import Testing
@testable import RedeKit

@Test func growthDurationCountsTraversedRows() {
    #expect(ThreadGrowth(firstRow: 5, lastRow: 5).duration == 0.6)
    #expect(ThreadGrowth(firstRow: 5, lastRow: 5).arrival(at: 5) == 0.3)
    #expect(ThreadGrowth(firstRow: 0, lastRow: 1).duration == 1.2)
    #expect(ThreadGrowth(firstRow: 2, lastRow: 12).duration == 4.5)
    #expect(ThreadGrowth(firstRow: 0, lastRow: 100).duration == 6)
}

@Test func momentArrivalsMatchReplayCurve() {
    let growth = ThreadGrowth(firstRow: 2, lastRow: 12)
    for row in 2...12 {
        let elapsed = growth.arrival(at: Double(row))
        #expect(abs(growth.progress(at: elapsed) - Double(row - 2) / 10) < 0.000001)
    }
    #expect(growth.progress(at: -1) == 0)
    #expect(growth.progress(at: 20) == 1)
}
