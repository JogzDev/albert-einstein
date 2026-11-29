#if DEBUG
import SwiftUI

/// Clarões brancos curtos, em intervalos irregulares (dois golpes seguidos, às vezes).
struct ForestLightning: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let period = 9.0
            let k = floor(t / period)
            // início do clarão dentro do ciclo, diferente a cada ciclo
            let start = 1.5 + 5.0 * frac(sin(k * 12.9898) * 43758.5453)
            let u = t - k * period - start
            let flash = max(burst(u, 0), 0.7 * burst(u, 0.22))
            Color.white.opacity(reduceMotion ? 0 : flash * 0.55)
        }
    }

    private func burst(_ u: Double, _ at: Double) -> Double {
        let x = u - at
        return x < 0 || x > 0.2 ? 0 : (x < 0.03 ? x / 0.03 : exp(-(x - 0.03) * 22))
    }
    private func frac(_ v: Double) -> Double { v - floor(v) }
}
#endif
