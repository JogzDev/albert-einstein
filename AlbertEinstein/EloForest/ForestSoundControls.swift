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

            ForestSlider(title: "Volume da floresta", value: $ambienceVolume, range: 0...1, step: 0.05,
                         low: "speaker.fill", high: "speaker.wave.3.fill")
            .disabled(!soundOn)
            .opacity(soundOn ? 1 : 0.5)

            // efeitos: sons dos toques, das folhas e dos sininhos
            ForestSlider(title: "Volume dos efeitos", value: $effectsVolume, range: 0...1, step: 0.05,
                         low: "speaker.fill", high: "speaker.wave.3.fill")
            .disabled(!soundOn)
            .opacity(soundOn ? 1 : 0.5)
        }
        .foregroundStyle(Elo.cream)
    }
}
#endif
