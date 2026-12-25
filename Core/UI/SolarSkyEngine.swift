//
//  SolarSkyEngine.swift
//  Core / UI  [App + Widget 共用]
//
//  连续太阳高度角天光引擎：依据 sunrise / sunset 与任意传入时刻，
//  在「深夜星空 → 黎明破晓 → 晨间金光 → 正午晴空 → 黄金晚霞 → 蓝调时刻」
//  之间做连续 RGB 插值，并计算太阳/月亮在归一化屏幕上的弧线坐标。
//
//  Core 纪律：仅 import Foundation + SwiftUI；不调用 Date()；无 UIKit。
//

import Foundation
import SwiftUI

/// 连续天光阶段（由传入时刻与日出日落派生）。
enum SolarSkyPhase: String, CaseIterable, Sendable {
    case deepNight
    case dawn
    case morningGold
    case noonClear
    case goldenHour
    case blueHour

    /// 中文展示名（时间轴提示 / 调试）。
    var displayName: String {
        switch self {
        case .deepNight: return "深夜星空"
        case .dawn: return "黎明破晓"
        case .morningGold: return "晨间金光"
        case .noonClear: return "正午晴空"
        case .goldenHour: return "黄金晚霞"
        case .blueHour: return "蓝调时刻"
        }
    }
}

/// 某一时刻的连续天光状态（颜色 + 天体弧线坐标 + 星空强度）。
struct SolarSkyState {
    var date: Date
    var phase: SolarSkyPhase
    var isDaylight: Bool
    /// 太阳高度角（度；夜间为负）。
    var solarAltitudeDegrees: Double
    /// 白昼/夜晚进度（0…1）。
    var progress: Double
    /// 归一化屏幕坐标（0…1，左上原点；地平线约 y=0.72）。
    var sunPoint: CGPoint?
    var moonPoint: CGPoint?
    /// 顶部 → 中部 → 底部渐变色（连续插值）。
    var skyColors: [Color]
    /// 地平线光晕色。
    var horizonGlow: Color
    /// 星空透明度（0…1）。
    var starOpacity: Double
    /// 地表暗部色调。
    var groundTint: Color
}

/// 天光引擎（纯函数）。
enum SolarSkyEngine {

    /// 归一化地平线 y。
    static let horizonY: CGFloat = 0.72
    /// 弧线顶点 y。
    static let arcApexY: CGFloat = 0.15
    /// 弧线横向范围。
    static let arcMinX: CGFloat = 0.08
    static let arcMaxX: CGFloat = 0.92

