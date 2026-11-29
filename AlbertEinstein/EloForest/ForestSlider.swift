#if DEBUG
import SwiftUI

/// Slider dos ajustes: título e valor em cima, ícones nas pontas. Com `step`, o slider mostra as
/// marcas de cada nível e o iPhone dá um toque (haptic) a cada nível que passa.
struct ForestSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let low: String
    let high: String
    var format: (Double) -> String = { $0.formatted(.percent.precision(.fractionLength(0))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(Elo.cream.opacity(0.75))
            }
            .font(.subheadline)
            .accessibilityHidden(true)

            Slider(value: $value, in: range, step: step) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: low).accessibilityHidden(true)
            } maximumValueLabel: {
                Image(systemName: high).accessibilityHidden(true)
            }
            .tint(Elo.leaf)
            .accessibilityValue(format(value))
        }
    }
}
#endif
