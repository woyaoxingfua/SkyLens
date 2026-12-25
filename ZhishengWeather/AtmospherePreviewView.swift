//
//  AtmospherePreviewView.swift
//  ZhishengWeather（Debug 构建专用）
//
//  Phase 1 轻量大气场景预览/调参页：
//  快速切换 5 个验收场景，并可实时调时刻、月相、云量、雨雪、风速、能见度。
//  Release 构建不包含本页；支持 `-atmospherePreview -atmosphereScene <id> -atmosphereClean` 直达。
//

#if DEBUG
import SwiftUI

// MARK: - 预览状态模型

struct AtmospherePreviewModel: Equatable {
    var hour: Double = 12.5
    var moonAgeFraction: Double = 0.5
    var cloudCover: Double = 0.08
    var rainIntensity: Double = 0
    var snowIntensity: Double = 0
    var windSpeed: Double = 2
    var windDirectionDegrees: Double = 110
    var visibilityMeters: Double = 24000
    var aqi: Double = 30
    var thunderstorm: Bool = false
    var lightningFlash: Double = 0
    var ridgeProfile: [Double] = [
        0.09, 0.15, 0.11, 0.19, 0.25, 0.17,
        0.13, 0.20, 0.15, 0.11, 0.09, 0.06
    ]

    private static let previewTimeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

    private static func previewDate(hour: Double) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = previewTimeZone
        let clamped = min(max(hour, 0), 23.999)
        let wholeHour = Int(clamped)
        let minute = Int((clamped - Double(wholeHour)) * 60)
        return calendar.date(from: DateComponents(year: 2026,
                                                   month: 12,
                                                   day: 23,
                                                   hour: wholeHour,
                                                   minute: minute)) ?? Date()
    }

    func visualState() -> AtmosphereVisualState {
        let date = Self.previewDate(hour: hour)
        let code: Int
        if thunderstorm {
            code = 99
        } else if snowIntensity > 0.02 {
            code = snowIntensity > 0.55 ? 75 : 71
        } else if rainIntensity > 0.02 {
            code = rainIntensity > 0.65 ? 65 : 61
        } else {
            code = cloudCover > 0.55 ? 3 : (cloudCover > 0.20 ? 2 : 1)
        }
        var snapshot = WeatherSnapshot(
            location: LocationInfo(name: "深圳市",
                                   latitude: 22.5431,
                                   longitude: 114.0579,
                                   isFallback: false,
                                   country: "中国",
                                   administrativeArea: "广东省",
                                   locality: "深圳市",
                                   subLocality: "南山区",
                                   street: "科技南路15号"),
            temperature: 22,
            apparentTemperature: 22,
            weatherCode: code,
            windSpeed: windSpeed,
            windDirection: windDirectionDegrees,
            humidity: 60,
            isDay: hour >= 6 && hour < 18,
            hourly: [],
            dailyHigh: 25,
            dailyLow: 16,
            daily: nil,
            cloudCover: cloudCover * 100,
            fetchedAt: date
        )
        snapshot.visibility = visibilityMeters
        snapshot.elevation = 47
        let terrain = TerrainProfile(type: .mountainCity,
                                      ridgeProfile: ridgeProfile,
                                      elevationMeters: 47,
                                      tagText: "预览 · 47m",
                                      localRelief: 320,
                                      isCoastal: true)
        return AtmosphereStateBuilder.state(
            snapshot: snapshot,
            date: date,
            timeZone: Self.previewTimeZone,
            aqi: Int(aqi.rounded()),
            terrain: terrain,
            cloudCoverOverride: cloudCover,
            rainOverride: rainIntensity,
            snowOverride: snowIntensity,
            thunderOverride: thunderstorm,
            moonAgeFractionOverride: moonAgeFraction,
            lightningFlash: lightningFlash
        )
    }
}

// MARK: - 五个验收场景

enum AtmospherePreviewScene: String, CaseIterable, Identifiable {
    case noonClear = "noon"
    case goldenSunset = "sunset"
    case crescentStars = "crescent"
    case fullMoonCloudy = "fullMoonCloudy"
    case thunderstorm = "storm"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .noonClear: return "正午晴空"
        case .goldenSunset: return "黄金晚霞"
        case .crescentStars: return "残月星空"
        case .fullMoonCloudy: return "满月多云"
        case .thunderstorm: return "暴雨雷电"
        }
    }

    var model: AtmospherePreviewModel {
        var model = AtmospherePreviewModel()
        switch self {
        case .noonClear:
            model.hour = 12.5
            model.moonAgeFraction = 0.40
            model.cloudCover = 0.25
            model.windSpeed = 2.4
            model.windDirectionDegrees = 110
            model.visibilityMeters = 26000
            model.aqi = 26
        case .goldenSunset:
            model.hour = 17.5
            model.moonAgeFraction = 0.40
            model.cloudCover = 0.36
            model.windSpeed = 4.8
            model.windDirectionDegrees = 248
            model.visibilityMeters = 18000
            model.aqi = 52
            model.ridgeProfile = [
                0.10, 0.13, 0.18, 0.13, 0.24, 0.34,
                0.27, 0.18, 0.23, 0.15, 0.11, 0.06
            ]
        case .crescentStars:
            model.hour = 5.55
            model.moonAgeFraction = 0.86
            model.cloudCover = 0.055
            model.windSpeed = 1.8
            model.windDirectionDegrees = 70
            model.visibilityMeters = 30000
            model.aqi = 16
            model.ridgeProfile = [
                0.08, 0.12, 0.09, 0.16, 0.11, 0.18,
                0.10, 0.14, 0.08, 0.07, 0.08, 0.05
            ]
        case .fullMoonCloudy:
            model.hour = 22.0
            model.moonAgeFraction = 0.50
            model.cloudCover = 0.48
            model.windSpeed = 5.2
            model.windDirectionDegrees = 125
            model.visibilityMeters = 16000
            model.aqi = 28
            model.ridgeProfile = [
                0.10, 0.16, 0.12, 0.22, 0.30, 0.20,
                0.16, 0.23, 0.17, 0.12, 0.09, 0.06
            ]
        case .thunderstorm:
            model.hour = 15.0
            model.moonAgeFraction = 0.30
            model.cloudCover = 0.95
            model.rainIntensity = 0.86
            model.windSpeed = 12.5
            model.windDirectionDegrees = 232
            model.visibilityMeters = 3200
            model.aqi = 76
            model.thunderstorm = true
            model.lightningFlash = 0.78
            model.ridgeProfile = [
                0.08, 0.14, 0.10, 0.18, 0.26, 0.20,
                0.14, 0.21, 0.15, 0.11, 0.09, 0.06
            ]
        }
        return model
    }
}