    /// 计算指定时刻的连续天光状态。
    /// - Parameters:
    ///   - date: 任意时刻（当前或 24h 时间轴拖动值）。
    ///   - sunrise: 当日日出（nil → 按城市时区 6:00–18:00 做视觉兜底，不宣称真实时刻）。
    ///   - sunset: 当日日落。
    ///   - latitude: 纬度（用于太阳高度角幅度估算）。
    ///   - longitude: 经度。
    ///   - timeZone: 城市时区（无日出日落时的墙钟兜底）。
    ///   - fallbackIsDay: 无日出日落的视觉昼夜兜底。
    static func state(for date: Date,
                      sunrise: Date?,
                      sunset: Date?,
                      latitude: Double = 39.9,
                      longitude: Double = 116.4,
                      timeZone: TimeZone = .current,
                      fallbackIsDay: Bool = true) -> SolarSkyState {
        let cycle: (u: Double, isDay: Bool, progress: Double, altitude: Double)
        if let sunrise, let sunset, sunset > sunrise {
            let daylight = sunset.timeIntervalSince(sunrise)
            let nightDuration = max(24 * 3600 - daylight, 60)
            if date >= sunrise && date <= sunset {
                let p = min(max(date.timeIntervalSince(sunrise) / daylight, 0), 1)
                cycle = (0.5 * p, true, p, altitude(progress: p, isDay: true, latitude: latitude, date: date, timeZone: timeZone))
            } else {
                let nightStart: Date
                if date > sunset {
                    nightStart = sunset
                } else {
                    nightStart = sunset.addingTimeInterval(-24 * 3600)
                }
                let q = min(max(date.timeIntervalSince(nightStart) / nightDuration, 0), 1)
                cycle = (0.5 + 0.5 * q, false, q, altitude(progress: q, isDay: false, latitude: latitude, date: date, timeZone: timeZone))
            }
        } else {
            // 日出日落缺测：按城市时区墙钟做纯视觉兜底（不冒充实测太阳时刻）。
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let hour = Double(calendar.component(.hour, from: date))
                + Double(calendar.component(.minute, from: date)) / 60.0
            // 无日出日落时按目标时刻的墙钟判定昼夜。
            // `fallbackIsDay` 仅保留 API 兼容；不能用当前快照的昼夜把跨日拖动锁死。
            _ = fallbackIsDay
            if hour >= 6 && hour < 18 {
                let p = (hour - 6) / 12
                cycle = (0.5 * p, true, p, altitude(progress: p, isDay: true, latitude: latitude, date: date, timeZone: timeZone))
            } else {
                let nightHour: Double
                if hour >= 18 { nightHour = hour - 18 }
                else if hour < 6 { nightHour = hour + 6 }
                else { nightHour = (hour - 6) * 0.5 }
                let q = nightHour / 12
                cycle = (0.5 + 0.5 * q, false, q, altitude(progress: q, isDay: false, latitude: latitude, date: date, timeZone: timeZone))
            }
        }

        let phase = resolvePhase(u: cycle.u, isDay: cycle.isDay, progress: cycle.progress)
        let colors = interpolatedColors(u: cycle.u)
        let starOpacity = interpolateScalar(u: cycle.u, keyframes: starKeyframes)
        let arcPoint: CGPoint = {
            let x = arcMinX + CGFloat(cycle.progress) * (arcMaxX - arcMinX)
            let y = horizonY - CGFloat(sin(Double(cycle.progress) * .pi)) * (horizonY - arcApexY)
            return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
        }()
        return SolarSkyState(
            date: date,
            phase: phase,
            isDaylight: cycle.isDay,
            solarAltitudeDegrees: cycle.altitude,
            progress: cycle.progress,
            sunPoint: cycle.isDay ? arcPoint : nil,
            moonPoint: cycle.isDay ? nil : arcPoint,
            skyColors: colors,
            horizonGlow: interpolatedGlow(u: cycle.u),
            starOpacity: starOpacity,
            groundTint: interpolatedGround(u: cycle.u)
        )
    }

    // MARK: - 阶段判定

    private static func resolvePhase(u: Double, isDay: Bool, progress: Double) -> SolarSkyPhase {
        if !isDay {
            if u < 0.56 { return .blueHour }
            if u > 0.94 { return .dawn }
            return .deepNight
        }
        switch progress {
        case ..<0.10: return .dawn
        case ..<0.30: return .morningGold
        case ..<0.74: return .noonClear
        case ..<0.93: return .goldenHour
        default: return .blueHour
        }
    }

    // MARK: - 连续插值关键帧

    private struct RGB {
        var r: Double
        var g: Double
        var b: Double

        static func lerp(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
            let clamped = min(max(t, 0), 1)
            return RGB(r: a.r + (b.r - a.r) * clamped,
                       g: a.g + (b.g - a.g) * clamped,
                       b: a.b + (b.b - a.b) * clamped)
        }
    }

    /// 每个关键帧：位置 u（0=日出，0.5=日落，1=次日日出）、顶部/中部/底部/光晕。
    private struct Keyframe {
        let u: Double
        let top: RGB
        let mid: RGB
        let bottom: RGB
        let glow: RGB
    }

