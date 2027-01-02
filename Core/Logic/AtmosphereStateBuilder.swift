//
//  AtmosphereStateBuilder.swift
//  Core / Logic  [App + Widget 共用]
//
//  由真实快照/时刻派生 AtmosphereVisualState。太阳位置用低精度天文公式，
//  月相/月龄复用 MoonCalculator（真实朔望月），所有输入显式注入。
//
//  Core 纪律：仅 import Foundation；无 Date() / I/O / UIKit。
//

import Foundation

enum AtmosphereStateBuilder {

    // MARK: - 入口

    /// 从天气快照与目标时刻派生统一视觉状态。
    static func state(snapshot: WeatherSnapshot,
                      date: Date,
                      timeZone: TimeZone,
                      aqi: Int? = nil,
                      terrain: TerrainProfile? = nil,
                      roll: Double = 0,
                      pitch: Double = 0,
                      cloudCoverOverride: Double? = nil,
                      rainOverride: Double? = nil,
                      snowOverride: Double? = nil,
                      thunderOverride: Bool? = nil,
                      moonAgeFractionOverride: Double? = nil,
                      lightningFlash: Double = 0) -> AtmosphereVisualState {
        let latitude = snapshot.location.latitude
        let longitude = snapshot.location.longitude
        let solar = solarPosition(for: date,
                                  latitude: latitude,
                                  longitude: longitude,
                                  timeZone: timeZone)
        let ageFraction: Double
        let illumination: Double
        if let override = moonAgeFractionOverride {
            ageFraction = normalizedFraction(override)
            illumination = (1 - cos(2 * Double.pi * ageFraction)) / 2
        } else {
            ageFraction = normalizedFraction(MoonCalculator.age(for: date)
                                              / MoonCalculator.synodicMonth)
            illumination = MoonCalculator.illumination(for: date)
        }
        let moon = moonPosition(for: date,
                                latitude: latitude,
                                longitude: longitude,
                                timeZone: timeZone,
                                ageFraction: ageFraction)
        let code = snapshot.weatherCode
        let cloud = cloudCoverOverride
            ?? snapshot.cloudCover.map { clamp($0 / 100.0, 0, 1) }
            ?? defaultCloudCover(for: code)
        let rain = rainOverride ?? rainSignal(code: code, millimeters: snapshot.rain ?? snapshot.showers)
        let snow = snowOverride ?? defaultSnow(for: code)
        let thunder = thunderOverride ?? (95...99).contains(code)
        let ridge = terrain?.ridgeProfile
            ?? TerrainProfileEngine.ridgeProfile(type: .urbanPlain,
                                                  relief: nil,
                                                  latitude: latitude,
                                                  longitude: longitude)
        let visible = snapshot.visibility.flatMap { value -> Double? in
            value.isFinite && value > 0 ? value : nil
        }
        let elevation = snapshot.elevation.flatMap { value -> Double? in
            value.isFinite ? value : nil
        }
        return AtmosphereVisualState(
            isDay: solar.altitude > -0.5,
            solarAltitudeDegrees: solar.altitude,
            solarAzimuthDegrees: solar.azimuth,
            moonAltitudeDegrees: moon.altitude,
            moonAzimuthDegrees: moon.azimuth,
            moonPhaseAngle: 2 * Double.pi * ageFraction,
            moonIllumination: clamp(illumination, 0, 1),
            moonWaxing: ageFraction < 0.5,
            weatherCode: code,
            cloudCover: clamp(cloud, 0, 1),
            rainIntensity: clamp(rain, 0, 1),
            snowIntensity: clamp(snow, 0, 1),
            thunderstorm: thunder,
            windSpeed: clamp(snapshot.windSpeed ?? 2, 0, 30),
            windDirectionDegrees: normalizedDegrees(snapshot.windDirection ?? 90),
            visibilityMeters: visible,
            aqi: aqi.map { max(0, $0) },
            elevationMeters: elevation,
            horizonRidge: normalizedRidge(ridge),
            roll: clamp(roll, -1, 1),
            pitch: clamp(pitch, -1, 1),
            lightningFlash: clamp(lightningFlash, 0, 1)
        )
    }

    /// 加载中/无快照时的中性舞台（只用于过渡，不冒充真实天气数据）。
    static func clearState(date: Date,
                           latitude: Double = 39.9042,
                           longitude: Double = 116.4074,
                           timeZone: TimeZone = .current) -> AtmosphereVisualState {
        let solar = solarPosition(for: date,
                                  latitude: latitude,
                                  longitude: longitude,
                                  timeZone: timeZone)
        let fraction = normalizedFraction(MoonCalculator.age(for: date)
                                          / MoonCalculator.synodicMonth)
        let moon = moonPosition(for: date,
                                latitude: latitude,
                                longitude: longitude,
                                timeZone: timeZone,
                                ageFraction: fraction)
        return AtmosphereVisualState(
            isDay: solar.altitude > -0.5,
            solarAltitudeDegrees: solar.altitude,
            solarAzimuthDegrees: solar.azimuth,
            moonAltitudeDegrees: moon.altitude,
            moonAzimuthDegrees: moon.azimuth,
            moonPhaseAngle: 2 * Double.pi * fraction,
            moonIllumination: MoonCalculator.illumination(for: date),
            moonWaxing: fraction < 0.5,
            weatherCode: 1,
            cloudCover: 0.12,
            windSpeed: 2,
            windDirectionDegrees: 90,
            horizonRidge: normalizedRidge(
                TerrainProfileEngine.ridgeProfile(type: .urbanPlain,
                                                   relief: nil,
                                                   latitude: latitude,
                                                   longitude: longitude))
        )
    }

