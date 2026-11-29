#if DEBUG
import Foundation

nonisolated struct ForestPlace: Equatable {
    let latitude: Double
    let longitude: Double
    let isLocal: Bool

    static let saoPaulo = Self(latitude: -23.55, longitude: -46.63, isLocal: false)
    /// Referência padrão da floresta quando a localização não está ligada.
    static let rioDeJaneiro = Self(latitude: -22.91, longitude: -43.17, isLocal: false)
}

nonisolated struct ForestLight: Equatable {
    enum Phase: String {
        case dawn = "Amanhecer", day = "Dia", dusk = "Entardecer", night = "Noite"

        var icon: String {
            switch self {
            case .dawn: "sunrise.fill"
            case .day: "sun.max.fill"
            case .dusk: "sunset.fill"
            case .night: "moon.stars.fill"
            }
        }
    }

    let phase: Phase
    let daylight: Double
    let twilight: Double

    static let day = Self(phase: .day, daylight: 1, twilight: 0)
    static let night = Self(phase: .night, daylight: 0, twilight: 0)

    // Posição solar segundo a aproximação da NOAA, com longitude a leste positiva.
    static func solar(at date: Date, place: ForestPlace) -> Self {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = utc.ordinality(of: .day, in: .year, for: date) ?? 1
        let yearLength = utc.range(of: .day, in: .year, for: date)?.count ?? 365
        let time = date.timeIntervalSince(utc.startOfDay(for: date)) / 60
        let angle = 2 * Double.pi / Double(yearLength) * (Double(day - 1) + (time - 720) / 1440)
        let correction = 229.18 * (0.000075 + 0.001868 * cos(angle) - 0.032077 * sin(angle)
                                   - 0.014615 * cos(2 * angle) - 0.040849 * sin(2 * angle))
        let declination = 0.006918 - 0.399912 * cos(angle) + 0.070257 * sin(angle)
            - 0.006758 * cos(2 * angle) + 0.000907 * sin(2 * angle)
            - 0.002697 * cos(3 * angle) + 0.00148 * sin(3 * angle)
        let solarMinutes = (time + correction + 4 * place.longitude + 1440).truncatingRemainder(dividingBy: 1440)
        let hourAngle = (solarMinutes / 4 - 180) * .pi / 180
        let latitude = place.latitude * .pi / 180
        let height = sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hourAngle)
        let elevation = asin(min(1, max(-1, height))) * 180 / .pi

        if elevation <= -9 { return .night }
        if elevation >= 9 { return .day }
        let progress = (elevation + 9) / 18
        let daylight = progress * progress * (3 - 2 * progress)
        let twilight = sin(.pi * progress)
        return Self(phase: hourAngle < 0 ? .dawn : .dusk, daylight: daylight, twilight: twilight)
    }
}
#endif
