//
//  HomeContainerView.swift
//  ZhishengWeather（主 App target）
//
//  主屏容器：NavigationStack / 深链与快捷方式路由 / 共享刷新任务 /
//  二段下拉状态机（按手指位移预览，松手后执行）/
//  左右滑动切城 / 底部极简悬浮 Dock（多源·雷达·观测·纯净）。
//

import CoreSpotlight
import SwiftUI
import UIKit

/// 只让背景观察滚动起止，避免随手势反复计算首页卡片。
@MainActor
private final class HomeScrollActivity: ObservableObject {
    @Published private(set) var moving = false
    private var watcher: Task<Void, Never>?

    func begin(_ scroll: UIScrollView) {
        watcher?.cancel()
        moving = true
        watcher = Task { @MainActor [weak self, weak scroll] in
            repeat {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard let scroll, scroll.window != nil,
                      scroll.isTracking || scroll.isDragging || scroll.isDecelerating else { break }
            } while !Task.isCancelled
            if !Task.isCancelled { self?.moving = false }
        }
    }
}

/// Observe the scroll view's own pan so inertial scrolling never becomes a second-floor pull.
private struct HomePanObserver: UIViewRepresentable {
    let mode: WeatherViewMode
    let activity: HomeScrollActivity
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void
    let horizontal: (CGSize) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.callbacks = self; view.noteUpdate() }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: UIView {
        weak var scroll: UIScrollView?
        var callbacks: HomePanObserver?
        private var eligible = false
        private var meter: CADisplayLink?
        private var sample = ScrollSample()
        func noteUpdate() {
            if meter != nil { sample.updates += 1 }
            #if DEBUG
            if previousTick != nil { debugSample.updates += 1 }
            #endif
        }
        private func beginMeter() {
            guard meter == nil, ScrollDiagnostics.shared.enabled,
                  callbacks?.mode == .overview || callbacks?.mode == .multiSource else { return }
            sample = ScrollSample()
            let link = CADisplayLink(target: self, selector: #selector(measure(_:)))
            link.add(to: .main, forMode: .common)
            meter = link
        }
        private func finishMeter() {
            meter?.invalidate()
            meter = nil
            if let mode = callbacks?.mode, sample.callback.count > 0 {
                ScrollDiagnostics.shared.record(sample, mode: mode)
            }
            sample = ScrollSample()
        }
        @objc private func measure(_ link: CADisplayLink) {
            guard let scroll, scroll.isDragging || scroll.isDecelerating else { finishMeter(); return }
            sample.tick(now: CACurrentMediaTime(), timestamp: link.timestamp, pan: scroll.panGestureRecognizer.state)
        }

        #if DEBUG
        // Record run-loop cadence only while dragging/decelerating on fixed fixtures.
        private var probeLink: CADisplayLink?
        private var previousTick: CFTimeInterval?
        private var intervals: [Double] = []
        private var debugSample = ScrollSample()
        private static var sampleNumber = 0

        @objc private func sampleScroll(_ link: CADisplayLink) {
            guard let scroll, scroll.isDragging || scroll.isDecelerating else {
                previousTick = nil
                guard !intervals.isEmpty else { return }
                Self.sampleNumber += 1
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("scroll-\(Self.sampleNumber).json")
                try? JSONEncoder().encode(intervals).write(to: file)
                let stats = debugSample
                let details = ["callback25": stats.callback.over25, "callback50": stats.callback.over50,
                               "drag25": stats.draggingLong, "inertia25": stats.deceleratingLong,
                               "dragCount": stats.draggingCount, "inertiaCount": stats.deceleratingCount,
                               "updates": stats.updates, "count": stats.callback.count]
                try? JSONEncoder().encode(details).write(to: file.appendingPathExtension("stats"))
                intervals.removeAll(keepingCapacity: true)
                return
            }
            if previousTick == nil { debugSample = ScrollSample() }
            debugSample.tick(now: CACurrentMediaTime(), timestamp: link.timestamp, pan: scroll.panGestureRecognizer.state)
            if let previousTick { intervals.append((link.timestamp - previousTick) * 1000) }
            previousTick = link.timestamp
        }
        #endif

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            isUserInteractionEnabled = false
            var ancestor = superview
            while let node = ancestor {
                if let host = node as? UIScrollView {
                    scroll = host
                    #if DEBUG
                    if WeatherFixture.isHome && ProcessInfo.processInfo.arguments.contains("-scrollSample") {
                        let link = CADisplayLink(target: self, selector: #selector(sampleScroll(_:)))
                        link.add(to: .main, forMode: .common)
                        probeLink = link
                    }
                    #endif
                    host.panGestureRecognizer.addTarget(self, action: #selector(track(_:)))
                    return
                }
                ancestor = node.superview
            }
        }

        func detach() {
            finishMeter()
            #if DEBUG
            probeLink?.invalidate()
            probeLink = nil
            previousTick = nil
            intervals.removeAll(keepingCapacity: true)
            #endif
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(track(_:)))
            scroll = nil
            eligible = false
        }

        @objc private func track(_ pan: UIPanGestureRecognizer) {
            guard let scroll, let callbacks else { return }
            let translation = pan.translation(in: window)
            let size = CGSize(width: translation.x, height: translation.y)
            let offset = scroll.contentOffset.y + scroll.adjustedContentInset.top
            switch pan.state {
            case .began:
                callbacks.activity.begin(scroll)
                beginMeter()
                eligible = offset <= 1 && pan.velocity(in: window).y > 0
            case .changed:
                if eligible { callbacks.changed(HomeDisplayPreferences.distance(size)) }
            case .ended:
                if eligible {
                    let distance = HomeDisplayPreferences.distance(size)
                    callbacks.ended(offset < -5 ? distance : 0)
                }
                eligible = false
                callbacks.horizontal(size)
            case .cancelled, .failed:
                eligible = false
                callbacks.ended(0)
            default: break
            }
        }
    }
}