// MARK: - 直达参数

struct AtmospherePreviewLaunch: Equatable {
    let scene: AtmospherePreviewScene
    let clean: Bool

    static func resolve(arguments: [String]) -> AtmospherePreviewLaunch? {
        guard arguments.contains("-atmospherePreview") else { return nil }
        var scene: AtmospherePreviewScene = .noonClear
        if let index = arguments.firstIndex(of: "-atmosphereScene"),
           arguments.indices.contains(index + 1),
           let parsed = AtmospherePreviewScene.allCases.first(where: {
               $0.rawValue == arguments[index + 1]
           }) {
            scene = parsed
        }
        return AtmospherePreviewLaunch(scene: scene,
                                       clean: arguments.contains("-atmosphereClean"))
    }
}

// MARK: - 预览视图

@MainActor
struct AtmospherePreviewView: View {
    @State private var scene: AtmospherePreviewScene
    @State private var model: AtmospherePreviewModel
    @State private var cleanShot: Bool
    @State private var showControls: Bool

    init(initialScene: AtmospherePreviewScene, cleanShot: Bool = false) {
        _scene = State(initialValue: initialScene)
        _model = State(initialValue: initialScene.model)
        _cleanShot = State(initialValue: cleanShot)
        _showControls = State(initialValue: !cleanShot)
    }

    var body: some View {
        ZStack(alignment: .top) {
            AtmosphereRendererView(state: model.visualState())
                .ignoresSafeArea()

            if !cleanShot {
                overlayControls
            }
        }
        .background(Color.black)
    }

    private var overlayControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("大气场景预览")
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(scene.title) · Metal 实时渲染")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                }
                Spacer(minLength: 8)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                } label: {
                    Text(showControls ? "收起调参" : "展开调参")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(minWidth: 100, minHeight: 44)
                        .background(.white.opacity(0.22), in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 18))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AtmospherePreviewScene.allCases) { item in
                        Button {
                            scene = item
                            model = item.model
                        } label: {
                            Text(item.title)
                                .font(.system(size: 12, weight: scene == item ? .semibold : .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .background(
                                    scene == item
                                        ? Color.white.opacity(0.26)
                                        : Color.black.opacity(0.20),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(.white.opacity(scene == item ? 0.55 : 0.16),
                                                lineWidth: 0.7)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
            }

            Spacer(minLength: 0)

            if showControls {
                controlPanel
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var controlPanel: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                previewSlider("时刻", value: $model.hour, range: 0...24, suffix: "时")
                previewSlider("月龄", value: $model.moonAgeFraction, range: 0...1, suffix: "")
            }
            HStack(spacing: 8) {
                previewSlider("云量", value: $model.cloudCover, range: 0...1, suffix: "")
                previewSlider("雨强", value: $model.rainIntensity, range: 0...1, suffix: "")
            }
            HStack(spacing: 8) {
                previewSlider("雪强", value: $model.snowIntensity, range: 0...1, suffix: "")
                previewSlider("风速", value: $model.windSpeed, range: 0...20, suffix: "m/s")
            }
            HStack(spacing: 8) {
                previewSlider("风向", value: $model.windDirectionDegrees,
                              range: 0...360, suffix: "°")
                previewSlider("能见度", value: $model.visibilityMeters,
                              range: 500...30000, suffix: "m")
            }
            HStack(spacing: 8) {
                previewSlider("AQI", value: $model.aqi, range: 0...220, suffix: "")
                Button {
                    model = scene.model
                } label: {
                    Text("重置场景")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .background(.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .frame(width: 86)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 0.7)
        )
        .foregroundStyle(.white)
    }

    private func previewSlider(_ title: String,
                               value: Binding<Double>,
                               range: ClosedRange<Double>,
                               suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                Spacer(minLength: 2)
                Text("\(Int(value.wrappedValue.rounded()))\(suffix)")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.88))
            }
            Slider(value: value, in: range)
                .tint(Color(red: 0.48, green: 0.74, blue: 1.0))
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
