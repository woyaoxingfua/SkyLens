//
//  QWeatherCurrentMapper.swift
//  Core / Networking  [App + Widget 共用]
//

import Foundation

// The v1 API can return quantities with units or scalar SI measurements.
// Normalize exactly once at the boundary. Unknown explicit units are missing.
enum QWeatherUnits {
    private static func key(_ unit: String?) -> String {
        (unit ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func visibility(_ value: Double?, _ unit: String?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        let meters: Double
        switch key(unit) {
        case "", "m", "meter", "meters", "metre", "metres", "米": meters = value
        case "km", "kilometer", "kilometers", "kilometre", "kilometres", "千米", "公里": meters = value * 1000
        case "mi", "mile", "miles": meters = value * 1609.344
        default: return nil
        }
        return meters <= 500_000 ? meters : nil
    }

    static func speed(_ value: Double?, _ unit: String?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        switch key(unit) {
        case "", "m/s", "mps", "ms-1", "m s-1", "米/秒": return value
        case "km/h", "kmh", "kph", "kmph", "千米/小时": return value / 3.6
        case "mph", "mi/h": return value * 0.44704
        case "kt", "kn", "knots": return value * 1852 / 3600
        default: return nil
        }
    }

    static func pressure(_ measurement: QWeatherCurrentMeasurement?) -> Double? {
        guard let value = measurement?.value, value.isFinite, value > 0 else { return nil }
        switch key(measurement?.unit) {
        case "", "hpa", "mb", "mbar", "百帕": return value
        case "pa": return value / 100
        case "kpa": return value * 10
        default: return nil
        }
    }

    static func fraction(_ measurement: QWeatherCurrentMeasurement?) -> Double? {
        guard let value = measurement?.value, (0...100).contains(value) else { return nil }
        return value > 1 || ["%", "percent", "pct"].contains(key(measurement?.unit)) ? value / 100 : value
    }
}

extension QWeatherMapper {

    /// 和风现象码 → WMO 码（宽容映射；未知 → nil，绝不猜成晴）。
    static func wmoCode(fromQWeatherCode raw: String?) -> Int? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let code = Int(text) else { return nil }
        switch code {
        case 100, 150: return 0
        case 101, 102, 103, 151, 152, 153: return 2
        case 104, 154: return 3
        case 300, 350: return 80
        case 301, 351: return 82
        case 302, 303: return 95
        case 304: return 99
        case 305, 314, 399: return 61
        case 306, 315: return 63
        case 307, 308, 310, 311, 312, 316...318, 352...354: return 65
        case 309: return 51
        case 313: return 66
        case 400, 408, 499: return 71
        case 401, 409: return 73
        case 402, 403, 410, 456, 457: return 75
        case 404...407: return 85
        case 500, 501, 502, 509, 510, 511, 512, 513, 514, 515: return 45
        case 503...508: return 3
        case 900: return 0
        case 901: return 3
        case 999: return nil
        default: return nil
        }
    }

    static func mapCurrent(_ response: QWeatherCurrentDirectResponse) -> QWeatherCurrent? {
        let temperature = response.temperature?.value
        let apparent = response.apparentTemperature?.value ?? response.feelsLike?.value
        let humidity = QWeatherUnits.fraction(response.humidity) ?? QWeatherUnits.fraction(response.relativeHumidity)
        let wind = response.wind
        let gust = response.windGust ?? wind?.gust
        let code = wmoCode(fromQWeatherCode: response.condition?.code?.value)
        let precip = response.precipitation?.amount?.value?.value
        let isDay = response.isDay?.value.map { value in
            let lowered = value.lowercased()
            return lowered == "day" || lowered == "1" || lowered == "true"
        }
        let hasAny = temperature != nil || apparent != nil || code != nil
            || response.condition?.text?.value != nil
        guard hasAny else { return nil }
        return QWeatherCurrent(
            temperature: temperature,
            apparentTemperature: apparent,
            humidityFraction: humidity,
            windSpeed: QWeatherUnits.speed(wind?.speed?.value?.value, wind?.speed?.unit?.value),
            windDirection: wind?.direction?.degree?.value,
            visibilityMeters: QWeatherUnits.visibility(response.visibility?.value, response.visibility?.unit),
            pressureHPa: QWeatherUnits.pressure(response.pressure),
            weatherCode: code,
            cloudCoverFraction: QWeatherUnits.fraction(response.cloudCover),
            uvIndex: response.uvIndex?.value,
            precipitationMM: precip,
            isDay: isDay,
            dewPoint: response.dewPoint?.value.flatMap { (-120...80).contains($0) ? $0 : nil },
            windGusts: QWeatherUnits.speed(gust?.value, gust?.unit),
            details: QWeatherObservation(validTime: response.validTime?.value ?? response.obsTime?.value,
                condition: response.condition?.text?.value, windScale: wind?.scale?.value,
                precipitationType: response.precipitation?.type?.value,
                intensity: mapQuantity(response.precipitation?.intensity),
                attributions: response.metadata?.attributions?.values ?? [])
        )
    }

    static func mapCurrent(_ response: QWeatherCurrentEnvelopeResponse) -> QWeatherCurrent? {
        guard let fields = response.now else { return nil }
        let temperature = fields.temperature?.value
        let apparent = fields.apparentTemperature?.value ?? fields.feelsLike?.value
        let wind = fields.wind
        let gust = fields.windGust ?? wind?.gust
        let code = wmoCode(fromQWeatherCode: fields.condition?.code?.value)
        let isDay = fields.isDay?.value.map { value in
            let lowered = value.lowercased()
            return lowered == "day" || lowered == "1" || lowered == "true"
        }
        guard temperature != nil || apparent != nil || code != nil
                || fields.condition?.text?.value != nil else { return nil }
        return QWeatherCurrent(
            temperature: temperature,
            apparentTemperature: apparent,
            humidityFraction: QWeatherUnits.fraction(fields.humidity) ?? QWeatherUnits.fraction(fields.relativeHumidity),
            windSpeed: QWeatherUnits.speed(wind?.speed?.value?.value, wind?.speed?.unit?.value),
            windDirection: wind?.direction?.degree?.value,
            visibilityMeters: QWeatherUnits.visibility(fields.visibility?.value, fields.visibility?.unit),
            pressureHPa: QWeatherUnits.pressure(fields.pressure),
            weatherCode: code,
            cloudCoverFraction: QWeatherUnits.fraction(fields.cloudCover),
            uvIndex: fields.uvIndex?.value,
            precipitationMM: fields.precipitation?.amount?.value?.value,
            isDay: isDay,
            dewPoint: fields.dewPoint?.value.flatMap { (-120...80).contains($0) ? $0 : nil },
            windGusts: QWeatherUnits.speed(gust?.value, gust?.unit),
            details: QWeatherObservation(validTime: fields.validTime?.value ?? fields.obsTime?.value,
                condition: fields.condition?.text?.value, windScale: wind?.scale?.value,
                precipitationType: fields.precipitation?.type?.value,
                intensity: mapQuantity(fields.precipitation?.intensity),
                attributions: fields.metadata?.attributions?.values ?? [])
        )
    }
}
