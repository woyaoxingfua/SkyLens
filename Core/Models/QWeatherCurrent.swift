//
//  QWeatherCurrent.swift
//  Core / Models  [App + Widget 共用]
//
//  和风天气实况领域模型（仅内存，不进缓存/共享载荷）。
//

import Foundation

/// 和风实况（映射到 WMO 码后的统一领域值，全部可选）。
struct QWeatherCurrent: Equatable, Sendable {
    var temperature: Double?
    var apparentTemperature: Double?
    /// 相对湿度（[0,1]，与和风逐日/逐时同量纲）。
    var humidityFraction: Double?
    var windSpeed: Double?
    var windDirection: Double?
    /// 能见度（米；上游 km 已换算）。
    var visibilityMeters: Double?
    var pressureHPa: Double?
    /// WMO 天气码（由和风 condition.code 宽容映射）。
    var weatherCode: Int?
    var cloudCoverFraction: Double?
    var uvIndex: Double?
    var precipitationMM: Double?
    var isDay: Bool?
    var dewPoint: Double? = nil
    var windGusts: Double? = nil
    var details: QWeatherObservation? = nil
}

struct QWeatherObservation: Codable, Equatable, Sendable {
    var validTime: String?
    var condition: String?
    var windScale: Double?
    var precipitationType: String?
    var intensity: QWeatherQuantity?
    var attributions: [String]
}
