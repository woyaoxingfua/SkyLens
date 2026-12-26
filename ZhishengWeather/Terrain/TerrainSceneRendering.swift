import SwiftUI

enum TerrainMapStyle: String, CaseIterable {
    case satellite, white
    static let key = "zs.weather.sceneEngine.mapStyle"
    var title: String { self == .satellite ? "卫星实景" : "3D 白模" }
}

struct TerrainSite: Equatable {
    let latitude: Double
    let longitude: Double
    var relief: Double = 0
    var elevation: Double = 0
    var bearing: Double = 0
    var terrainType: TerrainType? = nil
}

@MainActor
protocol TerrainSceneRendering: View {
    static var mode: TerrainEngineMode { get }
    init(site: TerrainSite, state: AtmosphereVisualState, style: TerrainMapStyle)
}

struct TerrainStylePicker: View {
    @AppStorage(TerrainMapStyle.key) var style = TerrainMapStyle.satellite
    var body: some View {
        Picker("实景风格", selection: $style) {
            ForEach(TerrainMapStyle.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}

struct TerrainEnginePicker: View {
    @AppStorage(TerrainEngineModePreference.key) private var mode = TerrainEngineModePreference().mode()
    var body: some View {
        Picker("地景引擎", selection: $mode) {
            Text("电影分层美术").tag(TerrainEngineMode.b)
            Text("3D 实景航拍").tag(TerrainEngineMode.a)
            Text("DEM 物理浮雕").tag(TerrainEngineMode.c)
        }
    }
}
