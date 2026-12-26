//
//  DomesticSourceCoordinator.swift
//  ZhishengWeather（主 App target）
//
//  国内高精度源（彩云 / 和风）取数与 Core 领域适配。
//  凭据只在本层从 SourceCredentialStore 读取并注入 Core service；
//  Core 的 PrimarySourceRouter 负责按能力分片融合与自动降级。
//

import Foundation

@MainActor
final class DomesticSourceCoordinator {

    private let store: SourceCredentialStore
    private let qWeather: any QWeatherProviding
    private let health: SourceHealthTracker

    // Preserve the original DTOs for the comparison card, without re-requesting both endpoints.
    struct CardForecast {
        let latitude: Double
        let longitude: Double
        let revision: Int
        let fetchedAt: Date
        let daily: QWeatherDailyForecast
        let hourly: QWeatherHourlyForecast

        func matches(latitude: Double, longitude: Double, revision: Int, now: Date) -> Bool {
            let age = now.timeIntervalSince(fetchedAt)
            return self.latitude == latitude && self.longitude == longitude
                && self.revision == revision && age >= 0 && age < 300
        }
    }
    private(set) var cardForecast: CardForecast?

    init(store: SourceCredentialStore,
         qWeather: (any QWeatherProviding)? = nil,
         health: SourceHealthTracker? = nil) {
        self.store = store
        self.qWeather = qWeather ?? QWeatherCredentialProviding(store: store)
        self.health = health ?? SourceHealthTracker.shared
    }

    /// 当前偏好顺序（彩云若配 > 和风若配 > Open-Meteo；可被用户设置覆盖）。
    var preferredOrder: [SourceID] {
        PrimarySourceRouter.preferredOrder(preference: store.preferredDomesticSource,
                                           caiyunConfigured: store.hasCaiyunToken,
                                           qWeatherConfigured: store.hasCompleteCredentials)
    }

    /// 按国内判定结果抓取已配置的国内源；每个源独立成败，失败交由路由健康追踪处置。
    func fetchResults(region: WeatherRegion,
                      latitude: Double,
                      longitude: Double,
                      now: Date,
                      timeZone: TimeZone) async -> [PrimarySourceFetchResult] {
        guard region == .china else { return [] }
        var results: [PrimarySourceFetchResult] = []
        for id in preferredOrder {
            // 已被手动停用 / 鉴权摘除 / 冷却中的源，在发请求前就跳过，
            // 与路由后的 exclude 判定保持一致，避免明明已退场仍持续打上游。
            if await health.exclusionReason(for: id, now: now) != nil {
                continue
            }
            switch id {
            case .caiyun:
                results.append(await fetchCaiyun(latitude: latitude,
                                                 longitude: longitude,
                                                 now: now,
                                                 timeZone: timeZone))
            case .qWeather:
                results.append(await fetchQWeather(latitude: latitude,
                                                   longitude: longitude,
                                                   now: now,
                                                   timeZone: timeZone))
            default:
                continue
            }
            if case .success(let data) = results.last,
               PrimarySourceRouter.standalone(data, location: LocationInfo(name: "", latitude: latitude,
                                                                          longitude: longitude, isFallback: false),
                                               now: now, timeZone: timeZone) != nil {
                break
            }
        }
        return results
    }

    // MARK: - 彩云

    private func fetchCaiyun(latitude: Double,
                             longitude: Double,
                             now: Date,
                             timeZone: TimeZone) async -> PrimarySourceFetchResult {
        guard let credentials = store.caiyunCredentials() else {
            return .failure(sourceID: .caiyun,
                            error: .dataMissing("未配置彩云 Token"))
        }
        let service = CaiyunService(credentials: credentials)
        do {
            guard let realtime = try await service.fetchRealtime(latitude: latitude,
                                                                 longitude: longitude,
                                                                 now: now) else {
                return .failure(sourceID: .caiyun,
                                error: .dataMissing("彩云实况未返回有效字段"))
            }
            async let minutelyTask = Self.capture {
                try await service.fetchMinutely(latitude: latitude, longitude: longitude, now: now)
            }
            async let hourlyTask = Self.capture {
                try await service.fetchHourly(latitude: latitude, longitude: longitude,
                                              now: now, timeZone: timeZone)
            }
            async let dailyTask = Self.capture {
                try await service.fetchDaily(latitude: latitude, longitude: longitude,
                                             now: now, timeZone: timeZone)
            }
            async let alertsTask = Self.capture {
                try await service.fetchAlerts(latitude: latitude, longitude: longitude, now: now)
            }
            let results = await (minutelyTask, hourlyTask, dailyTask, alertsTask)
            if let failure = Self.firstFailure(results.0, results.1, results.2, results.3) {
                throw failure
            }
            let minutely: [MinutelyPrecipitationPoint]? = Self.value(results.0) ?? nil
            let hourly: [HourlyPoint]? = Self.value(results.1) ?? nil
            let daily: [DailyForecast]? = Self.value(results.2) ?? nil
            let alerts: [OfficialWarningItem]? = Self.value(results.3) ?? nil
            return .success(DomesticWeatherData(
                sourceID: .caiyun,
                realtime: realtime,
                minutely: minutely,
                hourly: hourly,
                daily: daily,
                warnings: alerts,
                attributions: ["彩云天气"],
                fetchedAt: now
            ))
        } catch {
            return .failure(sourceID: .caiyun, error: Self.weatherError(error))
        }
    }

