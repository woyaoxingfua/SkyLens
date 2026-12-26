//
//  CaiyunMapper.swift
//  Core / Networking  [App + Widget 共用]
//
//  彩云 DTO → 领域模型纯函数映射。缺测保留 nil（绝不补 0/假值），
//  skycon 字符串 → WMO 天气码，分钟级降水聚合为 8×15 分钟域。
//

import Foundation

/// 彩云响应 → 领域模型（纯函数）。
enum CaiyunMapper {

    // MARK: - 天气现象码

    /// 彩云 skycon → WMO 天气码（未知值 → nil，绝不猜成晴）。
    static func wmoCode(from skycon: String?) -> Int? {
        guard let raw = skycon?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !raw.isEmpty else { return nil }
        switch raw {
        case "CLEAR_DAY", "CLEAR_NIGHT": return 0
        case "PARTLY_CLOUDY_DAY", "PARTLY_CLOUDY_NIGHT": return 2
        case "CLOUDY": return 3
        case "LIGHT_HAZE", "MODERATE_HAZE", "HEAVY_HAZE", "FOG": return 45
        case "LIGHT_RAIN", "LIGHT_SHOWER": return 61
        case "MODERATE_RAIN", "MODERATE_SHOWER": return 63
        case "HEAVY_RAIN", "HEAVY_SHOWER", "STORM_RAIN": return 65
        case "LIGHT_SNOW", "LIGHT_SNOW_SHOWER": return 71
        case "MODERATE_SNOW", "MODERATE_SNOW_SHOWER": return 73
        case "HEAVY_SNOW", "HEAVY_SNOW_SHOWER", "STORM_SNOW": return 75
        case "DUST", "SAND", "WIND": return 3
        default: return nil
        }
    }

    /// skycon 是否夜间（后缀 `_NIGHT`）。
    static func isNight(skycon: String?) -> Bool? {
        guard let raw = skycon?.uppercased(), !raw.isEmpty else { return nil }
        if raw.hasSuffix("_NIGHT") { return true }
        if raw.hasSuffix("_DAY") { return false }
        return nil
    }

    // MARK: - 实况

    static func mapRealtime(_ response: CaiyunRealtimeResponse) -> DomesticRealtime? {
        guard let realtime = response.result?.realtime else { return nil }
        let skycon = realtime.skycon?.value
        let humidityFraction = realtime.humidity?.value
        let humidityPercent: Int? = humidityFraction.map { value in
            let percent = value <= 1.0 ? value * 100.0 : value
            return Int(min(max(percent, 0), 100).rounded())
        }
        let cloud = realtime.cloudrate?.value.map { Int(min(max($0 <= 1.0 ? $0 * 100 : $0, 0), 100).rounded()) }
        let aqiRaw = realtime.air_quality?.aqi?.chn?.value ?? realtime.air_quality?.aqi?.usa?.value
        let visibilityMeters = realtime.visibility?.value.map { $0 * 1000.0 }
        return DomesticRealtime(
            temperature: realtime.temperature?.value,
            apparentTemperature: realtime.apparent_temperature?.value,
            weatherCode: wmoCode(from: skycon),
            humidity: humidityPercent,
            windSpeed: realtime.wind?.speed?.value,
            windDirection: realtime.wind?.direction?.value,
            visibility: visibilityMeters,
            pressureMSL: realtime.pressure?.value,
            aqi: aqiRaw.map { Int($0.rounded()) },
            isDay: isNight(skycon: skycon).map { !$0 },
            precipitation: realtime.precipitation?.local?.intensity?.value,
            uvIndex: realtime.life_index?.ultraviolet?.index?.value,
            cloudCover: cloud.map(Double.init)
        )
    }

    // MARK: - 分钟级降水 → 8×15 分钟

