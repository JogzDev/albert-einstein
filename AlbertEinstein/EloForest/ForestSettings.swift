#if DEBUG
import SwiftUI

/// Ajustes do Elo, guardados no UserDefaults. Os valores são multiplicadores: 1 = padrão.
nonisolated enum AppSettings {
    static let micSensitivityKey = "micSensitivity"
    static let motionSensitivityKey = "motionSensitivity"
    /// "clock", "system" (acompanha o iPhone), "light" ou "night".
    static let appearanceKey = "appearance"
    static let useLocalWeatherKey = "useLocalWeather"
    /// Chuva, neve, raios, nuvens e vento do tempo de verdade. Desligado de fábrica: gasta bateria.
    static let weatherEffectsKey = "weatherEffects"
    static let soundKey = "soundOn"
    static let ambienceVolumeKey = "ambienceVolume"
    static let defaultAmbienceVolume = 1.0
    static let effectsVolumeKey = "effectsVolume"
    static let defaultEffectsVolume = 1.0
    static let motionReactiveKey = "motionReactive"
    static let sensitivityRange: ClosedRange<Double> = 0.25...3.0

    static var micSensitivity: Float { value(micSensitivityKey) }
    static var motionSensitivity: Float { value(motionSensitivityKey) }
    /// A rede reage ao celular sendo mexido (brilho e agitação)?
    static var motionReactive: Bool {
        UserDefaults.standard.object(forKey: motionReactiveKey) as? Bool ?? true
    }

    private static func value(_ key: String) -> Float {
        let stored = UserDefaults.standard.object(forKey: key) as? Double ?? 1
        return Float(min(max(stored, sensitivityRange.lowerBound), sensitivityRange.upperBound))
    }
}

/// Brilho da tela do iPhone (o mesmo da Central de Controle).
enum ScreenBrightness {
    @MainActor private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
    }
    @MainActor static var value: Double {
        get { Double(screen?.brightness ?? 0.5) }
        set { screen?.brightness = CGFloat(min(max(newValue, 0), 1)) }
    }
}

extension Color {
    var hexValue: UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return (c(r) << 16) | (c(g) << 8) | c(b)
    }
}
#endif
