#if DEBUG
import CoreLocation
import Foundation
import Observation
import WeatherKit

nonisolated struct ForestWeather: Equatable {
    enum Precipitation {
        case none, rain, snow, hail
    }

    struct Attribution: Equatable {
        let markURL: URL
        let legalURL: URL
    }

    let attribution: Attribution?
    /// Quem forneceu os dados (para o crédito na tela).
    let source: String
    let condition: String
    let windKmh: Double
    let gustKmh: Double
    let cloud: Double
    let precipitation: Precipitation
    let intensity: Double
    let thunder: Bool
    let fog: Bool
    let fetchedAt: Date

    /// Nuvens para o céu e a luz: chuva e neblina sempre fecham o tempo, mesmo que a fonte diga pouco.
    var effectiveCloud: Double {
        var c = cloud
        if precipitation != .none { c = max(c, 0.72 + 0.2 * intensity) }
        if thunder { c = max(c, 0.92) }
        if fog { c = max(c, 0.8) }
        return min(1, c)
    }

    /// Ícone do momento: o sol só aparece com céu aberto; com chuva, neblina ou nuvens mostra o tempo de verdade.
    func symbol(for phase: ForestLight.Phase) -> String {
        let night = phase == .night
        if thunder { return "cloud.bolt.rain.fill" }
        if precipitation == .snow { return "cloud.snow.fill" }
        if precipitation != .none { return night ? "cloud.moon.rain.fill" : "cloud.rain.fill" }
        if fog { return "cloud.fog.fill" }
        if effectiveCloud >= 0.7 { return "cloud.fill" }
        if effectiveCloud >= 0.35 { return night ? "cloud.moon.fill" : "cloud.sun.fill" }
        return phase.icon
    }

    var windStrength: Double {
        min(3, max(0.12, (0.75 * windKmh + 0.25 * gustKmh) / 16))
    }

    /// Tenta o WeatherKit (Apple); se falhar (sem conta/capacidade, sem rede), usa a Open-Meteo.
    static func fetch(for place: ForestPlace) async throws -> Self {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "-rmWeather"), i + 1 < CommandLine.arguments.count {
            let k = CommandLine.arguments[i + 1]
            let rain = k == "rain" || k == "thunder"
            return Self(attribution: nil, source: "teste", condition: k, windKmh: 14, gustKmh: 22, cloud: 0.4,
                        precipitation: rain ? .rain : (k == "snow" ? .snow : .none), intensity: 0.8,
                        thunder: k == "thunder", fog: k == "fog", fetchedAt: Date())
        }
        #endif
        do {
            return try await fetchWeatherKit(for: place)
        } catch {
            return try await fetchOpenMeteo(for: place)
        }
    }

    private static func fetchWeatherKit(for place: ForestPlace) async throws -> Self {
        let location = CLLocation(latitude: place.latitude, longitude: place.longitude)
        let service = WeatherService.shared
        async let conditions = service.weather(for: location, including: .current)
        async let attribution = service.attribution
        let (current, credit) = try await (conditions, attribution)

        let speed = current.wind.speed.converted(to: .kilometersPerHour).value
        let gust = current.wind.gust?.converted(to: .kilometersPerHour).value ?? speed
        let millimetersPerHour = current.precipitationIntensity.converted(to: .kilometersPerHour).value * 1_000_000
        let (precipitation, condition) = describe(current.condition, precipitating: millimetersPerHour > 0)
        let thunder: Bool = {
            switch current.condition {
            case .isolatedThunderstorms, .scatteredThunderstorms, .thunderstorms, .strongStorms: true
            default: false
            }
        }()
        let fog = current.condition == .foggy || current.condition == .haze
        return Self(attribution: Attribution(markURL: credit.combinedMarkDarkURL, legalURL: credit.legalPageURL),
                    source: "Apple Weather",
                    condition: condition, windKmh: speed, gustKmh: gust, cloud: current.cloudCover,
                    precipitation: precipitation, intensity: min(1, 0.35 + millimetersPerHour / 12),
                    thunder: thunder, fog: fog, fetchedAt: Date())
    }

    // MARK: Open-Meteo (sem chave; crédito obrigatório)

    private struct OpenMeteoReply: Decodable {
        struct Current: Decodable {
            let weather_code: Int
            let wind_speed_10m: Double
            let wind_gusts_10m: Double?
            let cloud_cover: Double?
            let precipitation: Double?
        }
        let current: Current
    }

    private static func fetchOpenMeteo(for place: ForestPlace) async throws -> Self {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "weather_code,wind_speed_10m,wind_gusts_10m,cloud_cover,precipitation"),
            URLQueryItem(name: "wind_speed_unit", value: "kmh"),
        ]
        var request = URLRequest(url: c.url!)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let cur = try JSONDecoder().decode(OpenMeteoReply.self, from: data).current
        let code = cur.weather_code
        let mm = cur.precipitation ?? 0
        let (precip, text): (Precipitation, String) = {
            switch code {
            case 0, 1: return (.none, "Céu limpo")
            case 2: return (.none, "Parcialmente nublado")
            case 3: return (.none, "Nublado")
            case 45, 48: return (.none, "Neblina")
            case 51, 53, 55, 56, 57: return (.rain, "Garoa")
            case 61, 63, 80, 81: return (.rain, "Chuva")
            case 65, 82: return (.rain, "Chuva forte")
            case 66, 67: return (.rain, "Chuva congelante")
            case 71, 73, 75, 77, 85, 86: return (.snow, "Neve")
            case 95: return (.rain, "Trovoada")
            case 96, 99: return (.hail, "Trovoada com granizo")
            default: return (mm > 0 ? .rain : .none, "Tempo variável")
            }
        }()
        let heavy = [65, 82, 75, 86, 99].contains(code)
        let base: Double = heavy ? 0.9 : (precip == .none ? 0 : 0.35 + min(0.5, mm / 8))
        return Self(attribution: nil, source: "Open-Meteo",
                    condition: text, windKmh: cur.wind_speed_10m, gustKmh: cur.wind_gusts_10m ?? cur.wind_speed_10m,
                    cloud: (cur.cloud_cover ?? (code >= 3 ? 80 : 20)) / 100,
                    precipitation: precip, intensity: min(1, base),
                    thunder: code >= 95, fog: code == 45 || code == 48, fetchedAt: Date())
    }

    static func describe(_ condition: WeatherCondition, precipitating: Bool) -> (Precipitation, String) {
        switch condition {
        case .hail: (.hail, "Granizo")
        case .snow, .heavySnow, .flurries, .sunFlurries, .blowingSnow, .blizzard:
            (.snow, "Neve")
        case .sleet, .wintryMix: (.snow, "Precipitação mista")
        case .drizzle, .freezingDrizzle: (.rain, "Garoa")
        case .rain, .sunShowers: (.rain, "Chuva")
        case .heavyRain: (.rain, "Chuva forte")
        case .freezingRain: (.rain, "Chuva congelante")
        case .isolatedThunderstorms, .scatteredThunderstorms, .thunderstorms, .strongStorms:
            (precipitating ? .rain : .none, "Trovoada")
        case .tropicalStorm: (precipitating ? .rain : .none, "Tempestade tropical")
        case .hurricane: (precipitating ? .rain : .none, "Furacão")
        case .clear, .mostlyClear: (.none, "Céu limpo")
        case .partlyCloudy: (.none, "Parcialmente nublado")
        case .mostlyCloudy: (.none, "Predominantemente nublado")
        case .cloudy: (.none, "Nublado")
        case .foggy, .haze: (.none, "Neblina")
        case .breezy, .windy: (.none, "Ventando")
        case .blowingDust: (.none, "Poeira")
        case .smoky: (.none, "Fumaça")
        case .frigid: (.none, "Frio intenso")
        case .hot: (.none, "Calor intenso")
        @unknown default: (precipitating ? .rain : .none, "Tempo variável")
        }
    }
}