struct HomeForecastSelection {
    let cityID: String?
    let latitude: Double
    let longitude: Double
    let fetchedAt: Date
    let date: Date

    init(cityID: String?, snapshot: WeatherSnapshot, date: Date) {
        self.cityID = cityID
        latitude = snapshot.location.latitude
        longitude = snapshot.location.longitude
        fetchedAt = snapshot.fetchedAt
        self.date = date
    }

    func resolve(cityID: String?, snapshot: WeatherSnapshot) -> HourlyPoint? {
        guard self.cityID == cityID, latitude == snapshot.location.latitude,
              longitude == snapshot.location.longitude, fetchedAt == snapshot.fetchedAt,
              (60...86400).contains(date.timeIntervalSince(fetchedAt)) else { return nil }
        return snapshot.hourly.prefix(24).first { $0.time == date }
    }
}

@MainActor
struct HomeContainerView: View {

    let viewModel: WeatherViewModel
    let appearance: AppearanceStore
    let activityManager: WeatherActivityManager

    @State private var navigation: NavigationPath = NavigationPathStore.shared.restore().path
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.weatherTheme) private var theme

    @State private var selectedMode: WeatherViewMode = WeatherViewMode.load()
    @StateObject private var attributionCoordinator = SourceAttributionCoordinator()
    @State private var radarModel = RadarCardModel()
    @State private var typhoonModel = TyphoonCardModel()
    @State private var satelliteModel = SatelliteCardModel()
    @State private var floodModel = FloodCardModel()
    @State private var earthquakeModel = EarthquakeCardModel()
    @State private var qWeatherModel = QWeatherCardModel()
    @State private var reference: ReferenceReadings?

    private var referenceRequest: ReferenceRequest? {
        guard case .loaded(let snapshot) = viewModel.state,
              let city = viewModel.directory.selectedCity,
              let bundle = viewModel.resolvedBundle,
              bundle.primarySourceID == .qWeather || bundle.primarySourceID == .caiyun else { return nil }
        // The directory switches immediately, while the previous forecast can remain
        // visible until the new request finishes. Never pair the two cities.
        #if DEBUG
        if !WeatherFixture.isHome && !ReferenceRequest.matches(snapshot, city: city) { return nil }
        #else
        guard ReferenceRequest.matches(snapshot, city: city) else { return nil }
        #endif
        let point = viewModel.resolvedCoordinateForRadar
        return ReferenceRequest(latitude: point.latitude, longitude: point.longitude,
                                primary: bundle.primarySourceID, fetchedAt: snapshot.fetchedAt, cityID: city.id)
    }
    private let credentialStore = SourceCredentialStore.shared

    /// 全屏纯净实景开关。
    @State private var isPureScene: Bool
    @State private var selection: HomeForecastSelection?
    @State private var activity = HomeScrollActivity()
    @AppStorage("zs.weather.homeScene") private var homeScene = true
    /// 二段下拉状态。
    @State private var pull = PullProgress()

    init(viewModel: WeatherViewModel,
         appearance: AppearanceStore,
         activityManager: WeatherActivityManager) {
        self.viewModel = viewModel
        self.appearance = appearance
        self.activityManager = activityManager
        _isPureScene = State(initialValue: HomeDisplayPreferences.coldStartPure)
    }

    var body: some View {
        let activityCity: City? = viewModel.directory.selectedCity
        return NavigationStack(path: $navigation) {
            ZStack {
                rootContent
            }
            .navigationBarHidden(true)
            .onChange(of: activityCity?.id) { _, _ in selection = nil }
            .onChange(of: lastUpdatedDate) { _, _ in selection = nil }
            .onChange(of: selectedMode) { _, _ in selection = nil }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .background || newPhase == .inactive else { return }
                NavigationPathStore.shared.save(navigation)
            }
            .onOpenURL { url in
                AppRouter.shared.handle(url: url, viewModel: viewModel)
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                AppRouter.shared.handle(activity: activity, viewModel: viewModel)
            }
            .onContinueUserActivity(WeatherSpotlight.activityType) { activity in
                AppRouter.shared.handle(activity: activity, viewModel: viewModel)
            }
            .userActivity(WeatherSpotlight.activityType) { activity in
                guard let city = activityCity else { return }
                activity.title = WeatherSpotlight.activityTitle(cityName: city.name)
                activity.userInfo = WeatherSpotlight.userInfo(cityID: city.id)
                activity.isEligibleForHandoff = true
                activity.isEligibleForSearch = true
                activity.isEligibleForPrediction = true
            }
            .onChange(of: AppRouter.shared.pendingRoute) { _, pending in
                handleRouterRoute(pending)
            }
            .task {
                if let pending = AppRouter.shared.pendingRoute {
                    handleRouterRoute(pending)
                }
            }
            .task {
                await indexCitiesForSpotlight()
            }
            .onChange(of: spotlightSignature) { _, _ in
                Task { await indexCitiesForSpotlight() }
            }
            .task(id: referenceRequest) {
                guard let request = referenceRequest else { reference = nil; return }
                guard reference?.request != request else { return }
                #if DEBUG
                if WeatherFixture.isHome {
                    reference = WeatherFixture.reference(for: request)
                    return
                }
                #endif
                let result = await ReferenceReadings.load(request)
                guard !Task.isCancelled, referenceRequest == request else { return }
                reference = result
            }
            .task(id: attributionRefreshKey) {
                #if DEBUG
                if WeatherFixture.isHome { return }
                #endif
                guard let city = viewModel.directory.selectedCity else { return }
                let primary: PrimarySolarInput
                if case .loaded(let snapshot) = viewModel.state {
                    primary = PrimarySolarInput(sunrise: snapshot.sunrise, sunset: snapshot.sunset)
                } else {
                    primary = PrimarySolarInput()
                }
                await attributionCoordinator.refresh(for: city,
                                                     primarySolar: primary,
                                                     now: Date(),
                                                     primarySourceID: viewModel.activePrimarySourceID)
            }
            // 台风入口也在实况页。其余专题仅在真正打开时取数。
            .task {
                #if DEBUG
                if WeatherFixture.isHome { return }
                #endif
                if !CardVisibilityStore.isHidden(.typhoon), case .idle = typhoonModel.state {
                    await typhoonModel.load(year: nil)
                }
            }
            .task(id: detailRequest) {
                #if DEBUG
                if WeatherFixture.isHome {
                    if WeatherFixture.showSources, let preview = WeatherFixture.forecastCard() {
                        qWeatherModel.use(preview)
                    }
                    return
                }
                #endif
                guard let request = detailRequest else { return }
                await loadDetails(request)
            }
            .onChange(of: credentialStore.revision) { _, _ in
                Task { @MainActor in
                    await viewModel.refreshForConfigurationChange()
                }
            }
            .navigationDestination(for: CityRoute.self) { route in
                switch route {
                case .cities:
                    CityListView(viewModel: viewModel)
                case .settings:
                    SettingsView(lastUpdated: lastUpdatedDate,
                                 currentBundle: viewModel.resolvedBundle,
                                 timeZone: viewModel.selectedTimeZone,
                                 freshnessWindow: viewModel.freshnessWindowInterval,
                                 appearance: appearance,
                                 reminderScheduler: viewModel.reminderSchedulerForSettings,
                                 activityManager: activityManager,
                                 credentialStore: SourceCredentialStore.shared)
                }
            }
        }
    }

    struct DetailRequest: Equatable {
        let mode: WeatherViewMode
        let cityID: String
        let latitude: Double
        let longitude: Double
        let revision: Int
        var forecastTime: Date? = nil
    }

    @State private var completedRequests: [WeatherViewMode: (key: DetailRequest, time: Date)] = [:]

    private var detailRequest: DetailRequest? {
        guard selectedMode != .overview, !isPureScene, let city = viewModel.directory.selectedCity else { return nil }
        if case .loaded(let snapshot) = viewModel.state,
           !ReferenceRequest.matches(snapshot, city: city) { return nil }
        let point = viewModel.resolvedCoordinateForRadar
        return DetailRequest(mode: selectedMode, cityID: city.id,
                             latitude: point.latitude, longitude: point.longitude,
                             revision: selectedMode == .multiSource ? credentialStore.revision : 0,
                             forecastTime: selectedMode == .multiSource ? viewModel.resolvedBundle?.resolvedAt : nil)
    }

    // 独立实例隔离旧城的迟到响应。切回同城同页时短暂复用已加载内容。
    private func loadDetails(_ request: DetailRequest) async {
        if let recent = completedRequests[request.mode], recent.key == request,
           Date().timeIntervalSince(recent.time) < 90 { return }
        completedRequests.removeValue(forKey: request.mode)
        let lat = request.latitude
        let lon = request.longitude
        switch request.mode {
        case .overview:
            return
        case .radar:
            guard !CardVisibilityStore.isHidden(.radar) else { return }
            let card = RadarCardModel()
            radarModel = card
            await card.load(cityID: request.cityID, latitude: lat, longitude: lon)
        case .multiSource:
            guard !CardVisibilityStore.isHidden(.qWeather) else { return }
            let card = QWeatherCardModel()
            if let saved = viewModel.cachedQWeatherCard(latitude: lat, longitude: lon) {
                card.use(saved)
                qWeatherModel = card
            } else {
                qWeatherModel = card
                await card.load(latitude: lat, longitude: lon)
            }
        case .pro:
            let flood = FloodCardModel()
            let quake = EarthquakeCardModel()
            floodModel = flood
            earthquakeModel = quake
            let showFlood = !CardVisibilityStore.isHidden(.flood)
            let showQuake = !CardVisibilityStore.isHidden(.earthquake)
            async let water: Void = {
                if showFlood { await flood.load(latitude: lat, longitude: lon) }
            }()
            if showQuake { await quake.load(latitude: lat, longitude: lon) }
            await water
        }
        guard !Task.isCancelled, detailRequest == request else { return }
        completedRequests[request.mode] = (request, Date())
    }

    // MARK: - 状态分支

    @ViewBuilder
    private var rootContent: some View {
        switch viewModel.state {
        case .loading:
            HomeSceneBackdrop(snapshot: nil, intensity: 0)
            loadingView

        case .loaded(let snapshot):
            sceneRoot(snapshot: snapshot,
                      footerText: "更新于 \(timeText(snapshot.fetchedAt))",
                      footerHighlighted: false)

        case .failed(let cached, let message):
            if let cached {
                sceneRoot(snapshot: cached,
                          footerText: "更新于 \(timeText(cached.fetchedAt)) · \(message)",
                          footerHighlighted: true)
            } else {
                HomeSceneBackdrop(snapshot: nil, intensity: 0)
                emptyView(message: message)
            }
        }
    }



    private func sceneRoot(snapshot: WeatherSnapshot,
                           footerText: String,
                           footerHighlighted: Bool) -> some View {
        let preview = selection?.resolve(cityID: viewModel.directory.selectedCity?.id, snapshot: snapshot)
        return ZStack(alignment: .top) {
            if isPureScene {
                PureWeatherSceneView(snapshot: snapshot,
                                     terrain: viewModel.terrainProfile,
                                     aqi: viewModel.airQuality?.usAqi,
                                     timeZone: viewModel.selectedTimeZone,
                                     initialDate: preview?.time,
                                     onExit: exitPureScene)
                    .id(viewModel.directory.selectedCity?.id)
                    .transition(.opacity)
                    .zIndex(3)
            } else {
                if homeScene && selectedMode == .overview && navigation.isEmpty {
                    HomeWeatherStage(snapshot: snapshot, date: preview?.time ?? snapshot.fetchedAt,
                                     timeZone: viewModel.selectedTimeZone, aqi: viewModel.airQuality?.usAqi,
                                     terrain: viewModel.terrainProfile, activity: activity)
                } else {
                    HomeSceneBackdrop(snapshot: snapshot, intensity: preview == nil ? 0 : 0.6,
                                      preview: preview, timeZone: viewModel.selectedTimeZone)
                }
                GeometryReader { viewport in
                    VStack(spacing: 10) {
                        homeScroll(snapshot: snapshot, viewportHeight: viewport.size.height,
                                   footerText: footerText, footerHighlighted: footerHighlighted)
                        bottomDock(preview: preview)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .zIndex(1)

                if scenicDock {
                    PullIndicator(progressState: pull, isScenic: true)
                        .weatherTheme(.dark)
                        .environment(\.colorScheme, .dark)
                        .zIndex(4)
                } else {
                    PullIndicator(progressState: pull, isScenic: false)
                        .zIndex(4)
                }
            }
        }
    }

    private func homeScroll(snapshot: WeatherSnapshot, viewportHeight: CGFloat,
                            footerText: String,
                            footerHighlighted: Bool) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            WeatherDetailFeedView(
                snapshot: snapshot,
                viewModel: viewModel,
                attributionCoordinator: attributionCoordinator,
                radarModel: radarModel,
                typhoonModel: typhoonModel,
                satelliteModel: satelliteModel,
                floodModel: floodModel,
                earthquakeModel: earthquakeModel,
                qWeatherModel: qWeatherModel,
                referenceRequest: referenceRequest,
                reference: reference?.request == referenceRequest ? reference : nil,
                selectedMode: $selectedMode,
                footerText: footerText,
                footerHighlighted: footerHighlighted,
                onOpenPure: enterPureScene,
                viewportHeight: viewportHeight,
                previewDate: Binding(get: {
                    selection?.resolve(cityID: viewModel.directory.selectedCity?.id, snapshot: snapshot)?.time
                }, set: { date in
                    selection = date.map {
                        HomeForecastSelection(cityID: viewModel.directory.selectedCity?.id, snapshot: snapshot, date: $0)
                    }
                })
            )
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .background(HomePanObserver(mode: selectedMode, activity: activity, changed: updatePull, ended: endPull, horizontal: swipeCity))
        }
        .clipped()
        .mask(
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18)
            }
        )
        .id(selectedMode)
        .accessibilityIdentifier("home.scroll")
        .onDisappear { resetPull() }
        .allowsHitTesting(!isPureScene)
    }

    // MARK: - 二段下拉状态机

    private func updatePull(_ distance: CGFloat) {
        let next = HomeDisplayPreferences.stage(distance)
        if next > pull.stage {
            UIImpactFeedbackGenerator(style: next == 2 ? .medium : .light).impactOccurred()
        }
        pull.stage = next
        // Avoid invalidating the whole feed for every subpixel of rubber banding.
        pull.distance = min((distance / 5).rounded(.down) * 5, HomeDisplayPreferences.deepPullThreshold)
    }

    private func endPull(_ distance: CGFloat) {
        let stage = HomeDisplayPreferences.stage(distance)
        resetPull()
        guard !isPureScene else { return }
        if stage == 2 { enterPureScene() }
        else if stage == 1 {
            #if DEBUG
            if WeatherFixture.isHome { return }
            #endif
            Task { await viewModel.refresh() }
        }
    }

    private func resetPull() {
        pull.distance = 0
        pull.stage = 0
    }

    // MARK: - 纯净实景切换 / 横向切城

    private func enterPureScene() {
        guard !isPureScene else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        resetPull()
        withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
            isPureScene = true
        }
    }

    private func exitPureScene() {
        withAnimation(.easeInOut(duration: 0.32)) {
            isPureScene = false
        }
    }

    private func swipeCity(_ translation: CGSize) {
        guard !isPureScene else { return }
        let width = translation.width
        guard abs(width) > max(60, abs(translation.height) * 1.4) else { return }
        let cities = viewModel.directory.displayCities
        guard cities.count > 1, let selectedID = viewModel.directory.selectedID,
              let index = cities.firstIndex(where: { $0.id == selectedID }) else { return }
        let target = width < 0 ? index + 1 : index - 1
        guard cities.indices.contains(target) else { return }
        Task { await viewModel.select(cities[target].id) }
    }

    // MARK: - 底部极简悬浮 Dock

    private var scenicDock: Bool { homeScene && selectedMode == .overview }
    private var dockAccent: Color { scenicDock ? Color(red: 0.64, green: 0.89, blue: 1) : theme.accent }
    private var dockSurface: Color {
        scenicDock ? Color(red: 0.025, green: 0.084, blue: 0.15).opacity(0.89) : theme.surface
    }

    private func bottomDock(preview: HourlyPoint?) -> some View {
        VStack(spacing: 8) {
            if let point = preview {
                HStack(spacing: 12) {
                    Button(action: enterPureScene) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("预报 · " + WeatherTimeFormatter.string(from: point.time, format: "M月d日 HH:mm", timeZone: viewModel.selectedTimeZone))
                                .font(.caption2)
                            Text("\(PureWeatherSceneView.temperatureText(point.temperature))  \(WMOCodeMapper.description(for: point.weatherCode))  ›")
                                .font(.subheadline.bold())
                            if let precipitation = PureWeatherSceneView.precipitationText(point) {
                                Text(precipitation).font(.caption2)
                            }
                        }
                        .frame(minHeight: 40)
                    }
                    .accessibilityIdentifier("home.preview")
                    Spacer(minLength: 0)
                    Button("回到现在") { selection = nil }
                        .font(.subheadline)
                        .frame(minHeight: 40)
                        .foregroundStyle(dockAccent)
                        .accessibilityIdentifier("home.now")
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 3)
                .foregroundStyle(scenicDock ? Color.white : theme.primaryText)
                .background {
                    if scenicDock {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(dockSurface.opacity(0.76))
                        }
                        .environment(\.colorScheme, .dark)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(dockSurface.opacity(0.84))
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke((scenicDock ? Color.white : theme.primaryText).opacity(0.18), lineWidth: 0.7)
                )
                .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
                .padding(.horizontal, 16)
            }
            HStack(spacing: 2) {
                dockModeButton(.overview)
                dockModeButton(.multiSource)
                dockModeButton(.radar)
                dockModeButton(.pro)
                Rectangle()
                    .fill((scenicDock ? Color.white : theme.secondaryText).opacity(0.30))
                    .frame(width: 0.5, height: 18)
                    .padding(.horizontal, 4)
                Button(action: enterPureScene) {
                    VStack(spacing: 2) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 15, weight: .semibold))
                        Text("纯净")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(dockAccent)
                    .frame(minWidth: 44, maxWidth: 57, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("进入纯净实景天气")
                .accessibilityIdentifier("home.pure")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                let shape = Capsule(style: .continuous)
                if scenicDock {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(dockSurface.opacity(0.76))
                    }
                    .environment(\.colorScheme, .dark)
                } else {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(dockSurface.opacity(0.84))
                    }
                }
            }
            .overlay(
                Capsule(style: .continuous)
                    .stroke((scenicDock ? Color.white : theme.primaryText).opacity(0.22), lineWidth: 0.8)
            )
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
    }

    private func dockModeButton(_ mode: WeatherViewMode) -> some View {
        let selected = selectedMode == mode
        return Button {
            guard mode != selectedMode else { return }
            selectedMode = mode
            mode.save()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                Text(mode.title)
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? dockAccent : (scenicDock ? Color.white.opacity(0.86) : theme.secondaryText))
            .frame(minWidth: 44, maxWidth: 57, minHeight: 44)
            .background(
                selected ? dockAccent.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mode." + mode.rawValue)
        .accessibilityLabel("\(mode.title)，\(mode.subtitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 占位视图

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(theme.accent)
            Text("正在定位并获取天气…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 38))
                .foregroundStyle(theme.secondaryText)
            Text("暂无天气数据")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(theme.primaryText)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(theme.secondaryText)
                .multilineTextAlignment(.center)
            Button {
                Task { await viewModel.refresh() }
            } label: {
                Text("重试")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.background)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(theme.accent, in: Capsule())
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 路由 / Spotlight / 时间格式

    private var lastUpdatedDate: Date? {
        if case .loaded(let snapshot) = viewModel.state { return snapshot.fetchedAt }
        if case .failed(let cached, _) = viewModel.state { return cached?.fetchedAt }
        return nil
    }

    /// 辅助源归因刷新键：城市、主源或首次加载完成变化时重跑，避免凭据更新后仍记旧主源。
    private var attributionRefreshKey: String {
        let cityID = viewModel.directory.selectedCity?.id ?? "-"
        let primary = viewModel.activePrimarySourceID.rawValue
        let loaded: Bool
        if case .loaded = viewModel.state {
            loaded = true
        } else {
            loaded = false
        }
        return "\(cityID)|\(primary)|\(loaded)"
    }

    private func dateTimeText(_ date: Date) -> String {
        WeatherTimeFormatter.string(from: date, format: "M月d日 HH:mm",
                                    timeZone: viewModel.selectedTimeZone)
    }

    private func timeText(_ date: Date) -> String {
        WeatherTimeFormatter.string(from: date, format: "HH:mm",
                                    timeZone: viewModel.selectedTimeZone)
    }

    private var spotlightSignature: String {
        let cityIDs: String = viewModel.directory.cities.map { $0.id }.joined(separator: ",")
        let temperatures: String = viewModel.snapshotsByCity
            .map { "\($0.key)=\(Self.signatureTemperature($0.value.temperature))" }
            .sorted()
            .joined(separator: ",")
        return "\(cityIDs)#\(temperatures)"
    }

    private static func signatureTemperature(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "--" }
        return "\(Int(celsius.rounded()))"
    }

    private func indexCitiesForSpotlight() async {
        do {
            try await SpotlightIndexer.shared.index(cities: viewModel.directory.cities,
                                                    snapshotByCityID: viewModel.snapshotsByCity)
        } catch {
            print("[HomeContainerView] 系统搜索索引写入失败（不影响天气取数）：\(error)")
        }
    }

    private func handleRouterRoute(_ pending: AppRouter.PendingRoute?) {
        guard let consumed = AppRouter.shared.consume(pending, viewModel: viewModel) else { return }
        switch consumed {
        case .searchCity:
            navigation.append(CityRoute.cities)
        case .settings:
            navigation.append(CityRoute.settings)
        case .refresh:
            break
        }
    }
}

@MainActor
private final class SceneFrameCache {
    struct Key: Equatable {
        let snapshot: WeatherSnapshot
        let date: Date
        let timeZoneID: String
        let aqi: Int?
        let terrain: TerrainProfile?
    }

    private var cachedKey: Key?
    private var cachedFrame: WeatherSceneFrame?

    func resolve(key: Key, build: () -> WeatherSceneFrame) -> WeatherSceneFrame {
        if let cachedFrame, cachedKey == key {
            return cachedFrame
        }
        let next = build()
        cachedKey = key
        cachedFrame = next
        return next
    }
}

@MainActor
private struct HomeWeatherStage: View {
    let snapshot: WeatherSnapshot
    let date: Date
    let timeZone: TimeZone
    let aqi: Int?
    let terrain: TerrainProfile?
    @ObservedObject var activity: HomeScrollActivity
    @Environment(\.weatherTheme) private var theme
    @Environment(\.scenePhase) private var phase
    @AppStorage("zs.weather.homeFollowEngine") private var follow = false
    @State private var constrained = Self.isConstrained
    /// 轻量缓存天文 + 逐小时采样结果，避免滚动切换 activity.moving 时反复重算。
    @State private var frameCache = SceneFrameCache()

    private static var isConstrained: Bool {
        let info = ProcessInfo.processInfo
        return HomeRenderPolicy.constrained(lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState)
    }

    var body: some View {
        let key = SceneFrameCache.Key(snapshot: snapshot,
                                      date: date,
                                      timeZoneID: timeZone.identifier,
                                      aqi: aqi,
                                      terrain: terrain)
        let frame = frameCache.resolve(key: key) {
            WeatherSceneFrame(snapshot: snapshot, date: date, timeZone: timeZone, aqi: aqi, terrain: terrain)
        }
        ZStack {
            theme.background
            if phase == .active {
                PureWeatherStageView(site: frame.site, state: frame.state, previewMode: follow ? nil : .b)
                    .environment(\.homeRenderPolicy, HomeRenderPolicy(scrolling: activity.moving, constrained: constrained))
                    .accessibilityHidden(true)
                LinearGradient(stops: [
                    .init(color: Color(red: 0.02, green: 0.07, blue: 0.14).opacity(0.45), location: 0),
                    .init(color: .black.opacity(0.19), location: 0.36),
                    .init(color: .clear, location: 0.62),
                    .init(color: .black.opacity(0.14), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            constrained = Self.isConstrained
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            constrained = Self.isConstrained
        }
        .onChange(of: phase) { _, _ in constrained = Self.isConstrained }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - 轻量渐变背景

@MainActor
private struct HomeSceneBackdrop: View {

    let snapshot: WeatherSnapshot?
    let intensity: CGFloat
    var preview: HourlyPoint? = nil
    var timeZone: TimeZone = .current
    @Environment(\.weatherTheme) private var theme
    @AppStorage("zs.weather.homeDrift") private var drift = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    private var palette: [Color] {
        let code = preview?.weatherCode ?? snapshot?.weatherCode ?? 0
        let daylight: Bool
        if let preview, let snapshot {
            daylight = PureWeatherSceneView.skyState(snapshot: snapshot, date: preview.time, timeZone: timeZone).isDaylight
        } else {
            daylight = snapshot?.isDay ?? true
        }
        if !daylight {
            return [Color(red: 0.035, green: 0.06, blue: 0.16), .indigo.opacity(0.6), .black]
        }
        if code >= 45 { return [.indigo, .gray, .cyan.opacity(0.45)] }
        if code >= 2 { return [.blue.opacity(0.72), .gray.opacity(0.55), .white] }
        return [.blue, .cyan.opacity(0.7), Color(red: 1, green: 0.86, blue: 0.66)]
    }

    var body: some View {
        LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                if drift && !reduceMotion && phase == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled {
                    HomeLightDrift()
                }
            }
            .overlay(theme.background.opacity(Double(max(0.16, 0.76 - 0.60 * intensity))))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

private struct HomeLightDrift: View {
    @State private var moving = false
    var body: some View {
        RadialGradient(colors: [.white.opacity(0.22), .clear], center: .center,
                       startRadius: 0, endRadius: 190)
            .offset(x: moving ? 130 : -130, y: -140)
            .onAppear {
                withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { moving = true }
            }
    }
}

@Observable private final class PullProgress {
    var distance: CGFloat = 0
    var stage = 0
}

private struct PullIndicator: View {
    let progressState: PullProgress
    var isScenic: Bool = false
    @Environment(\.weatherTheme) private var theme
    private var pullStage: Int { progressState.stage }
    private var pullDistance: CGFloat { progressState.distance }
    private var pullDeepArmed: Bool { pullStage == 2 }
    private var indicatorAccent: Color {
        isScenic ? Color(red: 0.64, green: 0.89, blue: 1) : theme.accent
    }
    private var indicatorText: Color {
        isScenic ? .white : theme.primaryText
    }
    private var pullLabel: String {
        if pullDeepArmed {
            return "松开进入纯净天气"
        }
        if pullDistance >= HomeDisplayPreferences.refreshPullThreshold {
            return "松开刷新 · 继续下拉进入纯净"
        }
        return "下拉刷新"
    }

    private var pullIconName: String {
        if pullDeepArmed {
            return "sparkles"
        }
        if pullDistance >= HomeDisplayPreferences.refreshPullThreshold {
            return "arrow.down.to.line"
        }
        return "arrow.down"
    }

    @ViewBuilder
    var body: some View {
        if pullDistance > 8 {
            let progress = min(1, max(0, pullDistance / max(HomeDisplayPreferences.deepPullThreshold, 1)))
            let isDeep = pullDeepArmed || pullDistance >= HomeDisplayPreferences.deepPullThreshold
            VStack(spacing: 0) {
                VStack(spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: pullIconName)
                            .font(.system(size: 11, weight: .semibold))
                        Text(pullLabel)
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(isDeep || pullDistance >= HomeDisplayPreferences.refreshPullThreshold
                                     ? indicatorAccent : indicatorText)
                    Capsule(style: .continuous)
                        .fill(indicatorText.opacity(0.14))
                        .frame(width: 96, height: 3)
                        .overlay(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(isDeep ? indicatorAccent : indicatorText.opacity(0.58))
                                .frame(width: 96 * progress, height: 3)
                        }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    let shape = Capsule(style: .continuous)
                    if isScenic {
                        ZStack {
                            shape.fill(.ultraThinMaterial)
                            shape.fill(Color(red: 0.025, green: 0.084, blue: 0.15).opacity(0.72))
                        }
                        .environment(\.colorScheme, .dark)
                    } else {
                        ZStack {
                            shape.fill(.ultraThinMaterial)
                            shape.fill(theme.surface.opacity(0.88))
                        }
                    }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(isDeep ? indicatorAccent.opacity(0.55) : indicatorText.opacity(isScenic ? 0.22 : 0.14),
                                lineWidth: 0.9)
                )
                .scaleEffect(isDeep ? 1.05 : 1.0)
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: pullStage)
                Spacer(minLength: 0)
            }
            .padding(.top, 14)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

}
