//
//  PrimarySourceRouter.swift
//  Core / Logic  [App + Widget 共用]
//
//  按能力分片的主辅路由引擎：国内（RegionalSourcePolicy == .china）且已配置
//  可用国内高精度源（彩云优先，其次和风）时，逐字段以国内源为主、Open-Meteo
//  补缺与对照；短时降水只取彩云分钟级；逐时/逐日以国内源为主、Open-Meteo
//  顺延补全长周期。从不取平均，逐字段记录真实来源；国内源 401/403/429 或
//  连续失败时经 SourceHealthTracker 冷却退场并无感回落 Open-Meteo。
//
//  Core 纪律：仅 import Foundation；无 Date()；不读凭据。
//

import Foundation

/// 一段能力/时间范围的数据来源标注（供 UI 与诊断面板展示）。
struct SourceSegmentAttribution: Identifiable, Equatable, Sendable {
    var id: String
    /// 能力分片名（realtime / minutely-2h / hourly / daily / ensemble ...）。
    var capability: String
    var sourceID: SourceID
    /// 人类可读范围（如「未来 0–24 小时」「第 8–15 天」）。
    var rangeDescription: String
}

/// 一次取数结果的统一消费包：主屏、纯净天气页、逐时/逐日与共享载荷全部消费它。
struct ResolvedWeatherBundle: Equatable, Sendable {
    var snapshot: WeatherSnapshot
    /// 主源（国内高精度源激活时为 .caiyun / .qWeather，否则 .openMeteoForecast）。
    var primarySourceID: SourceID
    /// 实际激活的国内源（nil = 未触发国内主源融合）。
    var domesticSourceID: SourceID?
    /// 逐字段真实来源。
    var fieldSources: [WeatherFieldKey: SourceID]
    /// AQI 来源与数值（国内实况可提供；Open-Meteo 空气链路为独立备源）。
    var aqiSource: SourceID?
    var aqiValue: Int?
    /// 能力/时间分片来源标注。
    var segments: [SourceSegmentAttribution]
    /// 检出的多源明显分歧（仅在触发阈值时非空）。
    var divergences: [SourceDivergenceAlert]
    /// 本次参与贡献的源（去重）。
    var usedSources: [SourceID]
    /// 因鉴权/限流/连续失败被降级的国内源。
    var degradedSources: [SourceID]
    var resolvedAt: Date
    /// 国内源可选的预警列表（如彩云 alert）；nil = 该源未提供/未配置。
    var warnings: [OfficialWarningItem]? = nil
    var isDomesticFusionActive: Bool { domesticSourceID != nil }
}

/// 单个国内源的取数结果（成功 / 失败）。
enum PrimarySourceFetchResult: Sendable {
    case success(DomesticWeatherData)
    case failure(sourceID: SourceID, error: WeatherError)

    var sourceID: SourceID {
        switch self {
        case .success(let data): return data.sourceID
        case .failure(let id, _): return id
        }
    }
}

/// 主辅路由引擎。
struct PrimarySourceRouter: Sendable {

    private let health: SourceHealthTracker

    init(health: SourceHealthTracker = .shared) {
        self.health = health
    }

    // MARK: - 首选顺序（默认 彩云 > 和风 > Open-Meteo）

    /// 按用户偏好与已配置状态推导国内源尝试顺序（未配置的不进入）。
    static func preferredOrder(preference: DomesticSourcePreference = .automatic,
                               caiyunConfigured: Bool,
                               qWeatherConfigured: Bool) -> [SourceID] {
        var ordered: [SourceID] = []
        func append(_ id: SourceID, if configured: Bool) {
            if configured && !ordered.contains(id) { ordered.append(id) }
        }
        switch preference {
        case .openMeteo: return []
        case .automatic:
            append(.caiyun, if: caiyunConfigured)
            append(.qWeather, if: qWeatherConfigured)
        case .caiyun:
            append(.caiyun, if: caiyunConfigured)
            append(.qWeather, if: qWeatherConfigured)
        case .qWeather:
            append(.qWeather, if: qWeatherConfigured)
            append(.caiyun, if: caiyunConfigured)
        }
        return ordered
    }

