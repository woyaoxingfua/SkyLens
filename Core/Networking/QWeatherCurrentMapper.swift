//
//  QWeatherCurrentMapper.swift
//  Core / Networking  [App + Widget 共用]
//

import Foundation

extension QWeatherMapper {

    /// 和风现象码 → WMO 码（宽容映射；未知 → nil，绝不猜成晴）。
    static func wmoCode(fromQWeatherCode raw: String?) -> Int? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let code = Int(text) else { return nil }
        switch code {
        case 100, 150: return 0
        case 101, 102, 103, 151, 152, 153: return 2
        case 104, 154: return 3
        case 300, 305, 309, 350, 351, 399: return 51
        case 301, 306, 310, 352: return 61
        case 302, 307, 311, 353: return 63
        case 303, 304, 308, 312, 313, 314, 315, 316, 317, 318, 354: return 65
        case 400...499: return 71
        case 456, 457: return 75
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
        let humidity = response.humidity?.value
        let wind = response.wind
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
            windSpeed: wind?.speed?.value?.value,
            windDirection: wind?.direction?.degree?.value,
            visibilityMeters: response.visibility?.value.map { $0 * 1000.0 },
            pressureHPa: response.pressure?.value,
            weatherCode: code,
            cloudCoverFraction: response.cloudCover?.value,
            uvIndex: response.uvIndex?.value,
            precipitationMM: precip,
            isDay: isDay
        )
    }

    static func mapCurrent(_ response: QWeatherCurrentEnvelopeResponse) -> QWeatherCurrent? {
        guard let fields = response.now else { return nil }
        let temperature = fields.temperature?.value
        let apparent = fields.apparentTemperature?.value ?? fields.feelsLike?.value
        let wind = fields.wind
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
            humidityFraction: fields.humidity?.value,
            windSpeed: wind?.speed?.value?.value,
            windDirection: wind?.direction?.degree?.value,
            visibilityMeters: fields.visibility?.value.map { $0 * 1000.0 },
            pressureHPa: fields.pressure?.value,
            weatherCode: code,
            cloudCoverFraction: fields.cloudCover?.value,
            uvIndex: fields.uvIndex?.value,
            precipitationMM: fields.precipitation?.amount?.value?.value,
            isDay: isDay
        )
    }
}
