//
//  PureWeatherSceneView.swift
//  ZhishengWeather（主 App target）
//
//  全屏「纯净实景」：Phase 1 共享 Metal 大气舞台（物理天穹/太阳/月相/
//  体积云/雨雪/玻璃水珠）+ 前景温度信息和 24h 时间轴。
//

import Combine
import CoreMotion
import SwiftUI

/// 节流 CoreMotion 视差模型（模拟器 / 无设备运动时优雅保持 0）。
@MainActor
final class ParallaxMotionModel: ObservableObject {
    @Published private(set) var roll: Double = 0
    @Published private(set) var pitch: Double = 0

    private let manager = CMMotionManager()
    private var baseline: (roll: Double, pitch: Double)?
    private var lastSampleTime: TimeInterval = 0
    private let minInterval: TimeInterval = 1.0 / 30.0

    func start() {
        #if targetEnvironment(simulator)
        return
        #else
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = minInterval
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, self.manager.isDeviceMotionActive, let motion else { return }
            let now = Date().timeIntervalSinceReferenceDate
            guard now - self.lastSampleTime >= self.minInterval else { return }
            self.lastSampleTime = now
            let attitude = motion.attitude
            if self.baseline == nil { self.baseline = (attitude.roll, attitude.pitch) }
            guard let base = self.baseline else { return }
            let delta = attitude.roll - base.roll
            let x = max(-1, min(1, atan2(sin(delta), cos(delta)) * 2))
            let y = max(-1, min(1, (attitude.pitch - base.pitch) * 2))
            self.roll += (x - self.roll) * 0.14
            self.pitch += (y - self.pitch) * 0.14
        }
        #endif
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        baseline = nil
        roll = 0
        pitch = 0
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
}

/// 全屏纯净实景页面。
@MainActor
struct PureWeatherSceneView: View {

    let snapshot: WeatherSnapshot
    let terrain: TerrainProfile?
    var aqi: Int? = nil
    var timeZone: TimeZone = .current
    var onExit: () -> Void

    @State private var hourOffset: Double = 0
    @State private var isPlaying: Bool = false
    @State private var playTask: Task<Void, Never>? = nil
    @State private var cameraYaw: Double = 0
    @State private var cameraPitch: Double = 0
    @State private var dragStartYaw: Double? = nil
    @State private var dragStartPitch: Double? = nil
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(TerrainEngineModePreference.key) private var engine = TerrainEngineModePreference().mode()
    @AppStorage(TerrainMapStyle.key) private var mapStyle = TerrainMapStyle.satellite
    @StateObject private var motion = ParallaxMotionModel()

