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

/// 实况量值兼容数值、数字字符串及 v1 预报使用的 {value, unit}。
struct QWeatherCurrentMeasurement: Decodable, Sendable {
    let value: Double?
    let unit: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let quantity = try? container.decode(QWeatherResponseQuantity.self) {
            value = quantity.value?.value
            unit = quantity.unit?.value
        } else {
            value = try container.decode(LenientDouble.self).value
            unit = nil
        }
    }
}

/// 实况载荷字段（直接形态与 `now` 包装形态共用）。
struct QWeatherCurrentFields: Decodable, Sendable {
    var temperature: QWeatherCurrentMeasurement?
    var apparentTemperature: QWeatherCurrentMeasurement?
    var feelsLike: QWeatherCurrentMeasurement?
    var humidity: QWeatherCurrentMeasurement?
    var relativeHumidity: QWeatherCurrentMeasurement?
    var windGust: QWeatherCurrentMeasurement?
    var wind: QWeatherResponseWind?
    var visibility: QWeatherCurrentMeasurement?
    var pressure: QWeatherCurrentMeasurement?
    var condition: QWeatherResponseCondition?
    var cloudCover: QWeatherCurrentMeasurement?
    var uvIndex: QWeatherCurrentMeasurement?
    var precipitation: QWeatherResponsePrecipitation?
    var dewPoint: QWeatherCurrentMeasurement?
    var isDay: LenientString?
    var obsTime: LenientString?
    var validTime: LenientString?
    var metadata: QWeatherDailyResponse.Metadata?

    private enum CodingKeys: String, CodingKey {
        case temperature, apparentTemperature, feelsLike, humidity, relativeHumidity, wind, windGust
        case visibility, pressure, condition, cloudCover, uvIndex
        case precipitation, dewPoint, isDay, validTime, metadata, obsTime
    }
}

/// 顶层直接形态（`/weather/v1/current/{lat}/{lon}` 实测）。
struct QWeatherCurrentDirectResponse: Decodable, Sendable {
    var temperature: QWeatherCurrentMeasurement?
    var apparentTemperature: QWeatherCurrentMeasurement?
    var feelsLike: QWeatherCurrentMeasurement?
    var humidity: QWeatherCurrentMeasurement?
    var relativeHumidity: QWeatherCurrentMeasurement?
    var windGust: QWeatherCurrentMeasurement?
    var wind: QWeatherResponseWind?
    var visibility: QWeatherCurrentMeasurement?
    var pressure: QWeatherCurrentMeasurement?
    var condition: QWeatherResponseCondition?
    var cloudCover: QWeatherCurrentMeasurement?
    var uvIndex: QWeatherCurrentMeasurement?
    var precipitation: QWeatherResponsePrecipitation?
    var dewPoint: QWeatherCurrentMeasurement?
    var isDay: LenientString?
    var obsTime: LenientString?
    var validTime: LenientString?
    var metadata: QWeatherDailyResponse.Metadata?
    var code: LenientString?

    private enum CodingKeys: String, CodingKey {
        case temperature, apparentTemperature, feelsLike, humidity, relativeHumidity, wind, windGust
        case visibility, pressure, condition, cloudCover, uvIndex
        case precipitation, dewPoint, isDay, validTime, metadata, obsTime, code
    }
}

/// `{ "now": { ... } }` 包装形态。
struct QWeatherCurrentEnvelopeResponse: Decodable, Sendable {
    var now: QWeatherCurrentFields?
    var code: LenientString?
}
