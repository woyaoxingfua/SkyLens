//
//  PureWeatherSceneView.swift
//  ZhishengWeather（主 App target）
//
//  全屏「纯净实景」：Phase 1 共享 Metal 大气舞台（物理天穹/太阳/月相/
//  体积云/雨雪/玻璃水珠）+ 前景温度信息和 24h 时间轴。
//

import Combine
import CoreMotion
import QuartzCore
import SwiftUI

/// 节流 CoreMotion 视差模型（模拟器 / 无设备运动时优雅保持 0）。
@MainActor
final class ParallaxMotionModel: ObservableObject {
    @Published private(set) var offset = SIMD2<Double>.zero

    private let manager = CMMotionManager()
    private var baseline: CMAttitude?
    private let minInterval: TimeInterval = 1.0 / 30.0

    func start() {
        #if targetEnvironment(simulator)
        return
        #else
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = minInterval
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, self.manager.isDeviceMotionActive, let motion else { return }
            // Relative screen normal remains stable when the phone is held upright.
            guard let attitude = motion.attitude.copy() as? CMAttitude else { return }
            guard let base = self.baseline else { self.baseline = attitude; return }
            attitude.multiply(byInverseOf: base)
            let rotation = attitude.rotationMatrix
            let x = max(-1, min(1, rotation.m13 * 3.2))
            let y = max(-1, min(1, rotation.m23 * 3.2))
            let deltaOffset = SIMD2(x, y) - self.offset
            guard max(abs(deltaOffset.x), abs(deltaOffset.y)) > 0.008 else { return }
            self.offset += deltaOffset * 0.29
        }
        #endif
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        baseline = nil
        if offset != .zero { offset = .zero }
    }
}

@MainActor
private final class ScenePlaybackClock: NSObject, ObservableObject {
    private var link: CADisplayLink?
    private var began: CFTimeInterval = 0
    private var advance: ((TimeInterval) -> Void)?

    func start(_ advance: @escaping (TimeInterval) -> Void) {
        stop()
        self.advance = advance
        began = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ sender: CADisplayLink) {
        advance?(max(0, sender.timestamp - began))
    }

    func stop() {
        link?.invalidate()
        link = nil
        advance = nil
    }
}

/// 时间轴采样结果（纯展示值，缺测保持 nil）。
struct PureTimelineSample {
    var temperature: Double?
    var weatherCode: Int?
    var isDay: Bool
    var windSpeed: Double?
    var windDirection: Double?
    var apparentTemperature: Double?
    var humidity: Int?
    var visibility: Double? = nil
    var cloud: Double? = nil
    var rain: Double? = nil
    var snow: Double? = nil
}

/// 首页和独立观景共用同一时刻、同一坐标的天气及地形输入。
@MainActor
struct WeatherSceneFrame {
    let site: TerrainSite
    let sky: SolarSkyState
    let sample: PureTimelineSample
    let state: AtmosphereVisualState

    init(snapshot: WeatherSnapshot, date: Date, timeZone: TimeZone, aqi: Int?, terrain: TerrainProfile?) {
        site = TerrainSite(latitude: snapshot.location.latitude, longitude: snapshot.location.longitude,
                           relief: terrain?.localRelief ?? 0,
                           elevation: snapshot.elevation ?? Double(terrain?.elevationMeters ?? 0),
                           terrainType: terrain?.type)
        sky = PureWeatherSceneView.skyState(snapshot: snapshot, date: date, timeZone: timeZone)
        sample = PureWeatherSceneView.sample(snapshot: snapshot, at: date, isDay: sky.isDaylight)
        state = PureWeatherSceneView.sceneState(snapshot: snapshot, sample: sample, date: date,
                                                timeZone: timeZone, aqi: aqi, terrain: terrain)
    }
}

/// 全屏纯净实景页面。
@MainActor
struct PureWeatherSceneView: View {