    var body: some View {
        GeometryReader { proxy in
            let date = snapshot.fetchedAt.addingTimeInterval(hourOffset * 3600)
            let solar = Self.solarEvents(for: date, snapshot: snapshot, timeZone: timeZone)
            let sky = SolarSkyEngine.state(for: date,
                                           sunrise: solar.sunrise,
                                           sunset: solar.sunset,
                                           latitude: snapshot.location.latitude,
                                           longitude: snapshot.location.longitude,
                                           timeZone: timeZone,
                                           fallbackIsDay: Self.wallClockIsDay(date, timeZone: timeZone))
            let visualState: AtmosphereVisualState = {
                var state = AtmosphereStateBuilder.state(snapshot: snapshot,
                                                         date: date,
                                                         timeZone: timeZone,
                                                         aqi: aqi,
                                                         terrain: terrain,
                                                         roll: motion.roll,
                                                         pitch: motion.pitch)
                state.cameraYawOffsetDegrees = cameraYaw
                state.cameraPitchOffsetDegrees = cameraPitch
                return state
            }()
            let sample = Self.sample(snapshot: snapshot,
                                     at: date,
                                     isDay: visualState.isDay)
            ZStack {
                PureWeatherStageView(site: TerrainSite(
                    latitude: snapshot.location.latitude,
                    longitude: snapshot.location.longitude,
                    relief: terrain?.localRelief ?? 0,
                    elevation: snapshot.elevation ?? Double(terrain?.elevationMeters ?? 0)),
                    state: visualState)
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(cameraDragGesture)
                    .onTapGesture(count: 2) {
                        resetCamera()
                    }
                readabilityOverlay(size: proxy.size)
                foregroundContent(phaseName: sky.phase.displayName,
                                  sample: sample,
                                  date: date,
                                  size: proxy.size)
                    .allowsHitTesting(true)
                bottomTimeline(phaseName: sky.phase.displayName,
                               date: date,
                               size: proxy.size)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { motion.start() } else { motion.stop() }
        }
        .onChange(of: engine.rawValue + mapStyle.rawValue) { _, _ in
            motion.stop()
            if scenePhase == .active { motion.start() }
        }
        .onDisappear {
            motion.stop()
            playTask?.cancel()
            playTask = nil
            isPlaying = false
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
                    TerrainEnginePicker()
                    if engine != .b {
                        TerrainStylePicker()
                    }
                    if abs(cameraYaw) > 0.5 || abs(cameraPitch) > 0.5 {
                        Button("复位视角", systemImage: "arrow.counterclockwise") {
                            resetCamera()
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("引擎与视角设置")
                Button {
                    finishAndExit()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出纯净实景")
            }
            .padding(.horizontal, 20)
            .padding(.top, 58)

            Spacer(minLength: 0)

            VStack(spacing: 6) {
                Text(Self.temperatureText(sample.temperature))
                    .font(.system(size: 104, weight: .thin))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .shadow(color: .black.opacity(0.32), radius: 16, y: 4)
                if let code = sample.weatherCode {
                    Text(WMOCodeMapper.description(for: code))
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
                    if let tag = terrain?.tagText {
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
                    if let aqi {
                        Label("AQI \(aqi)", systemImage: "aqi.medium")
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
                .labelStyle(.titleAndIcon)
            }
            .padding(.horizontal, 24)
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
                    .accessibilityLabel(isPlaying ? "暂停 24 小时推演" : "推演全天")

                    VStack(alignment: .leading, spacing: 1) {
                        Text("24 小时推演")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Text(WeatherTimeFormatter.string(from: date, format: "M月d日 HH:mm", timeZone: timeZone))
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
                        Text("上滑或点击返回一楼数据流")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.58))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                    .padding(.bottom, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                        hourOffset = Double(fraction) * 24.0
                        if isPlaying { stopPlayback() }
                    }
            )
        }
        .frame(height: 22)
        .accessibilityLabel("24 小时时间轴")
    }

    // MARK: - 引擎切换栏 & 自由视角手势

    private var engineControlBar: some View {
        HStack(spacing: 6) {
            engineChip(.b, title: "分层美术")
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
            if abs(cameraYaw) > 0.5 || abs(cameraPitch) > 0.5 {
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
            withAnimation(.easeInOut(duration: 0.24)) {
                engine = mode
            }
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
    }

    private var cameraDragGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                let startYaw = dragStartYaw ?? cameraYaw
                let startPitch = dragStartPitch ?? cameraPitch
                if dragStartYaw == nil { dragStartYaw = startYaw }
                if dragStartPitch == nil { dragStartPitch = startPitch }
                cameraYaw = startYaw + Double(value.translation.width) * 0.38
                cameraPitch = min(16, max(-18, startPitch + Double(value.translation.height) * 0.12))
            }
            .onEnded { _ in
                dragStartYaw = nil
                dragStartPitch = nil
            }
    }

    private func resetCamera() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
            cameraYaw = 0
            cameraPitch = 0
        }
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
        playTask?.cancel()
        playTask = Task { @MainActor in
            let duration = Self.playbackDuration(from: startOffset)
            var elapsed: Double = 0
            while !Task.isCancelled && elapsed < duration {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                elapsed = min(duration, elapsed + 0.25)
                hourOffset = Self.playbackOffset(startOffset: startOffset, elapsed: elapsed)
            }
            guard !Task.isCancelled else { return }
            isPlaying = false
            playTask = nil
        }
    }

    private func stopPlayback() {
        playTask?.cancel()
        playTask = nil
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
        let hours = snapshot.hourly
        if hours.isEmpty {
            return PureTimelineSample(temperature: isCurrent ? snapshot.temperature : nil,
                                      weatherCode: isCurrent ? snapshot.weatherCode : nil,
                                      isDay: isDay,
                                      windSpeed: isCurrent ? snapshot.windSpeed : nil,
                                      windDirection: isCurrent ? snapshot.windDirection : nil,
                                      apparentTemperature: isCurrent ? snapshot.apparentTemperature : nil,
                                      humidity: isCurrent ? snapshot.humidity : nil)
        }
        let sorted = hours.sorted { $0.time < $1.time }
        guard let first = sorted.first, let last = sorted.last,
              date >= first.time, date <= last.time else {
            return PureTimelineSample(temperature: nil,
                                      weatherCode: nil,
                                      isDay: isDay,
                                      windSpeed: nil,
                                      windDirection: nil,
                                      apparentTemperature: nil,
                                      humidity: nil)
        }
        let nearest = sorted.min {
            abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date))
        } ?? first
        let temperature = interpolatedTemperature(hours: sorted, at: date)
        let currentFallback: PureTimelineSample? = isCurrent
            ? PureTimelineSample(temperature: snapshot.temperature,
                                 weatherCode: snapshot.weatherCode,
                                 isDay: isDay,
                                 windSpeed: snapshot.windSpeed,
                                 windDirection: snapshot.windDirection,
                                 apparentTemperature: snapshot.apparentTemperature,
                                 humidity: snapshot.humidity)
            : nil
        return PureTimelineSample(temperature: temperature,
                                  weatherCode: nearest.weatherCode,
                                  isDay: isDay,
                                  windSpeed: nearest.windSpeed ?? currentFallback?.windSpeed,
                                  windDirection: nearest.windDirection ?? currentFallback?.windDirection,
                                  apparentTemperature: nearest.apparentTemperature
                                    ?? currentFallback?.apparentTemperature,
                                  humidity: currentFallback?.humidity)
    }

    private nonisolated static func interpolatedTemperature(hours: [HourlyPoint], at date: Date) -> Double? {
        guard let first = hours.first else { return nil }
        if date <= first.time { return first.temperature }
        guard let last = hours.last else { return first.temperature }
        if date >= last.time { return last.temperature }
        for index in 0..<(hours.count - 1) {
            let lower = hours[index]
            let upper = hours[index + 1]
            if date >= lower.time && date <= upper.time {
                let span = upper.time.timeIntervalSince(lower.time)
                guard span > 0 else { return lower.temperature }
                let t = date.timeIntervalSince(lower.time) / span
                return lower.temperature + (upper.temperature - lower.temperature) * t
            }
        }
        return last.temperature
    }

    private nonisolated static func temperatureText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--°" }
        return "\(Int(value.rounded()))°"
    }
}
