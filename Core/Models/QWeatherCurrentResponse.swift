//
//  QWeatherCurrentResponse.swift
//  Core / Models  [App + Widget 共用]
//
//  和风实况响应 DTO 双形态兼容：
//   · `/weather/v1/current` 实测形态：顶层直接下发现场字段；
//   · 兼容 v7 风格 `{ "now": { ... } }` 包装。
//  两种 DTO 均合成 Decodable、全字段可选（不手写 init(from:)）。
//

import Foundation

/// 实况载荷字段（直接形态与 `now` 包装形态共用）。
struct QWeatherCurrentFields: Decodable, Sendable {
    var temperature: LenientDouble?
    var apparentTemperature: LenientDouble?
    var feelsLike: LenientDouble?
    var humidity: LenientDouble?
    var wind: QWeatherResponseWind?
    var visibility: LenientDouble?
    var pressure: LenientDouble?
    var condition: QWeatherResponseCondition?
    var cloudCover: LenientDouble?
    var uvIndex: LenientDouble?
    var precipitation: QWeatherResponsePrecipitation?
    var dewPoint: LenientDouble?
    var isDay: LenientString?
    var obsTime: LenientString?

    private enum CodingKeys: String, CodingKey {
        case temperature, apparentTemperature, feelsLike, humidity, wind
        case visibility, pressure, condition, cloudCover, uvIndex
        case precipitation, dewPoint, isDay, obsTime
    }
}

/// 顶层直接形态（`/weather/v1/current/{lat}/{lon}` 实测）。
struct QWeatherCurrentDirectResponse: Decodable, Sendable {
    var temperature: LenientDouble?
    var apparentTemperature: LenientDouble?
    var feelsLike: LenientDouble?
    var humidity: LenientDouble?
    var wind: QWeatherResponseWind?
    var visibility: LenientDouble?
    var pressure: LenientDouble?
    var condition: QWeatherResponseCondition?
    var cloudCover: LenientDouble?
    var uvIndex: LenientDouble?
    var precipitation: QWeatherResponsePrecipitation?
    var dewPoint: LenientDouble?
    var isDay: LenientString?
    var obsTime: LenientString?
    var code: LenientString?

    private enum CodingKeys: String, CodingKey {
        case temperature, apparentTemperature, feelsLike, humidity, wind
        case visibility, pressure, condition, cloudCover, uvIndex
        case precipitation, dewPoint, isDay, obsTime, code
    }
}

/// `{ "now": { ... } }` 包装形态。
struct QWeatherCurrentEnvelopeResponse: Decodable, Sendable {
    var now: QWeatherCurrentFields?
    var code: LenientString?
}
