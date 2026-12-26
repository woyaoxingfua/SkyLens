import Foundation

enum LocalProduct: String, CaseIterable, Identifiable, Sendable {
    case rain = "两小时降水"
    case alert = "气象预警"
    case life = "三天生活指数"
    case air = "实时空气质量"
    case hours = "24 小时空气预报"
    case days = "三天空气预报"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .rain: "cloud.rain"
        case .alert: "exclamationmark.triangle"
        case .life: "figure.walk"
        case .air: "aqi.medium"
        case .hours: "clock"
        case .days: "calendar"
        }
    }
    var ttl: TimeInterval {
        switch self {
        case .alert: 60
        case .rain: 300
        case .air: 900
        default: 3600
        }
    }
    func url(host: String, lat: Double, lon: Double) throws -> URL {
        guard lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180,
              let base = QWeatherEndpoint.currentURL(apiHost: host, latitude: lat, longitude: lon),
              var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw WeatherError.badURL }
        let x = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), lon)
        let y = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), lat)
        c.queryItems = [URLQueryItem(name: "lang", value: "zh")]
        switch self {
        case .rain, .life:
            c.path = self == .rain ? "/v7/minutely/5m" : "/v7/indices/3d"
            c.queryItems?.append(URLQueryItem(name: "location", value: x + "," + y))
            if self == .life { c.queryItems?.append(URLQueryItem(name: "type", value: "0")) }
        case .alert: c.path = "/weatheralert/v1/current/\(y)/\(x)"
        default:
            let period = self == .air ? "current" : self == .hours ? "hourly" : "daily"
            c.path = "/airquality/v1/\(period)/\(y)/\(x)"
        }
        guard let url = c.url else { throw WeatherError.badURL }
        return url
    }
}

