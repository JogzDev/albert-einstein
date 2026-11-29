#if DEBUG
import SwiftUI

/// Precipitação em duas profundidades aparentes, desenhada em um único Canvas.
struct ForestPrecipitation: View {
    let weather: ForestWeather
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let wind = min(90, weather.windKmh) * 2.6 + 14
                switch weather.precipitation {
                case .rain:
                    draw(.rain, time: time, wind: wind, in: context, size: size)
                case .snow:
                    draw(.snow, time: time, wind: wind, in: context, size: size)
                case .hail:
                    draw(.hail, time: time, wind: wind, in: context, size: size)
                case .none:
                    break
                }
            }
        }
    }

    private func draw(_ kind: ForestWeather.Precipitation, time: Double, wind: Double, in context: GraphicsContext, size: CGSize) {
        let count: Int
        let speed: Double
        switch kind {
        case .rain: (count, speed) = (210, 770)
        case .snow: (count, speed) = (105, 62)
        case .hail: (count, speed) = (75, 490)
        case .none: return
        }
        let intensity = min(1, max(0, weather.intensity))
        let density = Double(count) * (0.38 + intensity * 0.62) * (reduceMotion ? 0.35 : 1)
        guard size.width > 0, size.height > 0 else { return }

        for layer in 0..<2 {
            let depth = layer == 0 ? 0.62 : 1
            let width = size.width + 70
            let height = size.height + 80
            var path = Path()

            for index in 0..<Int(density / 2) {
                let seed = Double(index + layer * 211)
                let particleSpeed = speed * depth * (0.75 + fraction(seed * 0.732) * 0.5)
                let sway = kind == .snow ? sin(time * 1.4 + seed) * 14 * depth : 0
                let x = wrap(fraction(seed * 0.618) * width + time * wind * depth + sway, by: width) - 35
                let y = wrap(fraction(seed * 0.414) * height + time * particleSpeed, by: height) - 40
                switch kind {
                case .rain:
                    let length = 13 * depth + intensity * 8
                    path.move(to: CGPoint(x: x - length * wind * depth / particleSpeed, y: y - length))
                    path.addLine(to: CGPoint(x: x, y: y))
                case .snow, .hail:
                    let diameter = (kind == .snow ? 4.5 : 6.5) * depth * (0.7 + fraction(seed * 0.381) * 0.7)
                    path.addEllipse(in: CGRect(x: x, y: y, width: diameter, height: diameter))
                case .none: break
                }
            }

            if kind == .rain {
                context.stroke(path, with: .color(Color(red: 0.72, green: 0.84, blue: 0.97).opacity(0.44 * depth)),
                               style: StrokeStyle(lineWidth: 1.1 * depth, lineCap: .round))
            } else {
                context.fill(path, with: .color(Color.white.opacity((kind == .hail ? 0.9 : 0.75) * depth)))
            }
        }
    }

    private func fraction(_ value: Double) -> Double { value - floor(value) }

    private func wrap(_ value: Double, by length: Double) -> Double {
        fraction(value / length) * length
    }
}
#endif
