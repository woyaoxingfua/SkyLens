#if DEBUG
import Foundation

enum WeatherFixture {
    /// 全场景天气注入预设（仅 DEBUG 启动参数 `-fixtureWeather` 生效）。
    enum FixtureWeather: String {
        case sunny, sunset, snow, storm, haze, night
    }

    /// 全场景地貌注入预设（仅 DEBUG 启动参数 `-fixtureSite` 生效）。
    enum FixtureSite: String {
        case plain, riverCity, mountain
    }

    static let isHome = ProcessInfo.processInfo.arguments.contains("-homePreview")
    static let showSources = ProcessInfo.processInfo.arguments.contains("-referencePreview")

    private static func argumentValue(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static var weatherPreset: FixtureWeather? {
        argumentValue(after: "-fixtureWeather").flatMap(FixtureWeather.init(rawValue:))
    }

    static var sitePreset: FixtureSite? {
        argumentValue(after: "-fixtureSite").flatMap(FixtureSite.init(rawValue:))
    }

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

    static let location: LocationInfo = {
        switch sitePreset {
        case .riverCity:
            return LocationInfo(name: "武汉江滩", latitude: 30.584, longitude: 114.298, isFallback: false)
        case .mountain:
            return LocationInfo(name: "华山", latitude: 34.490, longitude: 110.088, isFallback: false)
        case .plain, .none:
            return LocationInfo(name: "平原预览", latitude: 34.75, longitude: 113.62, isFallback: false)
        }
    }()

    static let terrain: TerrainProfile = {
        switch sitePreset {
        case .riverCity:
            return TerrainProfileEngine.profile(elevation: 23,
                                                localRelief: 45,
                                                isCoastal: false,
                                                hasSignificantRiver: true,
                                                latitude: 30.584,
                                                longitude: 114.298,
                                                cityName: "武汉")
        case .mountain:
            let ridge = TerrainProfileEngine.ridgeProfile(type: .mountainCity,
                                                          relief: 900,
                                                          latitude: 34.490,
                                                          longitude: 110.088)
            return TerrainProfile(type: .mountainCity,
                                  ridgeProfile: ridge,
                                  elevationMeters: 1650,
                                  tagText: "山城 · 1650m",
                                  localRelief: 900,
                                  isCoastal: false)
        case .plain, .none:
            return TerrainProfile(type: .urbanPlain, ridgeProfile: [], elevationMeters: 87,
                                  tagText: "平原", localRelief: 12)
        }
    }()

    /// `haze` 场景下注入高污染空气质量 mock，其余预设保持 nil（不影响既有测试夹具）。
    static var airQuality: AirQuality? {
        guard weatherPreset == .haze else { return nil }
        let start = snapshot.fetchedAt
        let hourly = (0..<24).map { index in
            let wave = Int((sin(Double(index) * 0.35) * 28).rounded())
            let aqi = max(185, min(285, 245 + wave))
            return AqiHourlyPoint(time: start.addingTimeInterval(Double(index) * 3600),
                                  usAqi: aqi,
                                  pm25: 195 + Double(wave) * 0.9,
                                  pm10: 268 + Double(wave) * 1.1,
                                  carbonMonoxide: 1820,
                                  nitrogenDioxide: 78.5,
                                  sulphurDioxide: 32.0,
                                  ozone: 112.0)
        }
        return AirQuality(usAqi: 245,
                          europeanAqi: 138,
                          pm25: 195.4,
                          pm10: 268.0,
                          carbonMonoxide: 1820.0,
                          nitrogenDioxide: 78.5,
                          sulphurDioxide: 32.0,
                          ozone: 112.0,
                          hourly: hourly)
    }

    static let snapshot: WeatherSnapshot = buildSnapshot()

    private static func buildSnapshot() -> WeatherSnapshot {
        let targetLocation: LocationInfo = location
        let targetElevation: Double? = terrain.elevationMeters.map(Double.init)

        guard let preset = weatherPreset else {
            return buildLegacySnapshot(location: targetLocation, elevation: sitePreset == nil ? nil : targetElevation)
        }
        return buildPresetSnapshot(preset: preset, location: targetLocation, elevation: targetElevation)
    }

    private static func buildLegacySnapshot(location targetLocation: LocationInfo, elevation: Double?) -> WeatherSnapshot {
        // 保留原有默认 / -rainPreview 行为，保证既有回归与 UI 测试完全一致。
        let rainy = ProcessInfo.processInfo.arguments.contains("-rainPreview")
        let start = Date(timeIntervalSince1970: rainy ? 1780318800 : 1780300800)
        var hourly: [HourlyPoint] = []
        var daily: [DailyForecast] = []
        for i in 0..<48 {
            let t = start.addingTimeInterval(Double(i) * 3600)
            hourly.append(HourlyPoint(time: t, temperature: 22 + cos(Double(i) * 0.26) * 4,
                                      weatherCode: rainy && i == 3 ? 63 : i % 4,
                                      precipitationProbability: rainy && i == 3 ? 90 : Double(i % 5) * 10,
                                      precipitation: rainy && i == 3 ? 2.5 : nil,
                                      windSpeed: 2, apparentTemperature: 22, windDirection: 15))
        }
        for i in 0..<10 {
            daily.append(DailyForecast(date: start.addingTimeInterval(Double(i) * 86400),
                                       weatherCode: i % 4, tempMax: Double(27 + i % 3), tempMin: 18))
        }
        return WeatherSnapshot(location: targetLocation, temperature: 23, apparentTemperature: 22,
                               weatherCode: 1, windSpeed: 2, windDirection: 15, humidity: 46, isDay: true,
                               hourly: hourly, dailyHigh: 27, dailyLow: 18, daily: daily, cloudCover: 18,
                               fetchedAt: start, elevation: elevation)
    }

    private static func buildPresetSnapshot(preset: FixtureWeather,
                                            location targetLocation: LocationInfo,
                                            elevation targetElevation: Double?) -> WeatherSnapshot {

        let start: Date
        let sunrise: Date?
        let sunset: Date?
        let temperature: Double
        let apparent: Double
        let weatherCode: Int
        let windSpeed: Double
        let windGusts: Double?
        let windDirection: Double
        let humidity: Int
        let cloudCover: Double
        let visibility: Double
        let precipitation: Double
        let rain: Double
        let showers: Double
        let snowfall: Double
        let uvIndex: Double
        let dailyHigh: Double
        let dailyLow: Double
        let pressureMSL: Double
        let dewPoint: Double
        let dailyCodes: [Int]

        switch preset {
        case .sunny:
            // 2026-06-01 13:00 +08:00，正午晴空
            start = Date(timeIntervalSince1970: 1780290000)
            sunrise = Date(timeIntervalSince1970: 1780262400)
            sunset = Date(timeIntervalSince1970: 1780313280)
            temperature = 28; apparent = 28; weatherCode = 0
            windSpeed = 2.2; windGusts = 4.5; windDirection = 135; humidity = 36
            cloudCover = 6; visibility = 28_000
            precipitation = 0; rain = 0; showers = 0; snowfall = 0; uvIndex = 8
            dailyHigh = 30; dailyLow = 19; pressureMSL = 1018; dewPoint = 11.4
            dailyCodes = [0, 1, 0, 1, 2, 1, 0, 0, 1, 2]
        case .sunset:
            // 2026-10-25 17:45 +08:00，所在地日落窗口（太阳高度角约 0.7°~3.6°）
            start = Date(timeIntervalSince1970: 1792921500)
            sunrise = Date(timeIntervalSince1970: 1792881300)
            sunset = Date(timeIntervalSince1970: 1792921680)
            temperature = 19; apparent = 18; weatherCode = 1
            windSpeed = 2.6; windGusts = 5.2; windDirection = 260; humidity = 48
            cloudCover = 28; visibility = 22_000
            precipitation = 0; rain = 0; showers = 0; snowfall = 0; uvIndex = 1
            dailyHigh = 22; dailyLow = 11; pressureMSL = 1016; dewPoint = 7.8
            dailyCodes = [1, 2, 1, 0, 1, 2, 3, 1, 0, 1]
        case .snow:
            // 2026-12-19 14:00 +08:00，冬季强降雪
            start = Date(timeIntervalSince1970: 1797660000)
            sunrise = Date(timeIntervalSince1970: 1797636900)
            sunset = Date(timeIntervalSince1970: 1797671700)
            temperature = -3; apparent = -8; weatherCode = 75
            windSpeed = 5.4; windGusts = 10.2; windDirection = 350; humidity = 86
            cloudCover = 92; visibility = 1_800
            precipitation = 2.8; rain = 0; showers = 0; snowfall = 2.8; uvIndex = 0.5
            dailyHigh = -1; dailyLow = -7; pressureMSL = 1024; dewPoint = -4.9
            dailyCodes = [75, 73, 71, 2, 1, 0, 71, 73, 2, 1]
        case .storm:
            // 2026-06-01 16:00 +08:00，强雷暴阵风
            start = Date(timeIntervalSince1970: 1780300800)
            sunrise = Date(timeIntervalSince1970: 1780262400)
            sunset = Date(timeIntervalSince1970: 1780313280)
            temperature = 21; apparent = 22; weatherCode = 95
            windSpeed = 12.8; windGusts = 21.5; windDirection = 210; humidity = 92
            cloudCover = 96; visibility = 2_500
            precipitation = 11.2; rain = 11.2; showers = 6.4; snowfall = 0; uvIndex = 1
            dailyHigh = 26; dailyLow = 18; pressureMSL = 998; dewPoint = 19.6
            dailyCodes = [95, 63, 61, 3, 2, 1, 80, 61, 2, 1]
        case .haze:
            // 2026-06-01 15:00 +08:00，雾霾低能见度
            start = Date(timeIntervalSince1970: 1780297200)
            sunrise = Date(timeIntervalSince1970: 1780262400)
            sunset = Date(timeIntervalSince1970: 1780313280)
            temperature = 25; apparent = 27; weatherCode = 45
            windSpeed = 1.2; windGusts = 2.8; windDirection = 110; humidity = 72
            cloudCover = 46; visibility = 1_200
            precipitation = 0; rain = 0; showers = 0; snowfall = 0; uvIndex = 3
            dailyHigh = 28; dailyLow = 19; pressureMSL = 1009; dewPoint = 19.5
            dailyCodes = [45, 45, 3, 2, 1, 45, 3, 2, 1, 1]
        case .night:
            // 2026-06-01 21:30 +08:00，晴朗城市夜景
            start = Date(timeIntervalSince1970: 1780320600)
            sunrise = Date(timeIntervalSince1970: 1780262400)
            sunset = Date(timeIntervalSince1970: 1780313280)
            temperature = 21; apparent = 21; weatherCode = 1
            windSpeed = 2.0; windGusts = 3.8; windDirection = 135; humidity = 62
            cloudCover = 18; visibility = 22_000
            precipitation = 0; rain = 0; showers = 0; snowfall = 0; uvIndex = 0
            dailyHigh = 27; dailyLow = 18; pressureMSL = 1015; dewPoint = 13.4
            dailyCodes = [1, 0, 1, 2, 1, 0, 1, 1, 2, 0]
        }

        var hourly: [HourlyPoint] = []
        hourly.reserveCapacity(48)
        for i in 0..<48 {
            let t = start.addingTimeInterval(Double(i) * 3600)
            let hourTemp = temperature + cos(Double(i) * 0.26) * 2.5
            let hourProb: Double
            let hourPrecip: Double
            let hourCode: Int
            let hourCloud: Double
            switch preset {
            case .sunny:
                hourCode = i % 5 == 0 ? 1 : 0
                hourProb = Double((i % 3) * 5)
                hourPrecip = 0
                hourCloud = min(20, cloudCover + Double(i % 4) * 3)
            case .sunset:
                hourCode = i < 3 ? 1 : 2
                hourProb = Double(5 + (i % 3) * 5)
                hourPrecip = 0
                hourCloud = min(45, cloudCover + Double(i % 4) * 4)
            case .snow:
                hourCode = i % 3 == 0 ? 75 : (i % 2 == 0 ? 73 : 71)
                hourProb = Double(80 + (i % 4) * 5)
                hourPrecip = max(0.8, snowfall - Double(i % 5) * 0.35)
                hourCloud = max(84, cloudCover - Double(i % 3) * 2)
            case .storm:
                hourCode = i < 4 ? 95 : (i % 3 == 0 ? 96 : 63)
                hourProb = Double(min(100, 85 + (i % 4) * 5))
                hourPrecip = max(1.8, precipitation - Double(i % 6) * 1.4)
                hourCloud = max(88, cloudCover - Double(i % 3) * 2)
            case .haze:
                hourCode = i % 4 == 0 ? 48 : 45
                hourProb = Double(5 + (i % 3) * 5)
                hourPrecip = 0
                hourCloud = min(60, cloudCover + Double(i % 4) * 3)
            case .night:
                hourCode = i % 4 == 0 ? 1 : 0
                hourProb = Double((i % 3) * 5)
                hourPrecip = 0
                hourCloud = min(30, cloudCover + Double(i % 4) * 3)
            }
            hourly.append(HourlyPoint(time: t,
                                      temperature: hourTemp,
                                      weatherCode: hourCode,
                                      precipitationProbability: hourProb,
                                      precipitation: hourPrecip,
                                      windSpeed: windSpeed,
                                      windGusts: windGusts,
                                      apparentTemperature: apparent,
                                      windDirection: windDirection,
                                      uvIndex: uvIndex,
                                      visibility: visibility,
                                      humidity: humidity,
                                      dewPoint: dewPoint,
                                      cloudCover: hourCloud,
                                      pressureMSL: pressureMSL))
        }

        var daily: [DailyForecast] = []
        daily.reserveCapacity(10)
        for i in 0..<10 {
            let maxT: Double = dailyHigh + Double(i % 3 - 1)
            let minT: Double = dailyLow + Double(i % 2)
            daily.append(DailyForecast(date: start.addingTimeInterval(Double(i) * 86400),
                                       weatherCode: dailyCodes[i % dailyCodes.count],
                                       tempMax: maxT,
                                       tempMin: minT))
        }

        return WeatherSnapshot(location: targetLocation,
                               temperature: temperature,
                               apparentTemperature: apparent,
                               weatherCode: weatherCode,
                               windSpeed: windSpeed,
                               windDirection: windDirection,
                               humidity: humidity,
                               isDay: preset != .night,
                               hourly: hourly,
                               dailyHigh: dailyHigh,
                               dailyLow: dailyLow,
                               daily: daily,
                               pressureMSL: pressureMSL,
                               sunrise: sunrise,
                               sunset: sunset,
                               visibility: visibility,
                               dewPoint: dewPoint,
                               cloudCover: cloudCover,
                               windGusts: windGusts,
                               fetchedAt: start,
                               precipitation: precipitation,
                               rain: rain,
                               showers: showers,
                               snowfall: snowfall,
                               uvIndex: uvIndex,
                               elevation: targetElevation)
    }
}
#endif