    // MARK: - 和风

    private func fetchQWeather(latitude: Double,
                               longitude: Double,
                               now: Date,
                               timeZone: TimeZone) async -> PrimarySourceFetchResult {
        guard store.hasCompleteCredentials else {
            return .failure(sourceID: .qWeather,
                            error: .dataMissing("未配置和风天气凭据"))
        }
        do {
            let revision = store.revision
            let current = try await qWeather.fetchCurrent(latitude: latitude,
                                                          longitude: longitude)
            let client = qWeather
            async let dailyTask = Self.capture {
                try await client.fetchDaily(latitude: latitude, longitude: longitude, days: 10)
            }
            async let hourlyTask = Self.capture {
                try await client.fetchHourly(latitude: latitude, longitude: longitude, hours: 72)
            }
            let (dailyResult, hourlyResult) = await (dailyTask, hourlyTask)
            if let failure = Self.firstFailure(dailyResult, hourlyResult) {
                throw failure
            }
            let dailyDTO = Self.value(dailyResult)
            let hourlyDTO = Self.value(hourlyResult)
            if let dailyDTO, let hourlyDTO, revision == store.revision, !Task.isCancelled {
                cardForecast = CardForecast(latitude: latitude, longitude: longitude, revision: revision,
                                            fetchedAt: now, daily: dailyDTO, hourly: hourlyDTO)
            }
            let realtime = Self.realtime(from: current)
            let (hourly, daily) = await Self.convert(hourlyDTO, dailyDTO, now: now, timeZone: timeZone)
            return .success(DomesticWeatherData(
                sourceID: .qWeather,
                realtime: realtime,
                minutely: nil,
                hourly: hourly,
                daily: daily,
                warnings: nil,
                attributions: dailyDTO?.attributions ?? hourlyDTO?.attributions ?? [],
                fetchedAt: now
            ))
        } catch {
            return .failure(sourceID: .qWeather, error: Self.weatherError(error))
        }
    }

    nonisolated private static func convert(_ hourlyDTO: QWeatherHourlyForecast?,
                                             _ dailyDTO: QWeatherDailyForecast?, now: Date,
                                             timeZone: TimeZone) async -> ([HourlyPoint]?, [DailyForecast]?) {
            let hourly = hourlyDTO.flatMap {
                Self.hourly(from: $0, now: now, timeZone: timeZone)
            }
            let daily = dailyDTO.flatMap {
                Self.daily(from: $0, now: now, timeZone: timeZone)
            }
            return (hourly, daily)
    }

    // MARK: - 和风领域 → 统一国内数据

