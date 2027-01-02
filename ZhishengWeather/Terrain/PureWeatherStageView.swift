import SwiftUI

struct HomeRenderPolicy: Equatable {
    var scrolling: Bool
    var constrained: Bool

    var fps: Int { constrained || scrolling ? 0 : 15 }
    static func constrained(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        lowPower || thermal == .serious || thermal == .critical
    }
}

private struct HomeRenderKey: EnvironmentKey {
    static let defaultValue: HomeRenderPolicy? = nil
}

extension EnvironmentValues {
    var homeRenderPolicy: HomeRenderPolicy? {
        get { self[HomeRenderKey.self] }
        set { self[HomeRenderKey.self] = newValue }
    }
}

struct PureWeatherStageView: View {
    let site: TerrainSite
    let state: AtmosphereVisualState
    var previewStyle: TerrainMapStyle? = nil
    var previewMode: TerrainEngineMode? = nil
    var origin: Binding<TerrainOrigin> = .constant(.loading)
    @Environment(\.scenePhase) private var phase
    @Environment(\.homeRenderPolicy) private var homePolicy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TerrainEngineModePreference.key) private var mode = TerrainEngineModePreference().mode()
    @AppStorage(TerrainMapStyle.key) private var style = TerrainMapStyle.satellite
    @AppStorage("zs.weather.liveLandscape") private var liveLandscape = false

    private var activeMode: TerrainEngineMode {
        previewMode ?? mode
    }

    var body: some View {
        GeometryReader { proxy in
            let light = TerrainLighting(state, style: previewStyle ?? style)
            ZStack {
                if activeMode == .b && liveLandscape && previewMode == nil {
                    if phase == .active {
                        LocalLandscape(site: site, weather: state)
                            .id(SIMD2(site.latitude, site.longitude))
                            .transition(.opacity)
                    }
                } else if activeMode == .b {
                    // 引擎 B：单 Pass 全屏电影级分层美术（天穹/云海/4层远山/水面倒影），零拼接缝。
                    CinematicLayeredScene(site: site, state: state, style: previewStyle ?? style)
                        .id(TerrainEngineMode.b)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                } else if activeMode == .a {
                    if phase == .active {
                        AerialWeatherLayer(site: site, state: state, style: previewStyle ?? style)
                            .transition(.opacity)
                    }
                } else {
                    // 按太阳高度与降水/云量柔和插值山谷云海基底色，日间柔冷青灰，夜间深邃夜蓝。
                    let day = max(0.0, min(1.0, (state.solarAltitudeDegrees + 12.0) / 22.0))
                    let overcast = max(0.0, min(1.0, state.cloudCover))
                    let wet = max(0.0, min(1.0, max(state.rainIntensity, state.snowIntensity)))
                    let dayDim = 1.0 - 0.34 * wet - 0.16 * overcast
                    let valleyBase = Color(
                        red: 0.032 + (0.42 * dayDim - 0.032) * day,
                        green: 0.052 + (0.50 * dayDim - 0.052) * day,
                        blue: 0.098 + (0.58 * dayDim - 0.098) * day
                    )
                    ZStack(alignment: .bottom) {
                        // 顶部衔接大气雾色，向下沉入克制的山谷暗基底，避免山体悬空在纯色底上。
                        LinearGradient(
                            stops: [
                                .init(color: light.fog, location: 0.0),
                                .init(color: light.fog, location: 0.36),
                                .init(color: valleyBase, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        if phase == .active {
                            DEMRelief3DScene(site: site, state: state, style: previewStyle ?? style,
                                             origin: origin)
                                .frame(height: proxy.size.height * 0.78)
                        }
                        // 底部半透明云海雾带，将主峰近侧边缘柔和托入云海与底部时间轴。
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: valleyBase.opacity(0.28), location: 0.42),
                                .init(color: valleyBase.opacity(0.72), location: 0.78),
                                .init(color: valleyBase.opacity(0.92), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: proxy.size.height * 0.34)
                        .allowsHitTesting(false)
                        AtmosphereRendererView(state: sky)
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: activeMode)
        }
        .onAppear {
            if homePolicy == nil && UserDefaults.standard.object(forKey: TerrainEngineModePreference.key) == nil {
                TerrainEngineModePreference().setMode(mode)
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var sky: AtmosphereVisualState {
        SceneProjection.sky(state, site: site, mode: .c)
    }

}

struct AerialWeatherLayer: View {
    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle

    var body: some View {
        let light = TerrainLighting(state, style: style)
        let overcast = max(0.0, min(1.0, state.cloudCover))
        let wet = max(0.0, min(1.0, max(state.rainIntensity, state.snowIntensity)))
        let isNight = state.solarAltitudeDegrees < -4
        let duskWarmth = max(0.0, min(1.0, 1.0 - abs(state.solarAltitudeDegrees - 2.0) / 14.0))
            * (1.0 - overcast * 0.75) * (1.0 - wet * 0.7)
        let flash = max(0.0, min(1.0, state.lightningFlash))
        let skyTop: Color = {
            if isNight {
                return overcast > 0.55
                    ? Color(red: 0.055, green: 0.070, blue: 0.120)
                    : Color(red: 0.045, green: 0.075, blue: 0.145)
            }
            if overcast > 0.55 {
                return Color(red: 0.26, green: 0.31, blue: 0.39)
            }
            return light.fog
        }()
        let horizonGlow = Color(red: 0.96, green: 0.58, blue: 0.34)
        let azimuth = precipitation.solarAzimuthDegrees * .pi / 180

        ZStack {
            light.fog
            // 复用 MKMapView（不再挂载 .id(style)），卫星/白模热切换无黑闪。
            RealWorld3DMapScene(site: site, state: state, style: style)
                .overlay(light.tint.opacity(light.aerialTint))
                .overlay(LinearGradient(
                    colors: [light.fog.opacity(light.aerialHaze * (0.55 + 0.18 * overcast)),
                             light.fog.opacity(light.aerialHaze * 0.06)],
                    startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) {
                    // 顶部大气天穹渐隐过渡带，针对多云/阴天/晚霞平滑衔接低空航拍上缘。
                    GeometryReader { geo in
                        let bandHeight = max(140, geo.size.height * (0.28 + 0.08 * overcast))
                        ZStack(alignment: .top) {
                            LinearGradient(
                                stops: [
                                    .init(color: skyTop.opacity(0.90 + 0.06 * overcast), location: 0.0),
                                    .init(color: light.fog.opacity(0.60 + 0.16 * overcast), location: 0.44),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top, endPoint: .bottom
                            )
                            if duskWarmth > 0.02 {
                                RadialGradient(
                                    colors: [
                                        horizonGlow.opacity(0.26 * duskWarmth),
                                        horizonGlow.opacity(0.08 * duskWarmth),
                                        .clear
                                    ],
                                    center: UnitPoint(x: 0.5 + 0.36 * sin(azimuth), y: 0.22),
                                    startRadius: 8,
                                    endRadius: max(220, geo.size.width * 0.72)
                                )
                            }
                        }
                        .frame(height: bandHeight)
                    }
                    .allowsHitTesting(false)
                }
            if light.directSun > 0.01 {
                RadialGradient(colors: [.yellow.opacity(0.16 * light.directSun), .clear],
                               center: UnitPoint(x: 0.5 + 0.48 * sin(azimuth), y: 0.5 - 0.48 * cos(azimuth)),
                               startRadius: 0, endRadius: 370)
            }
            if flash > 0.01 {
                // 克制的雷暴闪电天穹散射光效。
                LinearGradient(
                    colors: [
                        Color(red: 0.78, green: 0.85, blue: 1.0).opacity(0.30 * flash),
                        Color(red: 0.68, green: 0.76, blue: 0.96).opacity(0.12 * flash),
                        .clear
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
            if state.rainIntensity > 0 || state.snowIntensity > 0 {
                AtmosphereRendererView(state: precipitation)
            }
        }
    }

    private var precipitation: AtmosphereVisualState {
        SceneProjection.sky(state, site: site, mode: .a)
    }
}
