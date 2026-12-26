#if DEBUG
import Foundation

enum WeatherFixture {
    static let isHome = ProcessInfo.processInfo.arguments.contains("-homePreview")
    static let showSources = ProcessInfo.processInfo.arguments.contains("-referencePreview")

    @MainActor static func sourceBundle() -> ResolvedWeatherBundle? {
        let raw = #"{"validTime":"2026-06-01T08:00Z","uvIndex":3,"precipitation":{"amount":{"value":0,"unit":"mm"},"intensity":{"value":0,"unit":"mm/h"},"type":"none"},"temperature":23,"feelsLike":22,"condition":{"code":"102","text":"少云"},"wind":{"scale":2,"speed":{"value":7.2,"unit":"km/h"},"direction":{"degree":15}},"humidity":0.63,"dewPoint":{"value":15.6,"unit":"°C"},"visibility":{"value":18570,"unit":"m"},"pressure":{"value":1013,"unit":"hPa"},"cloudCover":0.18}"#
        guard let response = try? JSONDecoder().decode(QWeatherCurrentDirectResponse.self, from: Data(raw.utf8)),
              let current = QWeatherMapper.mapCurrent(response) else { return nil }
        let data = DomesticWeatherData(sourceID: .qWeather, realtime: DomesticSourceCoordinator.realtime(from: current),
                                       hourly: snapshot.hourly, daily: snapshot.daily, fetchedAt: snapshot.fetchedAt)
        return PrimarySourceRouter.standalone(data, location: snapshot.location, now: snapshot.fetchedAt, timeZone: zone)
    }

    static func reference(for request: ReferenceRequest) -> ReferenceReadings {
        let raw = #"{"current":{"temperature_2m":22.6,"relative_humidity_2m":61,"dew_point_2m":14.6,"wind_gusts_10m":7.4,"wind_speed_10m":2.2,"wind_direction_10m":23,"visibility":18860,"pressure_msl":1012.5,"cloud_cover":19}}"#
        return ReferenceReadings(request: request, patch: try? ReferenceReadings.decode(Data(raw.utf8), now: snapshot.fetchedAt), failure: nil)
    }

    @MainActor static func forecastCard() -> DomesticSourceCoordinator.CardForecast? {
        let daily = #"{"days":[{"forecastStartTime":"2026-05-31T16:00Z","temperatureMin":{"value":18,"unit":"°C"},"temperatureMax":{"value":27,"unit":"°C"},"temperatureAvg":{"value":22.5,"unit":"°C"},"uvIndexMax":7,"daytime":{"condition":{"text":"少云","code":"102"},"humidity":0.48,"cloudCover":0.1,"precipitation":{"amount":{"value":0,"unit":"mm"},"probability":0.1},"windGustMax":{"value":6,"unit":"m/s"}},"nighttime":{"condition":{"text":"小雨","code":"305"},"humidity":0.78,"cloudCover":0.8,"precipitation":{"amount":{"value":3.2,"unit":"mm"},"probability":0.74},"windGustMax":{"value":12,"unit":"m/s"}},"astro":{"sunrise":"2026-05-31T21:12Z","sunset":"2026-06-01T11:28Z","moonPhase":"full-moon","moonrise":"2026-06-01T11:51Z","solarNoon":"2026-06-01T04:20Z"}}]}"#
        let hourly = #"{"hours":[{"forecastTime":"2026-06-01T09:00Z","temperature":{"value":22,"unit":"°C"},"feelsLike":{"value":23,"unit":"°C"},"condition":{"text":"多云","code":"101"},"humidity":0.63,"dewPoint":{"value":15,"unit":"°C"},"pressure":{"value":1011,"unit":"hPa"},"windGust":{"value":9,"unit":"m/s"},"cloudCover":0.33,"visibility":{"value":16470,"unit":"m"},"precipitation":{"amount":{"value":0.5,"unit":"mm"},"intensity":{"value":0.5,"unit":"mm/h"},"type":"rain","probability":0.2}}]}"#
        guard let days = try? JSONDecoder().decode(QWeatherDailyResponse.self, from: Data(daily.utf8)),
              let hours = try? JSONDecoder().decode(QWeatherHourlyResponse.self, from: Data(hourly.utf8)) else { return nil }
        return .init(latitude: 34.75, longitude: 113.62, revision: 0, fetchedAt: snapshot.fetchedAt,
                     daily: QWeatherMapper.map(days), hourly: QWeatherMapper.mapHourly(hours))
    }

    static let zone = TimeZone(identifier: "Asia/Shanghai") ?? .current
    static let terrain = TerrainProfile(type: .urbanPlain, ridgeProfile: [], elevationMeters: 87,
                                        tagText: "平原", localRelief: 12)
    static let snapshot: WeatherSnapshot = {
        let start = Date(timeIntervalSince1970: 1780300800)
        let location = LocationInfo(name: "平原预览", latitude: 34.75, longitude: 113.62, isFallback: false)
        var hourly: [HourlyPoint] = []
        var daily: [DailyForecast] = []
        for i in 0..<48 {
            let t = start.addingTimeInterval(Double(i) * 3600)
            hourly.append(HourlyPoint(time: t, temperature: 22 + cos(Double(i) * 0.26) * 4,
                                      weatherCode: i % 4, precipitationProbability: Double(i % 5) * 10,
                                      windSpeed: 2, apparentTemperature: 22, windDirection: 15))
        }
        for i in 0..<10 {
            daily.append(DailyForecast(date: start.addingTimeInterval(Double(i) * 86400),
                                       weatherCode: i % 4, tempMax: Double(27 + i % 3), tempMin: 18))
        }
        return WeatherSnapshot(location: location, temperature: 23, apparentTemperature: 22,
                               weatherCode: 1, windSpeed: 2, windDirection: 15, humidity: 46, isDay: true,
                               hourly: hourly, dailyHigh: 27, dailyLow: 18, daily: daily, cloudCover: 18,
                               fetchedAt: start)
    }()
}
#endif
