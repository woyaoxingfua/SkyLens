import SwiftUI

struct TerrainCameraPlan: Equatable {
    let latitude, longitude, distance, pitch, heading: Double

    init(latitude: Double, longitude: Double, relief: Double, elevation: Double,
         bearing: Double, roll: Double, tilt: Double) {
        func finite(_ x: Double) -> Double { x.isFinite ? x : 0 }
        func wrap(_ angle: Double) -> Double {
            let r = angle.truncatingRemainder(dividingBy: 360)
            return r < 0 ? r + 360 : r
        }
        let x = min(1, max(0, finite(relief) / 1200, finite(elevation) / 2500))
        let mountain = x * x * (3 - 2 * x)
        distance = 1100 + 4400 * mountain
        // 量化微小抖动，避免静止设备持续重置 MapKit 相机。
        heading = wrap(finite(bearing) + (max(-1, min(1, finite(roll))) * 50).rounded() / 10)
        pitch = min(74, max(70, 73 - mountain * 2 + (finite(tilt) * 15).rounded() / 10))
        let rad = Double.pi / 180
        let lat = max(-85, min(85, finite(latitude))) * rad
        let a = distance * (0.15 + mountain * 0.18) / 6371000
        let h = heading * rad
        let sine = sin(lat) * cos(a) + cos(lat) * sin(a) * cos(h)
        let delta = atan2(sin(h) * sin(a) * cos(lat), cos(a) - sin(lat) * sine)
        self.latitude = max(-85, min(85, asin(min(1, max(-1, sine))) / rad))
        self.longitude = wrap(finite(longitude) + delta / rad + 180) - 180
    }
}

/// 地面光照始终使用地理方位。天空和屏幕降水只在投影时转为相机相对方位。
enum SceneProjection {
    static func sky(_ state: AtmosphereVisualState, site: TerrainSite, mode: TerrainEngineMode) -> AtmosphereVisualState {
        var output = state
        let roll = mode == .a ? 0 : min(1, max(-1, state.roll)) * 5
        let heading = site.bearing + state.cameraYawOffsetDegrees + roll
        output.solarAzimuthDegrees -= heading
        output.moonAzimuthDegrees -= heading
        output.windDirectionDegrees -= heading
        switch mode {
        case .a: output.terrainBlendStart = 0.001
        case .b: output.terrainBlendStart = site.terrainType == .urbanPlain ? -1 : 0
        case .c: output.terrainBlendStart = 0.45 - 0.028 * min(1, max(-1, state.cameraPitchOffsetDegrees / -16))
        }
        return output
    }
}

struct TerrainLighting {
    let tint, fog: Color
    let strength, haze, directSun, aerialTint, aerialHaze: Double

    init(_ state: AtmosphereVisualState, style: TerrainMapStyle = .satellite) {
        func unit(_ x: Double) -> Double { max(0, min(1, x)) }
        let day = unit((state.solarAltitudeDegrees + 12) / 22)
        let warm = unit(1 - abs(state.solarAltitudeDegrees - 3) / 15)
        let dust = unit(Double(state.aqi ?? 0) / 250)
        let mist = unit(1 - (state.visibilityMeters ?? 24000) / 18000)
        let wet = max(state.rainIntensity, state.snowIntensity)
        let overcast = unit(state.cloudCover)
        directSun = day * (1 - overcast) * (1 - wet) * (1 - mist) * (1 - dust)
        // 标准地图已有原生夜色，卫星影像则需要压暗白天的地表纹理。
        let night = style == .white ? 0.26 : 0.61
        let exposure = 0.035 + night * (1 - day) + 0.16 * warm
        strength = min(0.84, exposure + 0.20 * wet + 0.08 * dust + 0.16 * overcast * day)
        haze = min(0.93, strength + 0.10 + 0.28 * mist + 0.16 * dust + 0.08 * overcast)
        // 夜景保留卫星纹理。能见度低时再提升远处散射。
        aerialTint = min(0.68, strength) * (0.67 + 0.33 * day)
        aerialHaze = haze * (0.55 + 0.45 * max(day, mist))
        let gold = warm * (1 - wet) * (1 - overcast)
        tint = Color(red: 0.015 + 0.46 * gold + 0.08 * day, green: 0.032 + 0.105 * gold + 0.12 * day,
                     blue: 0.095 + 0.15 * day)
        let light = day * (1 - 0.62 * wet) * (1 - 0.25 * overcast)
        let nightAir = (1 - day) * (1 - 0.45 * warm)
        fog = Color(red: 0.035 + 0.105 * nightAir + light * (0.59 + dust * 0.12) + gold * 0.52,
                    green: 0.053 + 0.161 * nightAir + light * 0.69 + gold * 0.035,
                    blue: 0.11 + 0.20 * nightAir + light * (0.73 - dust * 0.17) - gold * 0.22)
    }
}
