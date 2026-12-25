//
//  AtmosphereVisualState.swift
//  Core / Models  [App + Widget 共用]
//
//  Phase 1 共享大气/天体/前景气象引擎的统一视觉输入（纯值、无 I/O）。
//  三套地景引擎未来都消费这一份状态；具体 GPU 调色与噪声只使用这里的事实。
//

import Foundation

/// 某一时刻大气舞台的统一视觉状态（所有角度/强度在进入渲染器前归一）。
struct AtmosphereVisualState: Equatable, Sendable {
    var isDay: Bool = true
    /// 太阳高度角（度，地平线上为正）。
    var solarAltitudeDegrees: Double = 42
    /// 太阳方位角（度，0=北、90=东、180=南、270=西）。
    var solarAzimuthDegrees: Double = 180
    /// 月球高度/方位（度）。
    var moonAltitudeDegrees: Double = 35
    var moonAzimuthDegrees: Double = 180
    /// 月相角（弧度：0=朔/新月，π=望/满月）；与真实月龄同相位。
    var moonPhaseAngle: Double = Double.pi
    /// 照亮比例（0…1）。
    var moonIllumination: Double = 1
    /// 是否盈月（决定亮面在右还是左）。
    var moonWaxing: Bool = true
    /// WMO 天气码（用于语义派生与调试）。
    var weatherCode: Int = 0
    /// 总云量（0…1；0 = 晴空，1 = 全阴）。
    var cloudCover: Double = 0.1
    /// 液态降水强度（0…1；驱动雨丝密度/长度）。
    var rainIntensity: Double = 0
    /// 固态降水强度（0…1；驱动雪花密度/尺寸）。
    var snowIntensity: Double = 0
    /// 雷暴（云间漫射闪光）。
    var thunderstorm: Bool = false
    var windSpeed: Double = 2
    var windDirectionDegrees: Double = 90
    /// 能见度（米；nil = 缺测，按晴空视觉兜底，不伪造数值展示）。
    var visibilityMeters: Double? = nil
    /// 空气质量指数（用于低能见度暖灰雾化；nil = 未取到）。
    var aqi: Int? = nil
    /// 站点海拔（米；只参与地平线/空气透视的轻微比例，不显示数值）。
    var elevationMeters: Double? = nil
    /// 12 点归一化山脊轮廓（0…1）；只作为舞台地平线，不是地貌引擎。
    var horizonRidge: [Double] = []
    /// 陀螺仪视差（-1…1，模拟器为 0）。
    var roll: Double = 0
    var pitch: Double = 0
    /// 显式雷暴闪光强度（0…1；0 = 由渲染器按雷暴状态自行脉动）。
    var lightningFlash: Double = 0
    /// 透出下方实景的起始高度（屏幕比例），0 保留原地景。
    var terrainBlendStart: Double = 0
    /// 交互式相机偏航角偏移（度，左右环顾；默认 0）。
    var cameraYawOffsetDegrees: Double = 0
    /// 交互式相机俯仰角偏移（度，正值抬头/负值俯瞰；默认 0）。
    var cameraPitchOffsetDegrees: Double = 0
}

/// 渲染省电闸门（纯函数）：只有可见且场景/App 前台才驱动 MTKView。
enum AtmosphereRenderGate {
    static func shouldRender(isVisible: Bool,
                             sceneIsActive: Bool,
                             appIsActive: Bool) -> Bool {
        isVisible && sceneIsActive && appIsActive
    }
}