    // MARK: - 异步路由（接入健康追踪/冷却退场）

    /// 根据取数结果路由并记录健康状态；失败源自动冷却，下次调用自动跳过。
    func route(openMeteo: WeatherSnapshot,
               region: WeatherRegion,
               results: [PrimarySourceFetchResult],
               preferredOrder: [SourceID] = [.caiyun, .qWeather],
               now: Date,
               timeZone: TimeZone = .current) async -> ResolvedWeatherBundle {
        let (feeds, excluded, degraded) = await prepare(results, order: preferredOrder, now: now)
        return Self.fuse(openMeteo: openMeteo,
                         region: region,
                         feeds: feeds,
                         excluded: excluded,
                         preferredOrder: preferredOrder,
                         now: now,
                         timeZone: timeZone,
                         degradedSources: degraded)
    }

    private func prepare(_ results: [PrimarySourceFetchResult], order preferredOrder: [SourceID],
                         now: Date) async -> ([DomesticWeatherData], Set<SourceID>, [SourceID]) {
        var degraded: [SourceID] = []
        var excluded = Set<SourceID>()
        var feeds: [DomesticWeatherData] = []

        for result in results {
            switch result {
            case .success(let data):
                feeds.append(data)
            case .failure(let id, let error):
                degraded.append(id)
                if case .badStatus(let status) = error {
                    _ = await health.recordHTTPStatus(id, status: status, at: now)
                } else {
                    _ = await health.recordFetchFailure(id, at: now)
                }
            }
        }
        for id in preferredOrder {
            if await health.exclusionReason(for: id, now: now) != nil {
                excluded.insert(id)
                if !degraded.contains(id) { degraded.append(id) }
            }
        }
        return (feeds, excluded, degraded)
    }

    /// 仅在主源缺少展示快照的必要数据时才执行全球预报请求。
    func primary(location: LocationInfo, region: WeatherRegion,
                 results: [PrimarySourceFetchResult], preferredOrder: [SourceID],
                 now: Date, timeZone: TimeZone,
                 fallback: () async throws -> WeatherSnapshot) async rethrows -> ResolvedWeatherBundle {
        let (feeds, excluded, degraded) = await prepare(results, order: preferredOrder, now: now)
        let eligible = feeds.filter { preferredOrder.contains($0.sourceID) && !excluded.contains($0.sourceID) }
        if region == .china {
            for id in preferredOrder {
                guard let data = eligible.first(where: { $0.sourceID == id }),
                      let bundle = Self.standalone(data, location: location, now: now,
                                                   timeZone: timeZone, degraded: degraded) else { continue }
                return bundle
            }
        }
        var global = try await fallback()
        global.location = location
        return Self.fuse(openMeteo: global, region: region, feeds: eligible,
                         excluded: excluded, preferredOrder: preferredOrder, now: now,
                         timeZone: timeZone, degradedSources: degraded)
    }

