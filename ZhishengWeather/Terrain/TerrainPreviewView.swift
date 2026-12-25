#if DEBUG
import SwiftUI

/// 与正式纯净舞台共用相机、地图和大气合成。预设天气只用于验收。
struct TerrainPreviewView: View {
    private enum Sample: String, CaseIterable {
        case sunset, coast, night, storm

        var title: String {
            switch self {
            case .sunset: return "深圳晚霞"
            case .coast: return "香港海湾"
            case .night: return "香港深夜"
            case .storm: return "暴雨维港"
            }
        }

        var site: TerrainSite {
            switch self {
            case .sunset: return TerrainSite(latitude: 22.539, longitude: 114.052, relief: 115, bearing: 40)
            case .coast: return TerrainSite(latitude: 22.239, longitude: 114.193, relief: 530, bearing: 333)
            case .night: return TerrainSite(latitude: 22.281, longitude: 114.161, relief: 300, bearing: 165)
            case .storm: return TerrainSite(latitude: 22.29, longitude: 114.163, relief: 340, bearing: 170)
            }
        }

        var style: TerrainMapStyle {
            self == .sunset || self == .night ? .white : .satellite
        }

        var weather: AtmosphereVisualState {
            let scene: AtmospherePreviewScene
            switch self {
            case .sunset: scene = .goldenSunset
            case .coast: scene = .noonClear
            case .night: scene = .crescentStars
            case .storm: scene = .thunderstorm
            }
            var model = scene.model
            if self == .night {
                model.hour = 1.5
                model.moonAgeFraction = 0.72
            }
            if self == .storm { model.visibilityMeters = 1700 }
            return model.visualState()
        }
    }

    @State private var sample: Sample
    @State private var style: TerrainMapStyle
    @State private var engineMode: TerrainEngineMode
    private let clean: Bool

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let initial = arguments.compactMap(Sample.init(rawValue:)).first ?? .sunset
        _sample = State(initialValue: initial)
        _style = State(initialValue: initial.style)
        if arguments.contains("-engineB") {
            _engineMode = State(initialValue: .b)
        } else if arguments.contains("-engineC") {
            _engineMode = State(initialValue: .c)
        } else if arguments.contains("-engineA") {
            _engineMode = State(initialValue: .a)
        } else {
            _engineMode = State(initialValue: TerrainEngineModePreference().mode())
        }
        clean = arguments.contains("-terrainClean")
    }

    var body: some View {
        ZStack {
            PureWeatherStageView(site: sample.site,
                                 state: sample.weather,
                                 previewStyle: style,
                                 previewMode: engineMode)
                .ignoresSafeArea()
            if !clean {
                VStack {
                    HStack {
                        ForEach(Sample.allCases, id: \.self) { item in
                            Button {
                                sample = item
                                style = item.style
                            } label: {
                                Text(item.title).font(.system(size: 14, weight: .medium))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(.white.opacity(sample == item ? 0.25 : 0), in: Capsule())
                                    .contentShape(Rectangle())
                            }
                        }
                    }
                    Picker("地景引擎", selection: $engineMode) {
                        Text("引擎 B · 分层").tag(TerrainEngineMode.b)
                        Text("引擎 A · 航拍").tag(TerrainEngineMode.a)
                        Text("引擎 C · DEM").tag(TerrainEngineMode.c)
                    }
                    .pickerStyle(.segmented)
                    Picker("地图风格", selection: $style) {
                        ForEach(TerrainMapStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(8)
                .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 20))
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
                .padding(12)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }
}
#endif