    /// 将彩云 1 分钟降水强度聚合为项目统一 8 个 15 分钟窗（mm/15min）。
    static func mapMinutely(_ response: CaiyunMinutelyResponse,
                            now: Date) -> [MinutelyPrecipitationPoint]? {
        guard let minutely = response.result?.minutely else { return nil }
        let series = (minutely.precipitation_2h ?? minutely.precipitation ?? []).compactMap { $0?.value }
        guard !series.isEmpty else { return nil }
        let probability = minutely.probability?.compactMap { $0?.value } ?? []
        var points: [MinutelyPrecipitationPoint] = []
        for window in 0..<8 {
            let lower = window * 15
            guard lower < series.count else { break }
            let upper = min(lower + 15, series.count)
            let slice = series[lower..<upper]
            guard !slice.isEmpty else { continue }
            // 1 分钟强度 mm/h 在 15 分钟窗内累计 = 平均强度 / 4。
            let average = slice.reduce(0, +) / Double(slice.count)
            let millimeters = average / 4.0
            var probabilityWindow: Double? = nil
            if !probability.isEmpty {
                let pLower = min(lower, probability.count - 1)
                let pUpper = min(upper, probability.count)
                let pSlice = probability[pLower..<pUpper]
                if !pSlice.isEmpty {
                    let pAvg = pSlice.reduce(0, +) / Double(pSlice.count)
                    probabilityWindow = pAvg <= 1.0 ? pAvg * 100.0 : pAvg
                }
            }
            points.append(MinutelyPrecipitationPoint(
                time: now.addingTimeInterval(Double(window * 15) * 60),
                precipitation: max(0, millimeters),
                probability: probabilityWindow
            ))
        }
        return points.isEmpty ? nil : points
    }

    // MARK: - 逐时

    static func mapHourly(_ response: CaiyunHourlyResponse,
                          now: Date,
                          timeZone: TimeZone) -> [HourlyPoint]? {
        guard let hourly = response.result?.hourly else { return nil }
        let temperatures = hourly.temperature ?? []
        let skycons = hourly.skycon ?? []
        let count = temperatures.count
        guard count > 0 else { return nil }
        var points: [HourlyPoint] = []
        let offset = timeZone.secondsFromGMT(for: now)
        for index in 0..<count {
            guard let temperature = Self.value(temperatures, at: index)?.value?.value else { continue }
            let skycon = Self.value(skycons, at: index)?.value?.value
            let code = wmoCode(from: skycon) ?? 3
            let date: Date
            if let raw = Self.value(temperatures, at: index)?.datetime?.value,
               let parsed = parseISODate(raw, fallbackOffset: offset) {
                date = parsed
            } else if let raw = Self.value(skycons, at: index)?.datetime?.value,
                      let parsed = parseISODate(raw, fallbackOffset: offset) {
                date = parsed
            } else {
                // 无时间字符串的时刻不可作为逐时图横轴 → 跳过，不编造时间。
                continue
            }
            let humidity = Self.value(hourly.humidity, at: index)?.value?.value.map { value -> Double in
                value <= 1.0 ? value * 100.0 : value
            }
            let cloud = Self.value(hourly.cloudrate, at: index)?.value?.value.map { value -> Double in
                (value <= 1.0 ? value * 100.0 : value)
            }
            let probability = Self.value(hourly.precipitation_probability, at: index)?.value?.value.map { value -> Double in
                value <= 1.0 ? value * 100.0 : value
            }
            let wind = Self.value(hourly.wind, at: index)
            points.append(HourlyPoint(
                time: date,
                temperature: temperature,
                weatherCode: code,
                precipitationProbability: probability,
                precipitation: Self.value(hourly.precipitation, at: index)?.value?.value,
                windSpeed: wind?.speed?.value,
                apparentTemperature: Self.value(hourly.apparent_temperature, at: index)?.value?.value,
                windDirection: wind?.direction?.value,
                uvIndex: nil,
                visibility: Self.value(hourly.visibility, at: index)?.value?.value.map { $0 * 1000.0 },
                freezingLevelHeight: nil
            ))
        }
        return points.isEmpty ? nil : points.sorted { $0.time < $1.time }
    }

    // MARK: - 逐日