@Observable
@MainActor
final class ForestLocation: NSObject, @MainActor CLLocationManagerDelegate {
    private(set) var place = ForestPlace.rioDeJaneiro
    private(set) var message: String?
    /// Nome da cidade mostrado na floresta ("Rio de Janeiro, RJ" por padrão).
    private(set) var placeName = "Rio de Janeiro, RJ"
    private let geocoder = CLGeocoder()
    private let manager = CLLocationManager()
    private var enabled = false

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.delegate = self
    }

    func update(useLocation: Bool) {
        enabled = useLocation
        guard enabled else {
            manager.stopUpdatingLocation()
            place = .rioDeJaneiro
            placeName = "Rio de Janeiro, RJ"
            message = nil
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        default:
            place = .rioDeJaneiro
            message = "Ative a localização para este app nos Ajustes do iPhone."
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if enabled { update(useLocation: true) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard enabled, let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        // Precisão de cerca de um quilômetro para a consulta do tempo.
        let coordinate = location.coordinate
        place = ForestPlace(latitude: (coordinate.latitude * 100).rounded() / 100,
                            longitude: (coordinate.longitude * 100).rounded() / 100, isLocal: true)
        message = nil
        // nome da cidade (só o nome: a consulta usa a posição já arredondada)
        geocoder.cancelGeocode()
        geocoder.reverseGeocodeLocation(CLLocation(latitude: place.latitude, longitude: place.longitude)) { [weak self] marks, _ in
            Task { @MainActor in
                guard let self, let m = marks?.first else { return }
                let city = m.locality ?? m.subAdministrativeArea ?? m.administrativeArea ?? ""
                let uf = m.administrativeArea ?? ""
                if !city.isEmpty { self.placeName = uf.isEmpty || uf == city ? city : "\(city), \(uf)" }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if enabled { message = "Localização indisponível. O app tentará de novo ao voltar à floresta." }
    }
}
#endif
