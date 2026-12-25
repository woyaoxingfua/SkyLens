//
//  CaiyunResponse.swift
//  Core / Models  [App + Widget 共用]
//
//  彩云天气 v2.6 响应 DTO。全部字段可选 + LenientDouble 弱类型容忍：
//  缺键 / null / 类型漂移都不让整包解码失败，由 Mapper 净化。
//

import Foundation

// MARK: - 通用值

struct CaiyunRangeValue: Decodable, Sendable {
    var value: LenientDouble?
    var datetime: LenientString?
}

struct CaiyunStringValue: Decodable, Sendable {
    var value: LenientString?
    var datetime: LenientString?
}

struct CaiyunRangePoint: Decodable, Sendable {
    var max: LenientDouble?
    var min: LenientDouble?
    var datetime: LenientString?
}

struct CaiyunWind: Decodable, Sendable {
    var speed: LenientDouble?
    var direction: LenientDouble?
    var datetime: LenientString?
}

// MARK: - 实况

struct CaiyunRealtimeResponse: Decodable, Sendable {
    struct Result: Decodable, Sendable {
        var realtime: Realtime?
        var alert: AlertBlock?
    }
    struct Realtime: Decodable, Sendable {
        var temperature: LenientDouble?
        var apparent_temperature: LenientDouble?
        var skycon: LenientString?
        var humidity: LenientDouble?
        var wind: CaiyunWind?
        var visibility: LenientDouble?
        var pressure: LenientDouble?
        var cloudrate: LenientDouble?
        var precipitation: Precipitation?
        var life_index: LifeIndex?
        var air_quality: AirQuality?
    }
    struct Precipitation: Decodable, Sendable {
        struct Local: Decodable, Sendable {
            var status: LenientString?
            var intensity: LenientDouble?
            var datasource: LenientString?
        }
        var local: Local?
        var nearest: Local?
    }
    struct LifeIndex: Decodable, Sendable {
        struct Index: Decodable, Sendable {
            var index: LenientDouble?
            var desc: LenientString?
        }
        var ultraviolet: Index?
    }
    struct AirQuality: Decodable, Sendable {
        struct AQI: Decodable, Sendable {
            var chn: LenientDouble?
            var usa: LenientDouble?
        }
        var aqi: AQI?
        var pm25: LenientDouble?
        var pm10: LenientDouble?
        var o3: LenientDouble?
        var no2: LenientDouble?
        var so2: LenientDouble?
        var co: LenientDouble?
    }
    struct AlertBlock: Decodable, Sendable {
        var status: LenientString?
        var content: [CaiyunAlertItem]?
    }
    var status: LenientString?
    var result: Result?
}

// MARK: - 分钟级降水

struct CaiyunMinutelyResponse: Decodable, Sendable {
    struct Result: Decodable, Sendable {
        var minutely: Minutely?
    }
    struct Minutely: Decodable, Sendable {
        var datasource: LenientString?
        var description: LenientString?
        /// 每分钟降水强度（mm/h），通常 121 条。
        var precipitation_2h: [LenientDouble?]?
        var precipitation: [LenientDouble?]?
        var probability: [LenientDouble?]?
    }
    var status: LenientString?
    var result: Result?
}

// MARK: - 逐时

struct CaiyunHourlyResponse: Decodable, Sendable {
    struct Result: Decodable, Sendable {
        var hourly: Hourly?
    }
    struct Hourly: Decodable, Sendable {
        var temperature: [CaiyunRangeValue?]?
        var apparent_temperature: [CaiyunRangeValue?]?
        var skycon: [CaiyunStringValue?]?
        var precipitation: [CaiyunRangeValue?]?
        var wind: [CaiyunWind?]?
        var humidity: [CaiyunRangeValue?]?
        var cloudrate: [CaiyunRangeValue?]?
        var visibility: [CaiyunRangeValue?]?
        var pressure: [CaiyunRangeValue?]?
        var precipitation_probability: [CaiyunRangeValue?]?
    }
    var status: LenientString?
    var result: Result?
}

// MARK: - 逐日

struct CaiyunDailyResponse: Decodable, Sendable {
    struct Result: Decodable, Sendable {
        var daily: Daily?
    }
    struct Daily: Decodable, Sendable {
        var temperature: [CaiyunRangePoint?]?
        var apparent_temperature: [CaiyunRangePoint?]?
        var skycon: [CaiyunStringValue?]?
        var precipitation: [CaiyunRangeValue?]?
        var wind: [CaiyunWind?]?
        var humidity: [CaiyunRangeValue?]?
        var cloudrate: [CaiyunRangeValue?]?
        var visibility: [CaiyunRangeValue?]?
        var pressure: [CaiyunRangeValue?]?
        var astro: Astro?
    }
    struct Astro: Decodable, Sendable {
        struct Event: Decodable, Sendable {
            var time: LenientString?
        }
        struct Sun: Decodable, Sendable {
            var sunrise: Event?
            var sunset: Event?
        }
        var sun: Sun?
    }
    var status: LenientString?
    var result: Result?
}

// MARK: - 预警

struct CaiyunAlertItem: Decodable, Sendable {
    var alertId: LenientString?
    var title: LenientString?
    var description: LenientString?
    var code: LenientString?
    var source: LenientString?
    var pubTime: LenientString?
    var startTime: LenientString?
    var endTime: LenientString?
    var locationKey: LenientString?
    var status: LenientString?

    private enum CodingKeys: String, CodingKey {
        case alertId, title, description, code, source
        case pubTime, startTime, endTime, locationKey, status
    }
}

struct CaiyunAlertResponse: Decodable, Sendable {
    struct Result: Decodable, Sendable {
        var alert: Alert?
    }
    struct Alert: Decodable, Sendable {
        var status: LenientString?
        var content: [CaiyunAlertItem]?
    }
    var status: LenientString?
    var result: Result?
}