    private static let keyframes: [Keyframe] = [
        Keyframe(u: 0.00,
                 top: RGB(r: 0.16, g: 0.22, b: 0.42),
                 mid: RGB(r: 0.78, g: 0.44, b: 0.34),
                 bottom: RGB(r: 0.98, g: 0.72, b: 0.42),
                 glow: RGB(r: 1.0, g: 0.78, b: 0.46)),
        Keyframe(u: 0.10,
                 top: RGB(r: 0.20, g: 0.48, b: 0.82),
                 mid: RGB(r: 0.86, g: 0.72, b: 0.50),
                 bottom: RGB(r: 0.99, g: 0.86, b: 0.64),
                 glow: RGB(r: 1.0, g: 0.86, b: 0.56)),
        Keyframe(u: 0.27,
                 top: RGB(r: 0.16, g: 0.48, b: 0.90),
                 mid: RGB(r: 0.46, g: 0.72, b: 0.97),
                 bottom: RGB(r: 0.83, g: 0.92, b: 0.99),
                 glow: RGB(r: 1.0, g: 0.95, b: 0.80)),
        Keyframe(u: 0.43,
                 top: RGB(r: 0.18, g: 0.50, b: 0.88),
                 mid: RGB(r: 0.54, g: 0.76, b: 0.96),
                 bottom: RGB(r: 0.90, g: 0.93, b: 0.96),
                 glow: RGB(r: 1.0, g: 0.86, b: 0.62)),
        Keyframe(u: 0.50,
                 top: RGB(r: 0.18, g: 0.23, b: 0.48),
                 mid: RGB(r: 0.82, g: 0.42, b: 0.36),
                 bottom: RGB(r: 1.0, g: 0.62, b: 0.34),
                 glow: RGB(r: 1.0, g: 0.58, b: 0.32)),
        Keyframe(u: 0.56,
                 top: RGB(r: 0.09, g: 0.13, b: 0.32),
                 mid: RGB(r: 0.22, g: 0.30, b: 0.56),
                 bottom: RGB(r: 0.36, g: 0.40, b: 0.62),
                 glow: RGB(r: 0.44, g: 0.54, b: 0.86)),
        Keyframe(u: 0.68,
                 top: RGB(r: 0.03, g: 0.05, b: 0.14),
                 mid: RGB(r: 0.06, g: 0.09, b: 0.22),
                 bottom: RGB(r: 0.09, g: 0.13, b: 0.26),
                 glow: RGB(r: 0.30, g: 0.44, b: 0.78)),
        Keyframe(u: 0.88,
                 top: RGB(r: 0.03, g: 0.05, b: 0.14),
                 mid: RGB(r: 0.06, g: 0.09, b: 0.22),
                 bottom: RGB(r: 0.10, g: 0.14, b: 0.28),
                 glow: RGB(r: 0.34, g: 0.48, b: 0.82)),
        Keyframe(u: 0.96,
                 top: RGB(r: 0.10, g: 0.15, b: 0.34),
                 mid: RGB(r: 0.38, g: 0.32, b: 0.50),
                 bottom: RGB(r: 0.78, g: 0.52, b: 0.46),
                 glow: RGB(r: 0.98, g: 0.68, b: 0.48)),
        Keyframe(u: 1.00,
                 top: RGB(r: 0.16, g: 0.22, b: 0.42),
                 mid: RGB(r: 0.78, g: 0.44, b: 0.34),
                 bottom: RGB(r: 0.98, g: 0.72, b: 0.42),
                 glow: RGB(r: 1.0, g: 0.78, b: 0.46))
    ]

    private static let starKeyframes: [(u: Double, value: Double)] = [
        (0.00, 0.35), (0.06, 0.05), (0.14, 0.0), (0.45, 0.0),
        (0.52, 0.18), (0.64, 0.85), (0.80, 0.95), (0.92, 0.35), (1.00, 0.35)
    ]

