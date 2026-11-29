#if DEBUG
import SwiftUI

struct ForestSoundControls: View {
    @AppStorage(AppSettings.soundKey) private var soundOn = true
    @AppStorage(AppSettings.ambienceVolumeKey) private var ambienceVolume = AppSettings.defaultAmbienceVolume
    @AppStorage(AppSettings.effectsVolumeKey) private var effectsVolume = AppSettings.defaultEffectsVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("Som da floresta", isOn: $soundOn)
                .tint(Elo.leaf)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Volume da floresta")
                    Spacer(minLength: 8)
                    Text(ambienceVolume, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(Elo.cream.opacity(0.75))
                }
                .font(.subheadline)
                .accessibilityHidden(true)

                Slider(value: $ambienceVolume, in: 0...1, step: 0.05) {
                    Text("Volume da floresta")
                } minimumValueLabel: {
                    Image(systemName: "speaker.fill").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
                }
                .tint(Elo.leaf)
            }
            .disabled(!soundOn)
            .opacity(soundOn ? 1 : 0.5)

            // efeitos: sons dos toques, das folhas e dos sininhos
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Volume dos efeitos")
                    Spacer(minLength: 8)
                    Text(effectsVolume, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(Elo.cream.opacity(0.75))
                }
                .font(.subheadline)
                .accessibilityHidden(true)

                Slider(value: $effectsVolume, in: 0...1, step: 0.05) {
                    Text("Volume dos efeitos")
                } minimumValueLabel: {
                    Image(systemName: "speaker.fill").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
                }
                .tint(Elo.leaf)
            }
            .disabled(!soundOn)
            .opacity(soundOn ? 1 : 0.5)
        }
        .foregroundStyle(Elo.cream)
    }
}
#endif
