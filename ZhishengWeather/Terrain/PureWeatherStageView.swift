import SwiftUI

struct PureWeatherStageView: View {
    let site: TerrainSite
    let state: AtmosphereVisualState
    var previewStyle: TerrainMapStyle? = nil
    var previewMode: TerrainEngineMode? = nil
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
            } else {
                ZStack(alignment: .bottom) {
                    light.fog
                    if phase == .active {
                        let isAerial = activeMode == .a
                        let isDEM = activeMode == .c
                        terrain
                            .id(activeMode)
                            .accessibilityHidden(true)
                            .frame(height: proxy.size.height * (isAerial ? 0.78 : 0.56))
                            .mask {
                                LinearGradient(stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black.opacity(0.28), location: isAerial ? 0.10 : 0.12),
                                    .init(color: .black.opacity(0.78), location: isAerial ? 0.20 : 0.22),
                                    .init(color: .black, location: isAerial ? 0.28 : 0.30)
                                ], startPoint: .top, endPoint: .bottom)
                            }
                            .overlay {
                                LinearGradient(stops: [
                                    .init(color: light.fog.opacity(isDEM ? 0.50 : 0.82), location: 0.0),
                                    .init(color: light.fog.opacity(light.haze * (isDEM ? 0.20 : 0.42)), location: isAerial ? 0.22 : 0.30),
                                    .init(color: light.tint.opacity(light.strength * (isDEM ? 0.18 : 0.38)), location: 0.92)
                                ], startPoint: .top, endPoint: .bottom)
                            }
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
        // 引擎 A 俯视建筑顶面 → 真实地平线偏高（天空约占 30%）；
        // 引擎 C 低机位观山 → 地平线接近屏幕中部（天空约占 48%）。
        result.terrainBlendStart = activeMode == .a ? 0.27 : 0.48
        return result
    }

    @ViewBuilder private var terrain: some View {
        switch activeMode {
        case .a:
            layer(RealWorld3DMapScene.self)
        case .b:
            layer(CinematicLayeredScene.self)
        case .c:
            layer(DEMRelief3DScene.self)
        }
    }

    private func layer<T: TerrainSceneRendering>(_ engine: T.Type) -> T {
        T(site: site, state: state, style: previewStyle ?? style)
    }
}
