//
//  HomeContainerView.swift
//  ZhishengWeather（主 App target）
//
//  主屏容器：NavigationStack / 深链与快捷方式路由 / 共享刷新任务 /
//  二段下拉状态机（0–70pt 刷新，70–115pt 深拉过渡，>=115pt 进入纯净实景）/
//  左右滑动切城 / 底部极简悬浮 Dock（多源·雷达·观测·纯净）。
//

import CoreSpotlight
import SwiftUI
import UIKit

private struct HomePullOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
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

    @State private var selectedMode: WeatherViewMode = WeatherViewMode.load()
    @StateObject private var attributionCoordinator = SourceAttributionCoordinator()
    @State private var radarModel = RadarCardModel()
    @State private var typhoonModel = TyphoonCardModel()
    @State private var satelliteModel = SatelliteCardModel()
    @State private var floodModel = FloodCardModel()
    @State private var earthquakeModel = EarthquakeCardModel()
    @State private var qWeatherModel = QWeatherCardModel()
    private let credentialStore = SourceCredentialStore.shared

    /// 全屏纯净实景开关。
    @State private var isPureScene: Bool
    /// 二段下拉状态。
    @State private var pullDistance: CGFloat = 0
    @State private var pullStage: Int = 0
    @State private var pullRefreshArmed = false
    @State private var pullDeepArmed = false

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
            .task(id: attributionRefreshKey) {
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
            .task(id: viewModel.directory.selectedCity?.id) {
                guard let city = viewModel.directory.selectedCity else { return }
                let resolved = viewModel.resolvedCoordinateForRadar
                let latitude = resolved.latitude
                let longitude = resolved.longitude
                let radarHidden = CardVisibilityStore.isHidden(.radar)
                let floodHidden = CardVisibilityStore.isHidden(.flood)
                let quakeHidden = CardVisibilityStore.isHidden(.earthquake)
                let qWeatherHidden = CardVisibilityStore.isHidden(.qWeather)
                let typhoonHidden = CardVisibilityStore.isHidden(.typhoon)
                var typhoonIsIdle = false
                if case .idle = typhoonModel.state { typhoonIsIdle = true }
                async let radar: Void = {
                    guard !radarHidden else { return }
                    await radarModel.load(cityID: city.id, latitude: latitude, longitude: longitude)
                }()
                async let flood: Void = {
                    guard !floodHidden else { return }
                    await floodModel.load(latitude: latitude, longitude: longitude)
                }()
                async let earthquake: Void = {
                    guard !quakeHidden else { return }
                    await earthquakeModel.load(latitude: latitude, longitude: longitude)
                }()
                async let qWeather: Void = {
                    guard !qWeatherHidden else { return }
                    await qWeatherModel.load(latitude: latitude, longitude: longitude)
                }()
                async let typhoon: Void = {
                    guard !typhoonHidden, typhoonIsIdle else { return }
                    await typhoonModel.load(year: nil)
                }()
                _ = await (radar, flood, earthquake, qWeather, typhoon)
            }
            // 凭据/国内首选源变更：主链路重新取数使国内高精度源立即生效，并刷新和风卡。
            .onChange(of: credentialStore.revision) { _, _ in
                Task { @MainActor in
                    await viewModel.refreshForConfigurationChange()
                    let resolved = viewModel.resolvedCoordinateForRadar
                    await qWeatherModel.load(latitude: resolved.latitude,
                                             longitude: resolved.longitude)
                }
            }
            .navigationDestination(for: CityRoute.self) { route in
                switch route {
                case .cities:
                    CityListView(viewModel: viewModel)
                case .settings:
                    SettingsView(lastUpdated: lastUpdatedDate,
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

    // MARK: - 状态分支

    @ViewBuilder
    private var rootContent: some View {
        switch viewModel.state {
        case .loading:
            HomeSceneBackdrop(snapshot: nil,
                              terrain: viewModel.terrainProfile,
                              timeZone: viewModel.selectedTimeZone,
                              intensity: 0)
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
                HomeSceneBackdrop(snapshot: nil,
                                  terrain: nil,
                                  timeZone: viewModel.selectedTimeZone,
                                  intensity: 0)
                emptyView(message: message)
            }
        }
    }

    private var deepFraction: CGFloat {
        let span = max(HomeDisplayPreferences.deepPullThreshold - HomeDisplayPreferences.refreshPullThreshold, 1)
        let extra = max(0, pullDistance - HomeDisplayPreferences.refreshPullThreshold)
        return min(1, extra / span)
    }

    private func sceneRoot(snapshot: WeatherSnapshot,
                           footerText: String,
                           footerHighlighted: Bool) -> some View {
        ZStack(alignment: .top) {
            HomeSceneBackdrop(snapshot: snapshot,
                              terrain: viewModel.terrainProfile,
                              timeZone: viewModel.selectedTimeZone,
                              intensity: deepFraction)

            if isPureScene {
                PureWeatherSceneView(snapshot: snapshot,
                                     terrain: viewModel.terrainProfile,
                                     aqi: viewModel.airQuality?.usAqi,
                                     timeZone: viewModel.selectedTimeZone,
                                     onExit: exitPureScene)
                    .transition(.opacity)
                    .zIndex(3)
            } else {
                homeScroll(snapshot: snapshot,
                           footerText: footerText,
                           footerHighlighted: footerHighlighted)
                    .scaleEffect(1 - 0.045 * deepFraction, anchor: .top)
                    .opacity(1 - 0.55 * Double(deepFraction))
                    .offset(y: min(pullDistance * 0.10, 10))
                    .zIndex(1)

                pullCapsule
                    .zIndex(4)

                bottomDock
                    .zIndex(5)
            }
        }
    }

    private func homeScroll(snapshot: WeatherSnapshot,
                            footerText: String,
                            footerHighlighted: Bool) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            GeometryReader { geometry in
                Color.clear
                    .preference(key: HomePullOffsetKey.self,
                                value: geometry.frame(in: .named("homeScroll")).minY)
            }
            .frame(height: 0)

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
                selectedMode: $selectedMode,
                footerText: footerText,
                footerHighlighted: footerHighlighted,
                onOpenPure: enterPureScene
            )
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 128)
        }
        .mask(
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0.12)],
                               startPoint: .top,
                               endPoint: .bottom)
                    .frame(height: 64)
            }
            .ignoresSafeArea(edges: .bottom)
        )
        .coordinateSpace(name: "homeScroll")
        .onPreferenceChange(HomePullOffsetKey.self) { offset in
            handlePull(offset)
        }
        .simultaneousGesture(horizontalCitySwipe)
        .allowsHitTesting(!isPureScene)
    }

    // MARK: - 二段下拉状态机

    private var pullLabel: String {
        if pullDeepArmed || pullDistance >= HomeDisplayPreferences.deepPullThreshold {
            return "松开进入纯净二楼"
        }
        if pullDistance >= HomeDisplayPreferences.refreshPullThreshold {
            return "继续深拉 · 前往纯净二楼"
        }
        return "下拉刷新"
    }

    private var pullIconName: String {
        if pullDeepArmed || pullDistance >= HomeDisplayPreferences.deepPullThreshold {
            return "sparkles"
        }
        if pullDistance >= HomeDisplayPreferences.refreshPullThreshold {
            return "arrow.down.to.line"
        }
        return "arrow.down"
    }

    @ViewBuilder
    private var pullCapsule: some View {
        if pullDistance > 8 && !isPureScene {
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
                                     ? Theme.accent : Theme.primaryText)
                    Capsule(style: .continuous)
                        .fill(Theme.primaryText.opacity(0.12))
                        .frame(width: 96, height: 3)
                        .overlay(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(isDeep ? Theme.accent : Theme.primaryText.opacity(0.55))
                                .frame(width: 96 * progress, height: 3)
                        }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(isDeep ? Theme.accent.opacity(0.45) : Theme.primaryText.opacity(0.14),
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

    private func handlePull(_ rawOffset: CGFloat) {
        guard !isPureScene else { return }
        let offset = max(0, rawOffset)
        let refreshThreshold = HomeDisplayPreferences.refreshPullThreshold
        let deepThreshold = HomeDisplayPreferences.deepPullThreshold

        if offset > pullDistance {
            // 下拉阶段：跨段时给轻触觉反馈。
            if pullStage < 1 && offset >= refreshThreshold {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                pullStage = 1
            }
            if offset >= deepThreshold {
                if pullStage < 2 {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
                pullDeepArmed = true
                pullRefreshArmed = false
                pullStage = 2
            } else if offset >= refreshThreshold {
                pullRefreshArmed = true
            }
            pullDistance = offset
            return
        }

        // 回弹（松手）阶段：先判二段，再判一段。
        if pullDeepArmed && offset < deepThreshold - 22 {
            pullDeepArmed = false
            pullRefreshArmed = false
            resetPull()
            enterPureScene()
            return
        }
        if pullRefreshArmed && offset < refreshThreshold - 18 {
            pullRefreshArmed = false
            resetPull()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await viewModel.refresh() }
            return
        }
        if offset <= 0.5 {
            resetPull()
            return
        }
        pullDistance = offset
        // 用户主动把下拉回收到阈值以下但未松手：解除待触发，避免误触。
        if offset < refreshThreshold - 18 {
            pullRefreshArmed = false
            pullDeepArmed = false
            pullStage = 0
        }
    }

    private func resetPull() {
        pullDistance = 0
        pullStage = 0
        pullRefreshArmed = false
        pullDeepArmed = false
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

    private var horizontalCitySwipe: some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { value in
                guard !isPureScene else { return }
                let width = value.translation.width
                let height = value.translation.height
                guard abs(width) > max(60, abs(height) * 1.4) else { return }
                let cities = viewModel.directory.displayCities
                guard cities.count > 1,
                      let selectedID = viewModel.directory.selectedID,
                      let index = cities.firstIndex(where: { $0.id == selectedID }) else { return }
                let target = width < 0 ? index + 1 : index - 1
                guard cities.indices.contains(target) else { return }
                Task { await viewModel.select(cities[target].id) }
            }
    }

    // MARK: - 底部极简悬浮 Dock

    private var bottomDock: some View {
        VStack {
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                dockModeButton(.overview)
                dockModeButton(.multiSource)
                dockModeButton(.radar)
                dockModeButton(.pro)
                Rectangle()
                    .fill(Theme.secondaryText.opacity(0.25))
                    .frame(width: 0.5, height: 18)
                    .padding(.horizontal, 4)
                Button(action: enterPureScene) {
                    VStack(spacing: 2) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                        Text("纯净")
                            .font(.system(size: 9, weight: .medium))
                    }
                    .foregroundStyle(Theme.accent)
                    .frame(width: 46, height: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("进入纯净实景天气")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Theme.primaryText.opacity(0.12), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.10), radius: 14, y: 5)
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func dockModeButton(_ mode: WeatherViewMode) -> some View {
        let selected = selectedMode == mode
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                selectedMode = mode
            }
            mode.save()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                Text(mode.title)
                    .font(.system(size: 9, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
            .frame(width: 46, height: 38)
            .background(
                selected ? Theme.accent.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(mode.title)，\(mode.subtitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 占位视图

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Theme.accent)
            Text("正在定位并获取天气…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 38))
                .foregroundStyle(Theme.secondaryText)
            Text("暂无天气数据")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            Button {
                Task { await viewModel.refresh() }
            } label: {
                Text("重试")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Theme.accent, in: Capsule())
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

// MARK: - 主屏下层实景背景（常规模式收敛、深拉时渐显并微幅放大）

@MainActor
private struct HomeSceneBackdrop: View {

    let snapshot: WeatherSnapshot?
    let terrain: TerrainProfile?
    let timeZone: TimeZone
    let intensity: CGFloat

    @Environment(\.weatherTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    private var visualState: AtmosphereVisualState {
        let date = snapshot?.fetchedAt ?? Date()
        if let snapshot {
            return AtmosphereStateBuilder.state(snapshot: snapshot,
                                                date: date,
                                                timeZone: timeZone,
                                                terrain: terrain)
        }
        return AtmosphereStateBuilder.clearState(date: date,
                                                 latitude: 39.9042,
                                                 longitude: 116.4074,
                                                 timeZone: timeZone)
    }

    var body: some View {
        AtmosphereRendererView(state: visualState)
            .scaleEffect(1 + 0.055 * intensity, anchor: .bottom)
            .overlay(
                theme.background.opacity(Double(max(0.10, 0.72 - 0.62 * intensity)))
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