    /// 捕获可并行子端点错误（不再用 `try?` 静默吞掉鉴权/限流/网络失败）。
    private static func capture<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async -> Result<T, Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }

    private static func value<T>(_ result: Result<T, Error>) -> T? {
        if case .success(let value) = result { return value }
        return nil
    }

    private static func firstFailure<T, U>(_ a: Result<T, Error>,
                                           _ b: Result<U, Error>) -> Error? {
        if case .failure(let error) = a { return error }
        if case .failure(let error) = b { return error }
        return nil
    }

    private static func firstFailure<T, U, V>(_ a: Result<T, Error>,
                                              _ b: Result<U, Error>,
                                              _ c: Result<V, Error>) -> Error? {
        if let error = firstFailure(a, b) { return error }
        if case .failure(let error) = c { return error }
        return nil
    }

    private static func firstFailure<T, U, V, W>(_ a: Result<T, Error>,
                                                 _ b: Result<U, Error>,
                                                 _ c: Result<V, Error>,
                                                 _ d: Result<W, Error>) -> Error? {
        var errors: [Error] = []
        func append<T>(_ result: Result<T, Error>) {
            if case .failure(let error) = result { errors.append(error) }
        }
        append(a)
        append(b)
        append(c)
        append(d)
        return errors.first(where: isAuthenticationOrRateLimit) ?? errors.first
    }

    private static func isAuthenticationOrRateLimit(_ error: Error) -> Bool {
        guard let weatherError = error as? WeatherError,
              case .badStatus(let status) = weatherError else { return false }
        return status == 401 || status == 403 || status == 429
    }

    static func realtime(from current: QWeatherCurrent) -> DomesticRealtime {
        let humidity: Int? = current.humidityFraction.map { value in
            let percent = value <= 1.0 ? value * 100.0 : value
            return Int(min(max(percent, 0), 100).rounded())
        }
        let cloud: Double? = current.cloudCoverFraction.map { value in
            let percent = value <= 1.0 ? value * 100.0 : value
            return min(max(percent, 0), 100)
        }
        return DomesticRealtime(
            temperature: current.temperature,
            apparentTemperature: current.apparentTemperature,
            weatherCode: current.weatherCode,
            humidity: humidity,
            windSpeed: current.windSpeed,
            windDirection: current.windDirection,
            visibility: current.visibilityMeters,
            pressureMSL: current.pressureHPa,
            aqi: nil,
            isDay: current.isDay,
            precipitation: current.precipitationMM,
            uvIndex: current.uvIndex,
            cloudCover: cloud,
            dewPoint: current.dewPoint,
            windGusts: current.windGusts,
            qWeatherObservation: current.details
        )
    }

    nonisolated static func hourly(from forecast: QWeatherHourlyForecast,
                               now: Date,
                               timeZone: TimeZone) -> [HourlyPoint]? {
        let offset = timeZone.secondsFromGMT(for: now)
        var points: [HourlyPoint] = []
        for hour in forecast.hours {
            guard let rawTime = hour.forecastTime,
                  let time = CaiyunMapper.parseISODate(rawTime, fallbackOffset: offset),
                  let temperature = hour.temperature?.value else { continue }
            let probability: Double? = hour.precipitation?.probability.map { value in
                let percent = value <= 1.0 ? value * 100.0 : value
                return min(max(percent, 0), 100)
            }
            let wind = hour.wind
            let code = QWeatherMapper.wmoCode(fromQWeatherCode: hour.condition?.code) ?? 3
            points.append(HourlyPoint(
                time: time,
                temperature: temperature,
                weatherCode: code,
                precipitationProbability: probability,
                precipitation: hour.precipitation?.amount?.value,
                windSpeed: QWeatherUnits.speed(wind?.speed?.value, wind?.speed?.unit),
                windGusts: QWeatherUnits.speed(hour.windGust?.value, hour.windGust?.unit),
                apparentTemperature: hour.feelsLike?.value,
                windDirection: wind?.direction?.degree,
                uvIndex: hour.uvIndex,
                visibility: QWeatherUnits.visibility(hour.visibility?.value, hour.visibility?.unit),
                humidity: hour.humidityFraction.map { Int(($0 * 100).rounded()) },
                dewPoint: hour.dewPoint?.value,
                cloudCover: hour.cloudCoverFraction.map { $0 * 100 },
                pressureMSL: hour.pressure?.value
            ))
        }
        let sorted = points.sorted { $0.time < $1.time }
        return sorted.isEmpty ? nil : Array(sorted.prefix(72))
    }

    nonisolated static func daily(from forecast: QWeatherDailyForecast,
                              now: Date,
                              timeZone: TimeZone) -> [DailyForecast]? {
        let offset = timeZone.secondsFromGMT(for: now)
        var days: [DailyForecast] = []
        var seen = Set<Date>()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for day in forecast.days {
            guard let rawStart = day.forecastStartTime,
                  let parsed = CaiyunMapper.parseISODate(rawStart, fallbackOffset: offset),
                  let tempMax = day.temperatureMax?.value,
                  let tempMin = day.temperatureMin?.value else { continue }
            let date = calendar.startOfDay(for: parsed)
            guard !seen.contains(date) else { continue }
            seen.insert(date)
            let conditionCode = day.daytime?.condition?.code
                ?? day.nighttime?.condition?.code
            let code = QWeatherMapper.wmoCode(fromQWeatherCode: conditionCode) ?? 3
            let probabilityFraction = [day.daytime, day.nighttime].compactMap { $0?.precipitation?.probability }.max()
            let daytime = day.daytime?.precipitation?.amount?.value
            let nighttime = day.nighttime?.precipitation?.amount?.value
            let total = daytime.flatMap { a in nighttime.map { a + $0 } }
            let probability: Int? = probabilityFraction.map { value in
                let percent = value <= 1.0 ? value * 100.0 : value
                return Int(min(max(percent, 0), 100).rounded())
            }
            days.append(DailyForecast(
                date: date,
                weatherCode: code,
                tempMax: tempMax,
                tempMin: tempMin,
                precipitationProbability: probability,
                sunrise: day.astro?.sunrise.flatMap {
                    CaiyunMapper.parseISODate($0, fallbackOffset: offset)
                },
                sunset: day.astro?.sunset.flatMap {
                    CaiyunMapper.parseISODate($0, fallbackOffset: offset)
                },
                uvIndexMax: day.uvIndexMax,
                precipitationSum: total,
                windSpeedMax: [day.daytime, day.nighttime].compactMap { part in
                    QWeatherUnits.speed(part?.wind?.speed?.value, part?.wind?.speed?.unit)
                }.max(),
                windGustsMax: [day.daytime, day.nighttime].compactMap { part in
                    QWeatherUnits.speed(part?.windGustMax?.value, part?.windGustMax?.unit)
                }.max(),
                windDirectionDominant: day.daytime?.wind?.direction?.degree
            ))
        }
        let sorted = days.sorted { $0.date < $1.date }
        return sorted.isEmpty ? nil : Array(sorted.prefix(10))
    }

    private static func weatherError(_ error: Error) -> WeatherError {
        if let weather = error as? WeatherError { return weather }
        return .network(error.localizedDescription)
    }
}