    static func standalone(_ data: DomesticWeatherData, location: LocationInfo,
                           now: Date, timeZone: TimeZone, degraded: [SourceID] = []) -> ResolvedWeatherBundle? {
        let local = calendar(in: timeZone)
        guard let current = data.realtime, let temperature = current.temperature,
              let apparent = current.apparentTemperature, let code = current.weatherCode,
              let hourly = data.hourly, !hourly.isEmpty,
              let daily = data.daily, let today = daily.first,
              local.isDate(today.date, inSameDayAs: now) else { return nil }
        let daylight = current.isDay ?? (AtmosphereStateBuilder.solarPosition(
            for: now, latitude: location.latitude, longitude: location.longitude, timeZone: timeZone
        ).altitude > 0)
        let snapshot = WeatherSnapshot(
            location: location, temperature: temperature, apparentTemperature: apparent,
            weatherCode: code, windSpeed: current.windSpeed, windDirection: current.windDirection,
            humidity: current.humidity, isDay: daylight, hourly: Array(hourly.prefix(72)),
            dailyHigh: today.tempMax, dailyLow: today.tempMin, daily: Array(daily.prefix(15)),
            pressureMSL: current.pressureMSL, sunrise: today.sunrise, sunset: today.sunset,
            visibility: current.visibility, dewPoint: current.dewPoint, cloudCover: current.cloudCover,
            windGusts: current.windGusts, fetchedAt: data.fetchedAt,
            precipitation: current.precipitation, uvIndex: current.uvIndex, minutely15: data.minutely,
            qWeatherObservation: current.qWeatherObservation)
        let id = data.sourceID
        var fields: [WeatherFieldKey: SourceID] = [.temperature: id, .apparentTemperature: id, .weatherCode: id]
        if current.windSpeed != nil { fields[.windSpeed] = id }
        if current.windDirection != nil { fields[.windDirection] = id }
        if current.humidity != nil { fields[.humidity] = id }
        if current.dewPoint != nil { fields[.dewPoint] = id }
        if current.windGusts != nil { fields[.windGust] = id }
        if current.visibility != nil { fields[.visibility] = id }
        if current.pressureMSL != nil { fields[.pressure] = id }
        if current.cloudCover != nil { fields[.cloudCover] = id }
        if current.uvIndex != nil { fields[.uvIndex] = id }
        if current.precipitation != nil { fields[.precipitation] = id }
        if hourly.contains(where: { $0.precipitationProbability != nil }) ||
           data.minutely?.contains(where: { $0.probability != nil }) == true {
            fields[.precipitationProbability] = id
        }
        var segments: [SourceSegmentAttribution] = [
            .init(id: "realtime", capability: "realtime", sourceID: id, rangeDescription: "当前实况"),
            .init(id: "hourly-domestic", capability: "hourlyForecast", sourceID: id,
                  rangeDescription: "逐时 \(snapshot.hourly.count) 小时"),
            .init(id: "daily-domestic", capability: "dailyForecast", sourceID: id,
                  rangeDescription: "近期 \(snapshot.daily?.count ?? 0) 天")
        ]
        if data.minutely?.isEmpty == false {
            segments.append(.init(id: "minutely-2h", capability: "minutelyPrecipitation",
                                  sourceID: id, rangeDescription: "短时降水"))
        }
        return ResolvedWeatherBundle(snapshot: snapshot, primarySourceID: id, domesticSourceID: id,
                                     fieldSources: fields, aqiSource: current.aqi == nil ? nil : id,
                                     aqiValue: current.aqi, segments: segments, divergences: [],
                                     usedSources: [id], degradedSources: degraded, resolvedAt: now,
                                     warnings: data.warnings)
    }

    /// 仅成功数据源的便捷路由入口（按偏好/已排除过滤）。
    func resolve(openMeteo: WeatherSnapshot,
                 region: WeatherRegion,
                 feeds: [DomesticWeatherData],
                 preference: DomesticSourcePreference = .automatic,
                 caiyunConfigured: Bool,
                 qWeatherConfigured: Bool,
                 now: Date,
                 timeZone: TimeZone = .current) async -> ResolvedWeatherBundle {
        let order = Self.preferredOrder(preference: preference,
                                        caiyunConfigured: caiyunConfigured,
                                        qWeatherConfigured: qWeatherConfigured)
        var excluded = Set<SourceID>()
        var degraded: [SourceID] = []
        for id in order {
            if await health.exclusionReason(for: id, now: now) != nil {
                excluded.insert(id)
                degraded.append(id)
            }
        }
        return Self.fuse(openMeteo: openMeteo,
                         region: region,
                         feeds: feeds,
                         excluded: excluded,
                         preferredOrder: order,
                         now: now,
                         timeZone: timeZone,
                         degradedSources: degraded)
    }

    // MARK: - 纯融合（无 IO、无时钟，易测）