    let snapshot: WeatherSnapshot
    let terrain: TerrainProfile?
    var aqi: Int? = nil
    var timeZone: TimeZone = .current
    var onExit: () -> Void

    @State private var hourOffset: Double

    init(snapshot: WeatherSnapshot, terrain: TerrainProfile?, aqi: Int? = nil,
         timeZone: TimeZone = .current, initialDate: Date? = nil, onExit: @escaping () -> Void) {
        self.snapshot = snapshot
        self.terrain = terrain
        self.aqi = aqi
        self.timeZone = timeZone
        self.onExit = onExit
        let seconds = initialDate?.timeIntervalSince(snapshot.fetchedAt) ?? 0
        _hourOffset = State(initialValue: (60...86400).contains(seconds) ? seconds / 3600 : 0)
    }

    @State private var isPlaying: Bool = false
    @StateObject private var playback = ScenePlaybackClock()
    @Environment(\.scenePhase) private var appPhase
    @AppStorage("zs.weather.followDevice") private var followDevice = true
    @AppStorage("zs.weather.stillScene") private var stillScene = false
    @State private var origin: TerrainOrigin = .loading
    @AppStorage("zs.weather.liveLandscape") private var liveLandscape = false
    @State private var immersive = false
    @State private var hasCameraOffset = false
    @State private var resetRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TerrainEngineModePreference.key) private var engine = TerrainEngineModePreference().mode()
    @AppStorage(TerrainMapStyle.key) private var mapStyle = TerrainMapStyle.satellite

    var body: some View {
        GeometryReader { proxy in
            let date = snapshot.fetchedAt.addingTimeInterval(hourOffset * 3600)
            let frame = WeatherSceneFrame(snapshot: snapshot, date: date, timeZone: timeZone, aqi: aqi, terrain: terrain)
            let sky = frame.sky
            let sample = frame.sample
            let phaseName = Self.displayPhaseName(skyPhase: sky.phase, state: frame.state)
            ZStack {
                InteractiveWeatherStage(site: frame.site, state: frame.state, enableMotion: engine != .a && followDevice && !reduceMotion && !stillScene,
                    resetRevision: resetRevision, hasCameraOffset: $hasCameraOffset,
                    origin: $origin, immersive: immersive, setImmersive: setImmersive, resetCamera: resetCamera)
                    .ignoresSafeArea()
                if !immersive {
                    readabilityOverlay(size: proxy.size)
                        .ignoresSafeArea()
                    foregroundContent(phaseName: phaseName,
                                      sample: sample,
                                      date: date,
                                      size: proxy.size)
                    bottomTimeline(phaseName: phaseName,
                                   date: date,
                                   size: proxy.size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .statusBarHidden(immersive)
        .persistentSystemOverlays(immersive ? .hidden : .automatic)
        .onDisappear { stopPlayback() }
        .onChange(of: appPhase) { _, phase in
            if phase != .active { stopPlayback() }
        }
    }

    // MARK: - 可读性叠层

    private func readabilityOverlay(size: CGSize) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color.black.opacity(0.20), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: size.height * 0.20)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, Color.black.opacity(0.30)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: size.height * 0.30)
        }
        .allowsHitTesting(false)
    }

    // MARK: - 前景信息

    private func foregroundContent(phaseName: String,
                                   sample: PureTimelineSample,
                                   date: Date,
                                   size: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(snapshot.location.displayCityTitle)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.30), radius: 8, y: 2)
                    if let street = snapshot.location.displayStreetSubtitle {
                        Text(street)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.80))
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
                    }
                }
                Spacer(minLength: 8)
                Menu {
                    Button("全屏观景 · 双指捏合恢复", systemImage: "arrow.up.left.and.arrow.down.right") {
                        setImmersive(true)
                    }
                    Toggle("静态观景", isOn: $stillScene)
                    if engine != .a {
                        if reduceMotion {
                            Text("系统已开启减弱动态效果，暂停视角跟随")
                        } else if stillScene {
                            Text("关闭静态观景可启用视角跟随")
                        } else {
                            Toggle("跟随手机转动", isOn: $followDevice)
                        }
                    }
                    Picker("地景引擎", selection: $engine) {
                        Text(engineBTitle).tag(TerrainEngineMode.b)
                        Text("3D 航拍").tag(TerrainEngineMode.a)
                        Text("DEM 浮雕").tag(TerrainEngineMode.c)
                    }
                    if engine == .b {
                        Toggle("按地点加载街区（OpenFreeMap）", isOn: $liveLandscape)
                    }
                    if engine != .b {
                        TerrainStylePicker()
                    }
                    if hasCameraOffset {
                        Button("复位视角", systemImage: "arrow.counterclockwise") {
                            resetCamera()
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("引擎与视角设置")
                Button {
                    finishAndExit()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出纯净实景")
                .accessibilityIdentifier("pure.exit")
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)

            Spacer(minLength: 0)

            VStack(spacing: 6) {
                Text(Self.temperatureText(sample.temperature))
                    .accessibilityIdentifier("pure.temperature")
                    .font(.system(size: size.height < 690 ? 78 : 104, weight: .thin))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .shadow(color: .black.opacity(0.32), radius: 16, y: 4)
                if let code = sample.weatherCode {
                    Text(WMOCodeMapper.description(for: code))
                        .accessibilityIdentifier("pure.condition")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.white.opacity(0.95))
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                } else {
                    Text("暂无数据")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                HStack(spacing: 8) {
                    Text(WeatherTimeFormatter.string(from: date, format: "HH:mm", timeZone: timeZone))
                    Text("·")
                    Text(phaseName)
                    if engine == .c {
                        Text("·")
                        Text(origin.rawValue)
                            .accessibilityIdentifier("pure.terrainOrigin")
                    } else if let tag = terrain?.tagText {
                        Text("·")
                        Text(tag)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.25), radius: 5, y: 1)
                HStack(spacing: 12) {
                    if let humidity = sample.humidity {
                        Label("\(humidity)%", systemImage: "humidity.fill")
                    }
                    if let wind = sample.windSpeed, wind.isFinite {
                        Label(String(format: "%.1f m/s", wind), systemImage: "wind")
                    }
                    if let aqi, hourOffset < 1.0 / 60.0 {
                        Label("AQI \(aqi)", systemImage: "aqi.medium")
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
                .labelStyle(.titleAndIcon)
            }
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
            .offset(y: -size.height * 0.08)

            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    // MARK: - 底部 24h 时间轴

    private func bottomTimeline(phaseName: String,
                                date: Date,
                                size: CGSize) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                engineControlBar
                HStack(spacing: 10) {
                    Button {
                        togglePlayback()
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pure.play")
                    .accessibilityLabel(isPlaying ? "暂停 24 小时推演" : "推演全天")

                    VStack(alignment: .leading, spacing: 1) {
                        Text(hourOffset < 1.0 / 60.0 ? "24 小时推演" : "预报 · 24 小时推演")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Text(WeatherTimeFormatter.string(from: date, format: "M月d日 HH:mm", timeZone: timeZone))
                            .accessibilityIdentifier("pure.date")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    Spacer(minLength: 8)
                    Text(phaseName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                }
                timelineSlider
                Button {
                    finishAndExit()
                } label: {
                    VStack(spacing: 2) {
                        Capsule(style: .continuous)
                            .fill(.white.opacity(0.62))
                            .frame(width: 42, height: 4)
                        Text("上滑返回")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.58))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pure.return")
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16)
                        .onEnded { value in
                            if value.translation.height < -32,
                               abs(value.translation.height) > abs(value.translation.width) {
                                finishAndExit()
                            }
                        }
                )
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .background(
                LinearGradient(colors: [Color.black.opacity(0.18), Color.black.opacity(0.42)],
                               startPoint: .top, endPoint: .bottom)
            )
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
    }

    private var timelineSlider: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let progress = CGFloat(min(max(hourOffset / 24.0, 0), 1))
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(.white.opacity(0.22))
                    .frame(height: 3)
                Capsule(style: .continuous)
                    .fill(.white.opacity(0.86))
                    .frame(width: width * progress, height: 3)
                Circle()
                    .fill(.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .offset(x: max(0, min(width - 14, width * progress - 7)))
            }
            .frame(height: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let fraction = min(max(value.location.x / width, 0), 1)
                        if value.location.x <= 7 { hourOffset = 0 }
                        else if value.location.x >= width - 7 { hourOffset = 24 }
                        else { hourOffset = Double(fraction) * 24.0 }
                        if isPlaying { stopPlayback() }
                    }
            )
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("pure.timeline")
        .accessibilityLabel("24 小时时间轴")
        .accessibilityValue(hourOffset < 0.01 ? "现在" : String(format: "%.1f 小时后", hourOffset))
        .accessibilityAdjustableAction { direction in
            stopPlayback()
            switch direction {
            case .increment: hourOffset = min(24, hourOffset + 1)
            case .decrement: hourOffset = max(0, hourOffset - 1)
            @unknown default: break
            }
        }
    }

    // MARK: - 引擎切换栏 & 自由视角手势

    private var engineBTitle: String {
        liveLandscape ? "实景美术" : "分层美术"
    }

    private var engineControlBar: some View {
        HStack(spacing: 6) {
            engineChip(.b, title: engineBTitle)
            engineChip(.a, title: "3D 航拍")
            engineChip(.c, title: "DEM 浮雕")
            if engine != .b {
                Divider()
                    .frame(height: 16)
                    .overlay(.white.opacity(0.28))
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    mapStyle = mapStyle == .satellite ? .white : .satellite
                } label: {
                    Text(mapStyle == .satellite ? "实景" : "白模")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.16), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换实景与白模风格")
            }
            if hasCameraOffset {
                Button {
                    resetCamera()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 26, height: 26)
                        .background(.white.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复位视角")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 0.7)
        )
        .environment(\.colorScheme, .dark)
    }

    private func engineChip(_ mode: TerrainEngineMode, title: String) -> some View {
        let selected = engine == mode
        return Button {
            guard engine != mode else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            engine = mode
        } label: {
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? .black.opacity(0.88) : .white.opacity(0.86))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? Color.white.opacity(0.90) : Color.clear,
                            in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("engine." + mode.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func setImmersive(_ enabled: Bool) {
        guard immersive != enabled else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            immersive = enabled
        }
    }

    private func resetCamera() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        resetRevision += 1
    }

    // MARK: - 播放 / 退出

    private func togglePlayback() {
        if isPlaying {
            stopPlayback()
            return
        }
        isPlaying = true
        let startOffset = hourOffset >= 23.5 ? 0 : hourOffset
        hourOffset = startOffset
        let duration = Self.playbackDuration(from: startOffset)
        playback.start { elapsed in
            hourOffset = Self.playbackOffset(startOffset: startOffset, elapsed: elapsed)
            if elapsed >= duration { stopPlayback() }
        }
    }

    private func stopPlayback() {
        playback.stop()
        isPlaying = false
    }

    private func finishAndExit() {
        stopPlayback()
        onExit()
    }

    // MARK: - 时间轴采样（纯函数）

    nonisolated static func playbackDuration(from startOffset: Double) -> TimeInterval {
        let clamped = min(max(startOffset, 0), 24)
        return (24 - clamped) / 2.0
    }

    nonisolated static func playbackOffset(startOffset: Double, elapsed: TimeInterval) -> Double {
        let base = min(max(startOffset, 0), 24)
        return min(24, base + max(0, elapsed) * 2.0)
    }

    static func skyState(snapshot: WeatherSnapshot, date: Date, timeZone: TimeZone) -> SolarSkyState {
        let solar = solarEvents(for: date, snapshot: snapshot, timeZone: timeZone)
        return SolarSkyEngine.state(for: date, sunrise: solar.sunrise, sunset: solar.sunset,
                                    latitude: snapshot.location.latitude, longitude: snapshot.location.longitude,
                                    timeZone: timeZone, fallbackIsDay: wallClockIsDay(date, timeZone: timeZone))
    }

    nonisolated static func solarEvents(for date: Date,
                                        snapshot: WeatherSnapshot,
                                        timeZone: TimeZone) -> (sunrise: Date?, sunset: Date?) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let day = snapshot.daily?.first(where: { calendar.isDate($0.date, inSameDayAs: date) }),
           let sunrise = day.sunrise, let sunset = day.sunset, sunset > sunrise {
            return (sunrise, sunset)
        }
        if calendar.isDate(snapshot.fetchedAt, inSameDayAs: date),
           let sunrise = snapshot.sunrise, let sunset = snapshot.sunset, sunset > sunrise {
            return (sunrise, sunset)
        }
        return (nil, nil)
    }

    nonisolated static func wallClockIsDay(_ date: Date, timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        return hour >= 6 && hour < 18
    }

    nonisolated static func sample(snapshot: WeatherSnapshot,
                                   at date: Date,
                                   isDay: Bool) -> PureTimelineSample {
        let isCurrent = abs(date.timeIntervalSince(snapshot.fetchedAt)) < 60
        if isCurrent {
            return PureTimelineSample(temperature: snapshot.temperature, weatherCode: snapshot.weatherCode,
                                      isDay: isDay, windSpeed: snapshot.windSpeed,
                                      windDirection: snapshot.windDirection,
                                      apparentTemperature: snapshot.apparentTemperature,
                                      humidity: snapshot.humidity, visibility: snapshot.visibility)
        }
        let missing = PureTimelineSample(temperature: nil, weatherCode: nil, isDay: isDay,
                                         windSpeed: nil, windDirection: nil,
                                         apparentTemperature: nil, humidity: nil)
        // Locate both endpoints in a single pass, without sorting on every frame.
        var before: HourlyPoint?
        var after: HourlyPoint?
        for point in snapshot.hourly {
            if point.time <= date && point.time > (before?.time ?? .distantPast) { before = point }
            if point.time >= date && point.time < (after?.time ?? .distantFuture) { after = point }
        }
        guard let upper = after else { return missing }
        if before == nil, date > snapshot.fetchedAt,
           upper.time.timeIntervalSince(snapshot.fetchedAt) <= 3600, let temp = snapshot.temperature {
            before = HourlyPoint(time: snapshot.fetchedAt, temperature: temp, weatherCode: snapshot.weatherCode,
                                 windSpeed: snapshot.windSpeed, windDirection: snapshot.windDirection,
                                 visibility: snapshot.visibility, cloudCover: snapshot.cloudCover)
        }
        guard let lower = before else { return missing }
        let span = upper.time.timeIntervalSince(lower.time)
        guard span <= 3600 else { return missing }
        let t = span > 0 ? date.timeIntervalSince(lower.time) / span : 0
        let nearest = t < 0.5 ? lower : upper
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        func optional(_ a: Double?, _ b: Double?) -> Double? {
            guard let a, let b else { return t < 0.5 ? a : b }
            return mix(a, b)
        }
        func cloud(_ point: HourlyPoint) -> Double {
            point.cloudCover.map { $0 / 100 } ?? AtmosphereStateBuilder.defaultCloudCover(for: point.weatherCode)
        }
        var direction = nearest.windDirection
        if let a = lower.windDirection, let b = upper.windDirection {
            let delta = (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
            direction = (a + delta * t + 360).truncatingRemainder(dividingBy: 360)
        }
        return PureTimelineSample(temperature: mix(lower.temperature, upper.temperature),
                                  weatherCode: nearest.weatherCode, isDay: isDay,
                                  windSpeed: optional(lower.windSpeed, upper.windSpeed), windDirection: direction,
                                  apparentTemperature: nearest.apparentTemperature, humidity: nearest.humidity,
                                  visibility: optional(lower.visibility, upper.visibility),
                                  cloud: mix(cloud(lower), cloud(upper)),
                                  rain: mix(AtmosphereStateBuilder.rainSignal(code: lower.weatherCode,
                                                                             millimeters: lower.precipitation),
                                            AtmosphereStateBuilder.rainSignal(code: upper.weatherCode,
                                                                             millimeters: upper.precipitation)),
                                  snow: mix(AtmosphereStateBuilder.defaultSnow(for: lower.weatherCode),
                                            AtmosphereStateBuilder.defaultSnow(for: upper.weatherCode)))
    }

    nonisolated static func sceneState(snapshot: WeatherSnapshot, sample: PureTimelineSample,
                                        date: Date, timeZone: TimeZone, aqi: Int?,
                                        terrain: TerrainProfile?) -> AtmosphereVisualState {
        let current = abs(date.timeIntervalSince(snapshot.fetchedAt)) < 60
        var input = snapshot
        if !current {
            // 缺预报时只保留天文背景，界面显示暂无数据，不能沿用当前雷暴。
            input.weatherCode = sample.weatherCode ?? 0
            input.windSpeed = sample.windSpeed
            input.windDirection = sample.windDirection
            input.visibility = sample.visibility
            input.cloudCover = nil
            input.rain = nil
            input.showers = nil
        }
        return AtmosphereStateBuilder.state(snapshot: input, date: date, timeZone: timeZone,
                                            aqi: current ? aqi : nil, terrain: terrain,
                                            cloudCoverOverride: sample.cloud, rainOverride: sample.rain,
                                            snowOverride: sample.snow)
    }

    nonisolated static func precipitationText(_ point: HourlyPoint) -> String? {
        var parts: [String] = []
        if let amount = point.precipitation, amount.isFinite, amount > 0 {
            parts.append(amount < 0.1 ? "降水 <0.1 mm" : String(format: "降水 %.1f mm", amount))
        }
        if let chance = point.precipitationProbability, (0...100).contains(chance) {
            parts.append("概率 \(Int(chance.rounded()))%")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 结合当前大气视觉状态修正容易与实况冲突的天光阶段文案（如阴雨正午/深夜）。
    private static func displayPhaseName(skyPhase: SolarSkyPhase, state: AtmosphereVisualState) -> String {
        switch skyPhase {
        case .noonClear:
            if state.snowIntensity > 0.05 { return "白昼降雪" }
            if state.thunderstorm { return "白昼雷暴" }
            if state.rainIntensity > 0.05 { return "白昼降雨" }
            if (state.visibilityMeters ?? 20_000) < 2_500 || (state.aqi ?? 0) >= 150 { return "白昼雾霾" }
            if state.cloudCover >= 0.72 { return "白昼阴云" }
            return skyPhase.displayName
        case .deepNight:
            if state.snowIntensity > 0.05 { return "深夜降雪" }
            if state.thunderstorm { return "雷雨之夜" }
            if state.rainIntensity > 0.05 { return "深夜降雨" }
            if state.cloudCover >= 0.75 { return "深夜阴云" }
            return skyPhase.displayName
        default:
            return skyPhase.displayName
        }
    }

    nonisolated static func temperatureText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--°" }
        return "\(Int(value.rounded()))°"
    }
}

/// 将运动和拖动产生的高频视图刷新限制在舞台内，避免重算天文、逐小时采样与全部控件。
@MainActor
private struct InteractiveWeatherStage: View {
    let site: TerrainSite
    let state: AtmosphereVisualState
    let enableMotion: Bool
    let resetRevision: Int
    @Binding var hasCameraOffset: Bool
    @Binding var origin: TerrainOrigin
    let immersive: Bool
    let setImmersive: (Bool) -> Void
    let resetCamera: () -> Void

    @StateObject private var motion = ParallaxMotionModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var yaw: Double = 0
    @State private var pitch: Double = 0
    @State private var resetTask: Task<Void, Never>?
    @GestureState private var drag: CGSize = .zero
    @GestureState private var pinching = false

    private static func normalizeYaw(_ angle: Double) -> Double {
        guard angle.isFinite else { return 0 }
        var r = angle.truncatingRemainder(dividingBy: 360)
        if r > 180 { r -= 360 }
        if r < -180 { r += 360 }
        return r
    }

    private var cameraState: AtmosphereVisualState {
        var result = state
        result.roll = motion.offset.x
        result.pitch = motion.offset.y
        result.cameraYawOffsetDegrees = yaw + Double(drag.width) * 0.38
        result.cameraPitchOffsetDegrees = clampedPitch(drag.height)
        return result
    }

    private func clampedPitch(_ translation: CGFloat) -> Double {
        min(16, max(-18, pitch + Double(translation) * 0.12))
    }

    var body: some View {
        ZStack {
            PureWeatherStageView(site: site, state: cameraState, origin: $origin)
            Color.clear
                .contentShape(Rectangle())
                .gesture(cameraDrag)
                .simultaneousGesture(
                    MagnifyGesture()
                        .updating($pinching) { _, active, _ in active = true }
                        .onEnded { value in
                            if value.magnification > 1.16 { setImmersive(true) }
                            if value.magnification < 0.86 { setImmersive(false) }
                        }
                )
                .onTapGesture(count: 2) { resetCamera() }
                .onTapGesture { if immersive { setImmersive(false) } }
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("pure.stage")
                .accessibilityLabel(immersive ? "显示天气控件" : "全屏观景")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { setImmersive(!immersive) }
                .accessibilityAction(.escape) { setImmersive(false) }
        }
        .onChange(of: scenePhase == .active && enableMotion, initial: true) { _, active in
            if active { motion.start() } else { motion.stop() }
        }
        .onChange(of: resetRevision) { _, _ in
            motion.stop()
            if enableMotion && scenePhase == .active { motion.start() }
            animateResetCamera()
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
            motion.stop()
        }
    }

    private func animateResetCamera() {
        resetTask?.cancel()
        resetTask = nil
        let startYaw = yaw
        let startPitch = pitch
        if reduceMotion || (abs(startYaw) < 0.05 && abs(startPitch) < 0.05) {
            yaw = 0
            pitch = 0
            hasCameraOffset = false
            return
        }
        // 使用真实帧间插值驱动 easeOut 复位，确保 Metal 与 MapKit 相机都能平滑归位。
        let duration: CFTimeInterval = 0.36
        let startTime = CACurrentMediaTime()
        resetTask = Task { @MainActor in
            while !Task.isCancelled {
                let progress = min(1.0, (CACurrentMediaTime() - startTime) / duration)
                let eased = 1.0 - pow(1.0 - progress, 3.0)
                yaw = startYaw * (1.0 - eased)
                pitch = startPitch * (1.0 - eased)
                if progress >= 1.0 {
                    yaw = 0
                    pitch = 0
                    hasCameraOffset = false
                    resetTask = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private var cameraDrag: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($drag) { value, translation, _ in
                translation = pinching ? .zero : value.translation
            }
            .onChanged { _ in
                if resetTask != nil {
                    resetTask?.cancel()
                    resetTask = nil
                }
            }
            .onEnded { value in
                guard !pinching else { return }
                resetTask?.cancel()
                resetTask = nil
                // 将 yaw 归一化到 [-180, 180]，避免旋转满一圈后复位按钮常驻。
                yaw = Self.normalizeYaw(yaw + Double(value.translation.width) * 0.38)
                pitch = clampedPitch(value.translation.height)
                hasCameraOffset = abs(yaw) > 0.5 || abs(pitch) > 0.5
            }
    }
}