    // MARK: - 天文（低精度但真实相位/昼夜）

    /// 太阳高度角/方位角（NOAA 低精度近似；只用于视觉，不替代专业历表）。
    static func solarPosition(for date: Date,
                              latitude: Double,
                              longitude: Double,
                              timeZone: TimeZone) -> (altitude: Double, azimuth: Double) {
        let calendar = calendar(in: timeZone)
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 172
        let declinationDeg = -23.44 * cos(2 * Double.pi * (Double(dayOfYear) + 10) / 365.24)
        let localTime = Double(calendar.component(.hour, from: date))
            + Double(calendar.component(.minute, from: date)) / 60
            + Double(calendar.component(.second, from: date)) / 3600
        let offsetHours = Double(timeZone.secondsFromGMT(for: date)) / 3600
        let solarTime = localTime + (longitude - 15 * offsetHours) / 15
        let hourAngleDeg = (solarTime - 12) * 15
        return horizontalCoordinates(latitude: latitude,
                                     declinationDegrees: declinationDeg,
                                     hourAngleDegrees: hourAngleDeg)
    }

    /// 月球高度角/方位角（低精度近似；相位角本身来自真实月龄）。
    static func moonPosition(for date: Date,
                             latitude: Double,
                             longitude: Double,
                             timeZone: TimeZone,
                             ageFraction: Double) -> (altitude: Double, azimuth: Double) {
        let calendar = calendar(in: timeZone)
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 172
        let solarDeclination = -23.44 * cos(2 * Double.pi * (Double(dayOfYear) + 10) / 365.24)
        let localTime = Double(calendar.component(.hour, from: date))
            + Double(calendar.component(.minute, from: date)) / 60
            + Double(calendar.component(.second, from: date)) / 3600
        let offsetHours = Double(timeZone.secondsFromGMT(for: date)) / 3600
        let solarTime = localTime + (longitude - 15 * offsetHours) / 15
        let solarHourAngle = (solarTime - 12) * 15
        let fraction = normalizedFraction(ageFraction)
        let moonHourAngle = solarHourAngle - fraction * 360
        let moonDeclination = solarDeclination * cos(2 * Double.pi * fraction)
        return horizontalCoordinates(latitude: latitude,
                                     declinationDegrees: moonDeclination,
                                     hourAngleDegrees: moonHourAngle)
    }

    // MARK: - 默认天气派生

    static func defaultCloudCover(for code: Int) -> Double {
        switch code {
        case 0, 1: return 0.08
        case 2: return 0.38
        case 3, 45, 48: return 0.78
        case 51...67, 80...82: return 0.86
        case 71...77, 85...86: return 0.82
        case 95...99: return 0.94
        default: return 0.25
        }
    }

    // Render measured liquid amounts only for a matching rain phenomenon.
    // Hourly accumulation and probability alone cannot establish current rain.
    static func rainSignal(code: Int, millimeters: Double?) -> Double {
        let base = defaultRain(for: code)
        guard base > 0, let amount = millimeters, amount.isFinite, amount > 0 else { return base }
        return min(1, 0.55 * base + 0.45 * min(1, sqrt(amount / 6)))
    }

    static func defaultRain(for code: Int) -> Double {
        switch code {
        case 51...57: return 0.24
        case 58...60: return 0.36
        case 61, 80: return 0.45
        case 62, 81: return 0.60
        case 63, 66, 82: return 0.78
        case 64, 65: return 0.90
        case 67: return 0.58
        case 95: return 0.56
        case 96: return 0.76
        case 97...99: return 0.92
        default: return 0
        }
    }

    static func defaultSnow(for code: Int) -> Double {
        switch code {
        case 71: return 0.32
        case 73: return 0.55
        case 75: return 0.78
        case 77: return 0.64
        case 85: return 0.56
        case 86: return 0.84
        default: return 0
        }
    }

    // MARK: - Private

    private static func horizontalCoordinates(latitude: Double,
                                               declinationDegrees: Double,
                                               hourAngleDegrees: Double)
        -> (altitude: Double, azimuth: Double) {
        let latitudeRad = latitude * .pi / 180
        let declinationRad = declinationDegrees * .pi / 180
        let hourAngleRad = hourAngleDegrees * .pi / 180
        let sinAltitude = sin(latitudeRad) * sin(declinationRad)
            + cos(latitudeRad) * cos(declinationRad) * cos(hourAngleRad)
        let altitude = asin(clamp(sinAltitude, -1, 1)) * 180 / .pi
        let azimuth = atan2(sin(hourAngleRad),
                            cos(hourAngleRad) * sin(latitudeRad)
                                - tan(declinationRad) * cos(latitudeRad)) * 180 / .pi + 180
        return (altitude, normalizedDegrees(azimuth))
    }

    private static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func normalizedFraction(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let wrapped = value - floor(value)
        return wrapped < 0 ? wrapped + 1 : wrapped
    }

    private static func normalizedDegrees(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let wrapped = value.truncatingRemainder(dividingBy: 360)
        return wrapped < 0 ? wrapped + 360 : wrapped
    }

    private static func normalizedRidge(_ source: [Double]) -> [Double] {
        let count = TerrainProfileEngine.ridgePointCount
        var result = source.prefix(count).map { clamp($0, 0, 1) }
        if result.count < count {
            result.append(contentsOf: Array(repeating: 0.08,
                                            count: count - result.count))
        }
        return result
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        guard value.isFinite else { return low }
        return min(max(value, low), high)
    }
}