    static func mapDaily(_ response: CaiyunDailyResponse,
                         now: Date,
                         timeZone: TimeZone) -> [DailyForecast]? {
        guard let daily = response.result?.daily else { return nil }
        let temps = daily.temperature ?? []
        let skycons = daily.skycon ?? []
        guard !temps.isEmpty else { return nil }
        let offset = timeZone.secondsFromGMT(for: now)
        var result: [DailyForecast] = []
        for index in 0..<temps.count {
            guard let range = Self.value(temps, at: index),
                  let max = range.max?.value, let min = range.min?.value else { continue }
            let rawDate = range.datetime?.value ?? Self.value(skycons, at: index)?.datetime?.value
            guard let rawDate else { continue }
            let parsed = parseDateOnly(rawDate, offsetSeconds: offset)
            // 逐日必须带真实日期；解析不出就跳过，不编造今天/明天。
            guard let date = parsed else { continue }
            let skycon = Self.value(skycons, at: index)?.value?.value
            let code = wmoCode(from: skycon) ?? 3
            let sunriseRaw = daily.astro?.sun?.sunrise?.time?.value
            let sunsetRaw = daily.astro?.sun?.sunset?.time?.value
            result.append(DailyForecast(
                date: date,
                weatherCode: code,
                tempMax: max,
                tempMin: min,
                precipitationProbability: nil,
                sunrise: sunriseRaw.flatMap { parseISODate($0, fallbackOffset: offset) },
                sunset: sunsetRaw.flatMap { parseISODate($0, fallbackOffset: offset) },
                precipitationSum: nil
            ))
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - 预警

    static func mapAlerts(_ response: CaiyunAlertResponse) -> [OfficialWarningItem]? {
        guard let content = response.result?.alert?.content else { return nil }
        guard !content.isEmpty else { return [] }
        var items: [OfficialWarningItem] = []
        for (index, raw) in content.enumerated() {
            guard let title = raw.title?.value, !title.isEmpty else { continue }
            let id = raw.alertId?.value ?? raw.pubTime?.value
                ?? "caiyun-\(index)-\(title.hashValue)"
            let color = Self.color(from: title, code: raw.code?.value)
            let kind = Self.kind(from: title)
            items.append(OfficialWarningItem(
                id: id,
                region: raw.locationKey?.value,
                cityName: nil,
                administrativeCode: nil,
                kind: kind,
                color: color,
                issuedAt: raw.pubTime?.value.flatMap { parseISODate($0, fallbackOffset: 8 * 3600) },
                detailURL: nil,
                rawTitle: title
            ))
        }
        return items
    }

    private static func color(from title: String, code: String?) -> NmcAlarmColor {
        let joined = title + " " + (code ?? "")
        if joined.contains("红色") || joined.contains("red") || joined.contains("Red") { return .red }
        if joined.contains("橙色") || joined.contains("orange") || joined.contains("Orange") { return .orange }
        if joined.contains("黄色") || joined.contains("yellow") || joined.contains("Yellow") { return .yellow }
        if joined.contains("蓝色") || joined.contains("blue") || joined.contains("Blue") { return .blue }
        return .unspecified("")
    }

    private static func kind(from title: String) -> String {
        let known = ["大风", "大雾", "暴雨", "雷电", "高温", "寒潮", "暴雪", "道路结冰",
                     "霜冻", "台风", "沙尘暴", "冰雹", "森林火险", "干旱", "雷雨大风"]
        return known.first { title.contains($0) } ?? title
    }

    // MARK: - 时间解析（ISO8601 / date-only）

    static func parseISODate(_ raw: String, fallbackOffset: Int) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 和风 v1 的逐时、逐日常用分钟精度 UTC，不能套用城市时差。
        if trimmed.count == 17, trimmed.hasSuffix("Z") {
            return ISOTimeStringDecoder.date(from: String(trimmed.dropLast()), utcOffsetSeconds: 0)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: trimmed) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: trimmed) { return date }
        return ISOTimeStringDecoder.date(from: trimmed, utcOffsetSeconds: fallbackOffset)
    }

    static func parseDateOnly(_ raw: String, offsetSeconds: Int) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("T") || trimmed.contains(" ") {
            return parseISODate(trimmed, fallbackOffset: offsetSeconds)
        }
        return ISOTimeStringDecoder.date(from: trimmed + "T00:00", utcOffsetSeconds: offsetSeconds)
    }

    /// 安全取可选元素数组的第 index 项（越界 / nil → nil）。
    private static func value<T>(_ array: [T?]?, at index: Int) -> T? {
        guard let array, array.indices.contains(index) else { return nil }
        return array[index]
    }
}
