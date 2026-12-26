import Foundation

/// A separate current-only request. Failure never invalidates the primary forecast.
struct ReferenceRequest: Equatable {
    let latitude: Double
    let longitude: Double
    let primary: SourceID
    let fetchedAt: Date
    let cityID: String

    static func matches(_ snapshot: WeatherSnapshot, city: City) -> Bool {
        let location = snapshot.location
        return location.latitude == city.latitude && location.longitude == city.longitude
            && location.name == city.name
    }

    var url: URL? {
        var components = URLComponents(string: OpenMeteoEndpoint.baseURLString)
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(latitude)),
            URLQueryItem(name: "longitude", value: String(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,dew_point_2m,visibility,pressure_msl,cloud_cover"),
            URLQueryItem(name: "wind_speed_unit", value: "ms"),
            URLQueryItem(name: "timeformat", value: "unixtime")
        ]
        return components?.url
    }
}

struct ReferenceReadings {
    let request: ReferenceRequest
    let patch: FieldPatch?
    let failure: String?

    static func load(_ request: ReferenceRequest, session: URLSession = .shared) async -> Self {
        do {
            guard let url = request.url else { throw WeatherError.badURL }
            let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 9))
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let limited = (response as? HTTPURLResponse)?.statusCode == 429
                return Self(request: request, patch: nil, failure: limited ? "请求频率受限" : "服务暂未响应")
            }
            let patch = try decode(data, now: Date())
            return Self(request: request, patch: patch, failure: patch == nil ? "暂无可对照的实况" : nil)
        } catch {
            let message = error is DecodingError ? "实况格式异常" : "网络连接失败"
            return Self(request: request, patch: nil, failure: message)
        }
    }

    static func decode(_ data: Data, now: Date) throws -> FieldPatch? {
        struct Response: Decodable { let current: [String: Double?] }
        let current = try JSONDecoder().decode(Response.self, from: data).current
        let time = (current["time"] ?? nil).map { Date(timeIntervalSince1970: $0) } ?? now
        guard abs(time.timeIntervalSince(now)) < 5400 else { return nil }
        var result = FieldPatch(sourceID: .openMeteoForecast, capturedAt: time)
        func add(_ key: WeatherFieldKey, _ name: String, _ range: ClosedRange<Double>) {
            guard let value = current[name] ?? nil, range.contains(value) else { return }
            result.set(key, .number(value))
        }
        add(.temperature, "temperature_2m", -100...80)
        add(.humidity, "relative_humidity_2m", 0...100)
        add(.windSpeed, "wind_speed_10m", 0...150)
        add(.windDirection, "wind_direction_10m", 0...360)
        add(.windGust, "wind_gusts_10m", 0...200)
        add(.visibility, "visibility", 0...500000)
        add(.pressure, "pressure_msl", 800...1200)
        add(.dewPoint, "dew_point_2m", -120...80)
        add(.cloudCover, "cloud_cover", 0...100)
        return result.fields.isEmpty ? nil : result
    }

    static func primaryNumber(_ key: WeatherFieldKey, snapshot: WeatherSnapshot) -> Double? {
        switch key {
        case .dewPoint: return snapshot.dewPoint
        case .windGust: return snapshot.windGusts
        case .visibility: return snapshot.visibility
        case .pressure: return snapshot.pressureMSL
        case .cloudCover: return snapshot.cloudCover
        default: return FallbackCrossCheck.primaryValue(key, snapshot: snapshot)
        }
    }

    /// A display copy only. Never overwrite the primary feed or change its attribution.
    static func supplement(_ snapshot: WeatherSnapshot, from patch: FieldPatch?) -> (WeatherSnapshot, [String]) {
        guard let patch, patch.sourceID == .openMeteoForecast else { return (snapshot, []) }
        var copy = snapshot
        var labels: [String] = []
        func fill(_ path: WritableKeyPath<WeatherSnapshot, Double?>, _ key: WeatherFieldKey, _ label: String) {
            guard copy[keyPath: path] == nil, let number = patch.number(key) else { return }
            copy[keyPath: path] = number
            labels.append(label)
        }
        if copy.humidity == nil, let value = patch.number(.humidity), (0...100).contains(value) {
            copy.humidity = Int(value.rounded())
            labels.append("湿度")
        }
        fill(\.dewPoint, .dewPoint, "露点")
        fill(\.windGusts, .windGust, "阵风")
        fill(\.windSpeed, .windSpeed, "风速")
        fill(\.windDirection, .windDirection, "风向")
        fill(\.visibility, .visibility, "能见度")
        fill(\.pressureMSL, .pressure, "气压")
        fill(\.cloudCover, .cloudCover, "云量")
        return (copy, labels)
    }
}
