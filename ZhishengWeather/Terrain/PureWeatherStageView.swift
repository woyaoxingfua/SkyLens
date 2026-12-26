import SwiftUI

struct PureWeatherStageView: View {
    let site: TerrainSite
    let state: AtmosphereVisualState
    var previewStyle: TerrainMapStyle? = nil
    var previewMode: TerrainEngineMode? = nil
    var origin: Binding<TerrainOrigin> = .constant(.loading)
    @Environment(\.scenePhase) private var phase
    @AppStorage(TerrainEngineModePreference.key) private var mode = TerrainEngineModePreference().mode()
    @AppStorage(TerrainMapStyle.key) private var style = TerrainMapStyle.satellite

    private var activeMode: TerrainEngineMode {
        previewMode ?? mode
    }

    var body: some View {
        GeometryReader { proxy in
            let light = TerrainLighting(state, style: previewStyle ?? style)
            if activeMode == .b {
                // 引擎 B：单 Pass 全屏电影级分层美术（天穹/云海/4层远山/水面倒影），零拼接缝。
                CinematicLayeredScene(site: site, state: state, style: previewStyle ?? style)
                    .id(TerrainEngineMode.b)
                    .accessibilityHidden(true)
            } else if activeMode == .a {
                // 航拍只用 MapKit 自身的投影，天气通过光照和能见度表达。
                ZStack {
                    light.fog
                    if phase == .active {
                        layer(RealWorld3DMapScene.self)
                            .id(previewStyle ?? style)
                            .overlay(light.tint.opacity(light.strength))
                            .overlay(LinearGradient(
                                colors: [light.fog.opacity(light.haze * 0.65),
                                         light.fog.opacity(light.haze * 0.08)],
                                startPoint: .top, endPoint: .bottom))
                    }
                }
            } else {
                ZStack(alignment: .bottom) {
                    light.fog
                    if phase == .active {
                        DEMRelief3DScene(site: site, state: state, style: previewStyle ?? style,
                                         origin: origin)
                            .frame(height: proxy.size.height * 0.78)
                    }
                    AtmosphereRendererView(state: sky)
                }
            }
        }
        .onAppear {
            if UserDefaults.standard.object(forKey: TerrainEngineModePreference.key) == nil {
                TerrainEngineModePreference().setMode(mode)
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var sky: AtmosphereVisualState {
        var result = state
        result.terrainBlendStart = 0.45 - 0.028 * min(1, max(-1, state.cameraPitchOffsetDegrees / -16.0))
        return result
    }

    private func layer<T: TerrainSceneRendering>(_ engine: T.Type) -> T {
        T(site: site, state: state, style: previewStyle ?? style)
    }
}