    /// 纯函数融合：按能力分片、逐字段主源优先，绝不取平均。
    static func fuse(openMeteo: WeatherSnapshot,
                     region: WeatherRegion,
                     feeds: [DomesticWeatherData],
                     excluded: Set<SourceID> = [],
                     preferredOrder: [SourceID] = [.caiyun, .qWeather],
                     now: Date,
                     timeZone: TimeZone = .current,
                     degradedSources: [SourceID] = []) -> ResolvedWeatherBundle {
        let candidates: [SourceID] = [.caiyun, .qWeather]
        var orderedFeeds: [DomesticWeatherData] = []
        var seen = Set<SourceID>()
        for id in preferredOrder + candidates {
            guard candidates.contains(id), !seen.contains(id), !excluded.contains(id),
                  let feed = feeds.first(where: { $0.sourceID == id && Self.hasUsableData($0) }) else {
                continue
            }
            seen.insert(id)
            orderedFeeds.append(feed)
        }

        // 非国内或没有可用国内源：Open-Meteo 单独承担，字段来源全部标注 Open-Meteo。
        guard region == .china, !orderedFeeds.isEmpty else {
            var sources: [WeatherFieldKey: SourceID] = [:]
            for key in WeatherFieldKey.allCases { sources[key] = .openMeteoForecast }
            var segments = baseOpenMeteoSegments(for: openMeteo)
            segments.append(SourceSegmentAttribution(id: "fallback-domestic",
                                                     capability: "fallback",
                                                     sourceID: .openMeteoForecast,
                                                     rangeDescription: region == .china
                                                        ? "全球预报（已选择或国内源不可用）" : "海外/未知地区默认"))
            return ResolvedWeatherBundle(snapshot: openMeteo,
                                         primarySourceID: .openMeteoForecast,
                                         domesticSourceID: nil,
                                         fieldSources: sources,
                                         aqiSource: nil,
                                         aqiValue: nil,
                                         segments: segments,
                                         divergences: [],
                                         usedSources: [.openMeteoForecast],
                                         degradedSources: degradedSources,
                                         resolvedAt: now,
                                         warnings: nil)
        }

        let primaryFeed = orderedFeeds[0]
        let primaryID = primaryFeed.sourceID
        var snapshot = openMeteo
        snapshot.qWeatherObservation = primaryFeed.realtime?.qWeatherObservation
        var fieldSources: [WeatherFieldKey: SourceID] = [:]
        for key in WeatherFieldKey.allCases { fieldSources[key] = .openMeteoForecast }
        var usedSources: [SourceID] = []

        func pick<T>(_ path: (DomesticWeatherData) -> T?, fallback: T?) -> (T?, SourceID) {
            for feed in orderedFeeds {
                if let value = path(feed) {
                    return (value, feed.sourceID)
                }
            }
            return (fallback, .openMeteoForecast)
        }
        func pickRealtime<T>(_ path: (DomesticRealtime) -> T?) -> (T?, SourceID) {
            pick({ feed in feed.realtime.flatMap(path) }, fallback: nil)
        }

        // ── 实况核心：国内主源逐字段为主，缺失由后续国内源/Open-Meteo 补缺 ──
        let temp = pickRealtime { $0.temperature }
        if let value = temp.0 {
            snapshot.temperature = value
            fieldSources[.temperature] = temp.1
            addUsed(&usedSources, temp.1)
        }
        let apparent = pickRealtime { $0.apparentTemperature }
        if let value = apparent.0 {
            snapshot.apparentTemperature = value
            fieldSources[.apparentTemperature] = apparent.1
            addUsed(&usedSources, apparent.1)
        }
        let code = pickRealtime { $0.weatherCode }
        if let value = code.0 {
            snapshot.weatherCode = value
            fieldSources[.weatherCode] = code.1
            addUsed(&usedSources, code.1)
        }
        let humidity = pickRealtime { $0.humidity }
        if let value = humidity.0 {
            snapshot.humidity = value
            fieldSources[.humidity] = humidity.1
            addUsed(&usedSources, humidity.1)
        }
        let windSpeed = pickRealtime { $0.windSpeed }
        if let value = windSpeed.0 {
            snapshot.windSpeed = value
            fieldSources[.windSpeed] = windSpeed.1
            addUsed(&usedSources, windSpeed.1)
        }
        let windDirection = pickRealtime { $0.windDirection }
        if let value = windDirection.0 {
            snapshot.windDirection = value
            fieldSources[.windDirection] = windDirection.1
            addUsed(&usedSources, windDirection.1)
        }
        let dew = pickRealtime { $0.dewPoint }
        if let value = dew.0 {
            snapshot.dewPoint = value
            fieldSources[.dewPoint] = dew.1
            addUsed(&usedSources, dew.1)
        }
        let gust = pickRealtime { $0.windGusts }
        if let value = gust.0 {
            snapshot.windGusts = value
            fieldSources[.windGust] = gust.1
            addUsed(&usedSources, gust.1)
        }
        let visibility = pickRealtime { $0.visibility }
        if let value = visibility.0 {
            snapshot.visibility = value
            fieldSources[.visibility] = visibility.1
            addUsed(&usedSources, visibility.1)
        }
        let pressure = pickRealtime { $0.pressureMSL }
        if let value = pressure.0 {
            snapshot.pressureMSL = value
            fieldSources[.pressure] = pressure.1
            addUsed(&usedSources, pressure.1)
        }
        let uv = pickRealtime { $0.uvIndex }
        if let value = uv.0 {
            snapshot.uvIndex = value
            fieldSources[.uvIndex] = uv.1
            addUsed(&usedSources, uv.1)
        }
        let cloud = pickRealtime { $0.cloudCover }
        if let value = cloud.0 {
            snapshot.cloudCover = value
            fieldSources[.cloudCover] = cloud.1
            addUsed(&usedSources, cloud.1)
        }
        let precip = pickRealtime { $0.precipitation }
        if let value = precip.0 {
            snapshot.precipitation = value
            fieldSources[.precipitation] = precip.1
            addUsed(&usedSources, precip.1)
        }
        let isDay = pickRealtime { $0.isDay }
        if let value = isDay.0 {
            snapshot.isDay = value
            addUsed(&usedSources, isDay.1)
        }
        addUsed(&usedSources, primaryID)

        var segments: [SourceSegmentAttribution] = [
            SourceSegmentAttribution(id: "realtime",
                                     capability: "realtime",
                                     sourceID: primaryID,
                                     rangeDescription: "实况核心（气温/体感/现象/湿度/风/能见度）")
        ]

        // ── 未来 2 小时短时降水：仅彩云分钟级外推为主；否则 Open-Meteo minutely_15 ──
        if let caiyun = orderedFeeds.first(where: { $0.sourceID == .caiyun }),
           let minutely = caiyun.minutely, !minutely.isEmpty {
            snapshot.minutely15 = minutely
            segments.append(SourceSegmentAttribution(id: "minutely-2h",
                                                     capability: "minutelyPrecipitation",
                                                     sourceID: .caiyun,
                                                     rangeDescription: "未来 2 小时（分钟级外推）"))
            fieldSources[.precipitationProbability] = .caiyun
            addUsed(&usedSources, .caiyun)
        } else if openMeteo.minutely15 != nil {
            segments.append(SourceSegmentAttribution(id: "minutely-2h",
                                                     capability: "minutelyPrecipitation",
                                                     sourceID: .openMeteoForecast,
                                                     rangeDescription: "未来 2 小时（15 分钟插值备源）"))
        }

        // ── 逐时：国内主源（≤72h）为主，Open-Meteo 顺延补全缺口 ──
        if let domesticHourly = orderedFeeds.first(where: { ($0.hourly ?? []).isEmpty == false }),
           let sourceHourly = domesticHourly.hourly, !sourceHourly.isEmpty {
            let primarySlice = Array(sourceHourly.prefix(72))
            var merged = primarySlice
            let lastTime = primarySlice.last?.time
            let tail = openMeteo.hourly.filter { point in
                guard let lastTime else { return true }
                return point.time > lastTime
            }
            let room = max(0, 72 - merged.count)
            if room > 0 {
                merged.append(contentsOf: tail.prefix(room))
            }
            snapshot.hourly = merged
            segments.append(SourceSegmentAttribution(id: "hourly-domestic",
                                                     capability: "hourlyForecast",
                                                     sourceID: domesticHourly.sourceID,
                                                     rangeDescription: "逐时 0–\(primarySlice.count) 小时"))
            addUsed(&usedSources, domesticHourly.sourceID)
            fieldSources[.precipitationProbability] = domesticHourly.sourceID
            if merged.count > primarySlice.count {
                segments.append(SourceSegmentAttribution(id: "hourly-tail",
                                                         capability: "hourlyForecast",
                                                         sourceID: .openMeteoForecast,
                                                         rangeDescription: "逐时顺延 \(primarySlice.count)–\(merged.count) 小时"))
                addUsed(&usedSources, .openMeteoForecast)
            }
        } else if !openMeteo.hourly.isEmpty {
            segments.append(SourceSegmentAttribution(id: "hourly-openmeteo",
                                                     capability: "hourlyForecast",
                                                     sourceID: .openMeteoForecast,
                                                     rangeDescription: "逐时 0–\(openMeteo.hourly.count) 小时"))
        }

        // ── 逐日：国内主源近期为主，Open-Meteo 顺延第 8–15 天长周期 ──
        if let domesticDaily = orderedFeeds.first(where: { ($0.daily ?? []).isEmpty == false }),
           let sourceDaily = domesticDaily.daily, !sourceDaily.isEmpty {
            let calendar = calendar(in: timeZone)
            var merged: [DailyForecast] = []
            var seenDays = Set<Date>()
            // 国内源负责近期 7 天；第 8–15 天长周期固定由 Open-Meteo 顺延补全。
            for day in sourceDaily.prefix(7) {
                let key = calendar.startOfDay(for: day.date)
                if !seenDays.contains(key), merged.count < 15 {
                    merged.append(day)
                    seenDays.insert(key)
                }
            }
            let domesticCount = merged.count
            for day in openMeteo.daily ?? [] {
                let key = calendar.startOfDay(for: day.date)
                if !seenDays.contains(key), merged.count < 15 {
                    merged.append(day)
                    seenDays.insert(key)
                }
            }
            // Open-Meteo 天数不足时，用国内源剩余逐日补齐（不编造日期/温度）。
            if merged.count < 15 {
                for day in sourceDaily.dropFirst(7) {
                    let key = calendar.startOfDay(for: day.date)
                    if !seenDays.contains(key), merged.count < 15 {
                        merged.append(day)
                        seenDays.insert(key)
                    }
                }
            }
            snapshot.daily = merged
            if let first = merged.first {
                snapshot.dailyHigh = first.tempMax
                snapshot.dailyLow = first.tempMin
            }
            segments.append(SourceSegmentAttribution(id: "daily-domestic",
                                                     capability: "dailyForecast",
                                                     sourceID: domesticDaily.sourceID,
                                                     rangeDescription: "近期 \(domesticCount) 天"))
            addUsed(&usedSources, domesticDaily.sourceID)
            if merged.count > domesticCount {
                segments.append(SourceSegmentAttribution(id: "daily-tail",
                                                         capability: "dailyForecast",
                                                         sourceID: .openMeteoForecast,
                                                         rangeDescription: "第 \(domesticCount + 1)–\(merged.count) 天"))
                addUsed(&usedSources, .openMeteoForecast)
            }
        } else if let daily = openMeteo.daily, !daily.isEmpty {
            segments.append(SourceSegmentAttribution(id: "daily-openmeteo",
                                                     capability: "dailyForecast",
                                                     sourceID: .openMeteoForecast,
                                                     rangeDescription: "逐日 1–\(daily.count) 天"))
        }

        // ── AQI：国内实况下发的 AQI 优先（仅记录值/来源，污染物仍由空气链路补齐） ──
        let aqi = pickRealtime { $0.aqi }
        var aqiSource: SourceID? = nil
        if let value = aqi.0 {
            aqiSource = aqi.1
            addUsed(&usedSources, aqi.1)
        }

        // ── 固定由 Open-Meteo / 专业源承担的长期能力，显式标注分段 ──
        segments.append(SourceSegmentAttribution(id: "ensemble",
                                                 capability: "ensemble",
                                                 sourceID: .openMeteoForecast,
                                                 rangeDescription: "30 成员集合概率（独立链路）"))
        segments.append(SourceSegmentAttribution(id: "terrain",
                                                 capability: "elevationTerrain",
                                                 sourceID: .openMeteoForecast,
                                                 rangeDescription: "海拔/地形与历史气候档案"))
        segments.append(SourceSegmentAttribution(id: "hydrology-seismic",
                                                 capability: "marineTideFloodEarthquake",
                                                 sourceID: .marineForecast,
                                                 rangeDescription: "潮汐/河道/地震/官方预警由专业源承担"))

        // 分歧检测：主源 vs Open-Meteo（仅明显分歧时非空）
        let divergences = SourceDivergenceEngine.detect(primary: primaryFeed,
                                                        openMeteo: openMeteo,
                                                        now: now,
                                                        timeZone: timeZone)
        if !usedSources.contains(.openMeteoForecast) {
            usedSources.append(.openMeteoForecast)
        }

        return ResolvedWeatherBundle(snapshot: snapshot,
                                     primarySourceID: primaryID,
                                     domesticSourceID: primaryID,
                                     fieldSources: fieldSources,
                                     aqiSource: aqiSource,
                                     aqiValue: aqi.0,
                                     segments: segments,
                                     divergences: divergences,
                                     usedSources: usedSources,
                                     degradedSources: degradedSources,
                                     resolvedAt: now,
                                     warnings: orderedFeeds.compactMap(\.warnings).first)
    }