    private static func bracket(_ u: Double) -> (Keyframe, Keyframe, Double) {
        let clamped = min(max(u, 0), 1)
        var lower = keyframes[0]
        var upper = keyframes[keyframes.count - 1]
        for frame in keyframes {
            if frame.u <= clamped { lower = frame }
            if frame.u >= clamped { upper = frame; break }
        }
        if upper.u <= lower.u { return (lower, upper, 0) }
        let t = (clamped - lower.u) / (upper.u - lower.u)
        return (lower, upper, t)
    }

    private static func color(_ rgb: RGB) -> Color {
        Color(red: min(max(rgb.r, 0), 1),
              green: min(max(rgb.g, 0), 1),
              blue: min(max(rgb.b, 0), 1))
    }

    private static func interpolatedColors(u: Double) -> [Color] {
        let (a, b, t) = bracket(u)
        return [
            color(RGB.lerp(a.top, b.top, t)),
            color(RGB.lerp(a.mid, b.mid, t)),
            color(RGB.lerp(a.bottom, b.bottom, t))
        ]
    }

    private static func interpolatedGlow(u: Double) -> Color {
        let (a, b, t) = bracket(u)
        return color(RGB.lerp(a.glow, b.glow, t))
    }

    private static func interpolatedGround(u: Double) -> Color {
        let (a, b, t) = bracket(u)
        let top = RGB.lerp(a.bottom, b.bottom, t)
        return Color(red: min(max(top.r * 0.32, 0), 1),
                     green: min(max(top.g * 0.34, 0), 1),
                     blue: min(max(top.b * 0.42, 0), 1))
    }

    private static func interpolateScalar(u: Double,
                                          keyframes frames: [(u: Double, value: Double)]) -> Double {
        let clamped = min(max(u, 0), 1)
        guard let first = frames.first else { return 0 }
        if clamped <= first.u { return first.value }
        for index in 0..<(frames.count - 1) {
            let a = frames[index]
            let b = frames[index + 1]
            if clamped >= a.u && clamped <= b.u {
                guard b.u > a.u else { return b.value }
                let t = (clamped - a.u) / (b.u - a.u)
                return a.value + (b.value - a.value) * t
            }
        }
        return frames.last?.value ?? 0
    }

    // MARK: - 太阳高度角近似

