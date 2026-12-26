//
//  DomesticWeatherData.swift
//  Core / Models  [App + Widget 共用]
//
//  国内高精度源（彩云 / 和风）统一注入形态：由 App 层适配器构造后交给
//  Core 的 PrimarySourceRouter 做按能力分片融合。Core 不读取任何凭据。
//

import Foundation

/// 国内源实况核心字段（全部可选：缺测保持 nil，绝不合成 0）。
struct DomesticRealtime: Codable, Equatable, Sendable {
    var temperature: Double? = nil
    var apparentTemperature: Double? = nil
    var weatherCode: Int? = nil
    var humidity: Int? = nil
    var windSpeed: Double? = nil
    var windDirection: Double? = nil
    /// 能见度（米）。
    var visibility: Double? = nil
    var pressureMSL: Double? = nil
    /// 空气质量指数（国内源下发的 us/chn AQI；仅作主屏覆盖）。
    var aqi: Int? = nil
    var isDay: Bool? = nil
    /// 此刻降水量（mm）。
    var precipitation: Double? = nil
    var uvIndex: Double? = nil
    /// 云量（%）。
    var cloudCover: Double? = nil
    var dewPoint: Double? = nil
    var windGusts: Double? = nil
    var qWeatherObservation: QWeatherObservation? = nil
}

/// 一个国内高精度源本次成功返回的全部能力分片。
struct DomesticWeatherData: Equatable, Sendable {
    var sourceID: SourceID
    var realtime: DomesticRealtime? = nil
    var minutely: [MinutelyPrecipitationPoint]? = nil
    var hourly: [HourlyPoint]? = nil
    var daily: [DailyForecast]? = nil
    var warnings: [OfficialWarningItem]? = nil
    var attributions: [String] = []
    var fetchedAt: Date
}

/// 国内首选高精度源偏好（设置页持久化为 rawValue）。
enum DomesticSourcePreference: String, Codable, CaseIterable, Sendable {
    case automatic
    case openMeteo
    case caiyun
    case qWeather = "qweather"

    var displayName: String {
        switch self {
        case .automatic: return "自动"
        case .openMeteo: return "Open-Meteo"
        case .caiyun: return "彩云天气"
        case .qWeather: return "和风天气"
        }
    }
}