    // MARK: - Helpers

    private static func hasUsableData(_ data: DomesticWeatherData) -> Bool {
        data.realtime != nil || !(data.minutely ?? []).isEmpty
            || !(data.hourly ?? []).isEmpty || !(data.daily ?? []).isEmpty
    }

    private static func addUsed(_ list: inout [SourceID], _ id: SourceID) {
        if !list.contains(id) { list.append(id) }
    }

    private static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func baseOpenMeteoSegments(for snapshot: WeatherSnapshot) -> [SourceSegmentAttribution] {
        var segments: [SourceSegmentAttribution] = [
            SourceSegmentAttribution(id: "realtime",
                                     capability: "realtime",
                                     sourceID: .openMeteoForecast,
                                     rangeDescription: "实况核心"),
            SourceSegmentAttribution(id: "ensemble",
                                     capability: "ensemble",
                                     sourceID: .openMeteoForecast,
                                     rangeDescription: "30 成员集合概率")
        ]
        if !snapshot.hourly.isEmpty {
            segments.append(SourceSegmentAttribution(id: "hourly-openmeteo",
                                                     capability: "hourlyForecast",
                                                     sourceID: .openMeteoForecast,
                                                     rangeDescription: "逐时 0–\(snapshot.hourly.count) 小时"))
        }
        if let daily = snapshot.daily, !daily.isEmpty {
            segments.append(SourceSegmentAttribution(id: "daily-openmeteo",
                                                     capability: "dailyForecast",
                                                     sourceID: .openMeteoForecast,
                                                     rangeDescription: "逐日 1–\(daily.count) 天"))
        }
        if snapshot.minutely15 != nil {
            segments.append(SourceSegmentAttribution(id: "minutely-2h",
                                                     capability: "minutelyPrecipitation",
                                                     sourceID: .openMeteoForecast,
                                                     rangeDescription: "未来 2 小时（15 分钟插值）"))
        }
        return segments
    }
}
