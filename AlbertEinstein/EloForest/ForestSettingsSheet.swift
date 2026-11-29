#if DEBUG
import SwiftUI

/// Ajustes da floresta, como no Elo: aparência, tempo, tela, som, sopro e movimento.
struct ForestSettingsSheet: View {
    var locationMessage: String?

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.useLocalWeatherKey) private var useLocalWeather = false
    @AppStorage(AppSettings.appearanceKey) private var appearance = "clock"
    @AppStorage(AppSettings.weatherEffectsKey) private var weatherEffects = false
    @AppStorage(AppSettings.soundKey) private var soundOn = true
    @AppStorage(AppSettings.ambienceVolumeKey) private var ambienceVolume = AppSettings.defaultAmbienceVolume
    @AppStorage(AppSettings.effectsVolumeKey) private var effectsVolume = AppSettings.defaultEffectsVolume
    @AppStorage(AppSettings.motionReactiveKey) private var motionReactive = true
    @AppStorage("micSensitivity") private var mic: Double = 1
    @AppStorage("motionSensitivity") private var motion: Double = 1
    @State private var brightness = ScreenBrightness.value

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Aparência", selection: $appearance) {
                        Label("Hora", systemImage: "clock.fill").tag("clock")
                        Label("Sistema", systemImage: "circle.lefthalf.filled").tag("system")
                        Label("Claro", systemImage: "sun.max.fill").tag("light")
                        Label("Noite", systemImage: "moon.stars.fill").tag("night")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Aparência")
                } footer: {
                    Text("Hora segue o nascer e o pôr do sol da floresta. Sistema acompanha a aparência do iPhone.")
                }

                Section {
                    Toggle("Efeitos do clima", isOn: $weatherEffects)
                } header: {
                    Text("Clima")
                } footer: {
                    Label("Chuva, neve, raios, nuvens e vento do tempo de verdade. Ligado, o app gasta mais bateria.",
                          systemImage: "battery.25percent")
                }

                Section {
                    Toggle("Usar localização do iPhone", isOn: $useLocalWeather)
                    if let locationMessage { Text(locationMessage).font(.footnote).foregroundStyle(.secondary) }
                    if weatherEffects {
                        Link("Apple Weather", destination: URL(string: "https://weatherkit.apple.com/legal-attribution.html")!)
                        Link("Open-Meteo.com (CC BY 4.0)", destination: URL(string: "https://open-meteo.com/")!)
                    }
                } header: {
                    Text("Localização")
                } footer: {
                    Text("Com a localização ligada, a floresta acompanha o sol e, com os efeitos do clima, o tempo da sua região. Desligada, usa o Rio de Janeiro.")
                }

                Section("Tela") {
                    slider($brightness, in: 0...1, label: "Brilho", low: "sun.min", high: "sun.max.fill")
                }

                Section("Som") { ForestSoundControls() }

                Section {
                    slider($mic, in: AppSettings.sensitivityRange, label: "Sopro", low: "wind", high: "wind")
                } header: {
                    Text("Microfone")
                } footer: {
                    Text("Quanto mais alto, mais forte o sopro empurra as partículas da rede.")
                }

                Section {
                    Toggle("Reagir ao movimento", isOn: $motionReactive)
                    slider($motion, in: AppSettings.sensitivityRange, label: "Mexer o celular",
                           low: "iphone", high: "iphone.radiowaves.left.and.right")
                        .disabled(!motionReactive)
                } header: {
                    Text("Movimento")
                }

                Button("Restaurar padrão", role: .destructive) {
                    appearance = "clock"
                    useLocalWeather = false
                    weatherEffects = false
                    soundOn = true
                    ambienceVolume = AppSettings.defaultAmbienceVolume
                    effectsVolume = AppSettings.defaultEffectsVolume
                    motionReactive = true
                    mic = 1
                    motion = 1
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .presentationBackground(Elo.panel)
        .tint(Elo.leaf)
        .preferredColorScheme(.dark)
        .onAppear { brightness = ScreenBrightness.value }
        .onChange(of: brightness) { _, value in ScreenBrightness.value = value }
    }

    private func slider(_ value: Binding<Double>, in range: ClosedRange<Double>, label: String,
                        low: String, high: String) -> some View {
        Slider(value: value, in: range) {
            Text(label)
        } minimumValueLabel: {
            Image(systemName: low).accessibilityHidden(true)
        } maximumValueLabel: {
            Image(systemName: high).accessibilityHidden(true)
        }
    }
}
#endif