    private static func altitude(progress: Double,
                                 isDay: Bool,
                                 latitude: Double,
                                 date: Date,
                                 timeZone: TimeZone) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 172
        let declination = 23.44 * sin(2 * .pi * (Double(dayOfYear) - 81) / 365.0)
        let maxAltitude = max(12, 90 - abs(latitude - declination))
        if isDay {
            return sin(progress * .pi) * maxAltitude
        }
        return -sin(progress * .pi) * (90 - maxAltitude) * 0.55 - 6
    }

    // MARK: - 小组件静态天光调色（按 WMO 天气码 × 昼夜 × 深浅）

    /// 小组件/静态背景用的天气色调（仍由 weatherCode + isDay 驱动，不再忽略入参）。
    static func widgetGradient(weatherCode: Int,
                               isDay: Bool,
                               isDark: Bool) -> (colors: [Color], glow: Color, tint: Color) {
        var base: (RGB, RGB, RGB, RGB)
        if isDark {
            switch weatherCode {
            case 0, 1:
                base = (RGB(r: 0.05, g: 0.09, b: 0.22), RGB(r: 0.08, g: 0.16, b: 0.34),
                        RGB(r: 0.05, g: 0.08, b: 0.16), RGB(r: 0.98, g: 0.78, b: 0.36))
            case 2, 3, 45, 48:
                base = (RGB(r: 0.09, g: 0.13, b: 0.21), RGB(r: 0.14, g: 0.19, b: 0.29),
                        RGB(r: 0.07, g: 0.09, b: 0.15), RGB(r: 0.66, g: 0.76, b: 0.90))
            case 51...67, 80...82:
                base = (RGB(r: 0.05, g: 0.11, b: 0.22), RGB(r: 0.08, g: 0.18, b: 0.33),
                        RGB(r: 0.04, g: 0.07, b: 0.14), RGB(r: 0.28, g: 0.62, b: 0.92))
            case 71...77, 85...86:
                base = (RGB(r: 0.12, g: 0.17, b: 0.27), RGB(r: 0.19, g: 0.26, b: 0.38),
                        RGB(r: 0.08, g: 0.11, b: 0.17), RGB(r: 0.78, g: 0.90, b: 1.0))
            case 95...99:
                base = (RGB(r: 0.10, g: 0.08, b: 0.22), RGB(r: 0.18, g: 0.14, b: 0.36),
                        RGB(r: 0.06, g: 0.05, b: 0.12), RGB(r: 0.82, g: 0.66, b: 1.0))
            default:
                base = (RGB(r: 0.06, g: 0.10, b: 0.20), RGB(r: 0.10, g: 0.15, b: 0.27),
                        RGB(r: 0.05, g: 0.07, b: 0.13), RGB(r: 0.46, g: 0.66, b: 0.94))
            }
            if !isDay && weatherCode >= 0 && weatherCode <= 1 {
                base = (RGB(r: 0.03, g: 0.05, b: 0.16), RGB(r: 0.06, g: 0.09, b: 0.23),
                        RGB(r: 0.03, g: 0.04, b: 0.10), RGB(r: 0.48, g: 0.64, b: 0.98))
            }
        } else {
            switch weatherCode {
            case 0, 1:
                base = (RGB(r: 0.32, g: 0.62, b: 0.94), RGB(r: 0.63, g: 0.82, b: 0.98),
                        RGB(r: 0.88, g: 0.94, b: 0.99), RGB(r: 1.0, g: 0.86, b: 0.48))
            case 2, 3, 45, 48:
                base = (RGB(r: 0.55, g: 0.65, b: 0.78), RGB(r: 0.74, g: 0.80, b: 0.88),
                        RGB(r: 0.90, g: 0.92, b: 0.95), RGB(r: 0.96, g: 0.97, b: 1.0))
            case 51...67, 80...82:
                base = (RGB(r: 0.35, g: 0.50, b: 0.70), RGB(r: 0.56, g: 0.68, b: 0.82),
                        RGB(r: 0.81, g: 0.87, b: 0.93), RGB(r: 0.50, g: 0.76, b: 0.98))
            case 71...77, 85...86:
                base = (RGB(r: 0.62, g: 0.74, b: 0.88), RGB(r: 0.82, g: 0.89, b: 0.96),
                        RGB(r: 0.94, g: 0.97, b: 1.0), RGB(r: 1.0, g: 1.0, b: 1.0))
            case 95...99:
                base = (RGB(r: 0.32, g: 0.30, b: 0.52), RGB(r: 0.52, g: 0.48, b: 0.70),
                        RGB(r: 0.78, g: 0.74, b: 0.88), RGB(r: 1.0, g: 0.80, b: 0.42))
            default:
                base = (RGB(r: 0.45, g: 0.64, b: 0.86), RGB(r: 0.72, g: 0.82, b: 0.94),
                        RGB(r: 0.90, g: 0.94, b: 0.98), RGB(r: 0.98, g: 0.92, b: 0.74))
            }
            if !isDay && weatherCode >= 0 && weatherCode <= 1 {
                base = (RGB(r: 0.16, g: 0.20, b: 0.44), RGB(r: 0.30, g: 0.36, b: 0.62),
                        RGB(r: 0.62, g: 0.66, b: 0.86), RGB(r: 0.72, g: 0.80, b: 1.0))
            }
        }
        return ([color(base.0), color(base.1), color(base.2)],
                color(base.3),
                color(RGB.lerp(base.2, RGB(r: 0.02, g: 0.04, b: 0.08), 0.55)))
    }
}
