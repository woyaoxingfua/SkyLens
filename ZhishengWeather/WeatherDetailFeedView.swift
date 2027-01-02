//
//  WeatherDetailFeedView.swift
//  ZhishengWeather（主 App target）
//
//  精简后的常规数据流：Hero + 情境智能卡（按需浮现）+ 尊重
//  HomeSectionOrder 排序/隐藏的区块列表（逐时/逐日/指标/空气/生活/月相），
//  以及多源 / 雷达 / 观测三种深度视角。顶部不再有常驻 4 格模式条。
//

import Combine
import SwiftUI

/// 常规数据流内容（由 HomeContainerView 放进可下拉的 ScrollView）。
@MainActor
struct WeatherDetailFeedView: View {

    let snapshot: WeatherSnapshot
    let viewModel: WeatherViewModel
    @ObservedObject var attributionCoordinator: SourceAttributionCoordinator
    let radarModel: RadarCardModel
    let typhoonModel: TyphoonCardModel
    let satelliteModel: SatelliteCardModel
    let floodModel: FloodCardModel
    let earthquakeModel: EarthquakeCardModel
    let qWeatherModel: QWeatherCardModel
    let referenceRequest: ReferenceRequest?
    let reference: ReferenceReadings?
    @Binding var selectedMode: WeatherViewMode
    var footerText: String
    var footerHighlighted: Bool
    var onOpenPure: () -> Void
    var viewportHeight: CGFloat
    @Binding var previewDate: Date?
    @AppStorage("zs.weather.homeScene") private var homeScene = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.weatherTheme) private var theme

    private var scenic: Bool { homeScene && selectedMode == .overview }
    private var headingInk: Color { scenic ? .white : theme.primaryText }
    private var detailInk: Color { scenic ? .white.opacity(0.93) : theme.secondaryText }
    /// 首页区块偏好的最近一次观察值（nil = 尚未收到变更，回退读静态存储）。
    @State private var observedSectionOrder: [HomeSection]?
    @State private var observedHiddenSections: Set<HomeSection>?

    private var credentialStore: SourceCredentialStore { SourceCredentialStore.shared }

    var body: some View {
        // 使用 LazyVStack 按需构建屏外区块，降低冷启动开销与常驻 TimelineView 数量。
        LazyVStack(alignment: .leading, spacing: 16) {
            topBar

            if viewModel.isCachedPayloadStale {
                noticeRow("缓存数据可能已过期（超过 \(Int(viewModel.freshnessWindowInterval / 60)) 分钟未更新）")
            }
            if let notice = viewModel.locationNotice {
                noticeRow(notice)
            }
            if let issue = viewModel.storageIssue {
                noticeRow(issue)
            }

            switch selectedMode {
            case .overview:
                overviewContent
            case .multiSource:
                multiSourceContent
            case .radar:
                radarContent
            case .pro:
                proContent
            }

            footerSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { reloadSectionLayout() }
        .onReceive(NotificationCenter.default.publisher(for: .homeSectionOrderDidChange)) { _ in
            reloadSectionLayout()
        }
    }

    // MARK: - 顶部栏（城市 · 区 + 街道，干净还给天空）

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            NavigationLink(value: CityRoute.cities) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(snapshot.location.displayCityTitle)
                            .font(.system(size: 25, weight: .semibold))
                            .foregroundStyle(headingInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(detailInk)
                    }
                    if let street = snapshot.location.displayStreetSubtitle {
                        Text(street)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(detailInk)
                            .lineLimit(1)
                    }
                    Text("更新于 \(dateTimeText(snapshot.fetchedAt))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(detailInk)
                }
                .shadow(color: .black.opacity(scenic ? 0.24 : 0), radius: 3, y: 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换城市，当前 \(snapshot.location.displayCityTitle)")

            Spacer(minLength: 6)

            HStack(spacing: 0) {
                NavigationLink(value: CityRoute.settings) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(headingInk.opacity(0.90))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("设置")

                Button {
                    Task { await viewModel.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(headingInk.opacity(0.90))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新")
            }
            .background {
                let shape = Capsule()
                if scenic {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color.black.opacity(0.24))
                    }
                    .environment(\.colorScheme, .dark)
                } else {
                    shape.fill(theme.surface.opacity(0.85))
                }
            }
            .overlay(Capsule().stroke(.white.opacity(scenic ? 0.25 : 0.14), lineWidth: 0.7))
        }
    }

    // MARK: - ① 实况（Hero + 情境卡 + 可排序区块）

    @ViewBuilder
    private var overviewContent: some View {
        let order = observedSectionOrder ?? HomeSectionOrder.current()
        let hidden = observedHiddenSections ?? HomeSectionOrder.hidden()
        if scenic {
            Group {
                contextualCards
            }
            .environment(\.scenicHomeBackdrop, true)
            .weatherTheme(.dark)
            .environment(\.colorScheme, .dark)
        } else {
            contextualCards
        }
        heroSection

        if scenic {
            Group {
                ForEach(order.filter { !hidden.contains($0) }) { section in
                    sectionView(section)
                }
            }
            .environment(\.scenicHomeBackdrop, true)
            .weatherTheme(.dark)
            .environment(\.colorScheme, .dark)
        } else {
            ForEach(order.filter { !hidden.contains($0) }) { section in
                sectionView(section)
            }
        }
    }

    private func reloadSectionLayout() {
        observedSectionOrder = HomeSectionOrder.current()
        observedHiddenSections = HomeSectionOrder.hidden()
    }

    /// 情境智能卡：有预警 / 2h 降水 / 多源明显分歧 / 活跃台风时才浮现；
    /// 风平浪静时整组隐藏，不留空槽。
    @ViewBuilder
    private var contextualCards: some View {
        if !CardVisibilityStore.isHidden(.warning),
           let warningState = viewModel.displayedOfficialWarning,
           case .active = warningState {
            OfficialWarningCard(state: warningState,
                                now: snapshot.fetchedAt,
                                timeZone: viewModel.selectedTimeZone)
        }

        if let alert = viewModel.resolvedBundle?.divergences.first {
            NavigationLink {
                SourceComparisonView(snapshot: snapshot,
                                     bundle: viewModel.resolvedBundle,
                                     timeZone: viewModel.selectedTimeZone, reference: reference?.patch)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.left.arrow.right.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.accentSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.primaryText)
                        Text(alert.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.secondaryText)
                }
                .weatherGlassCard(cornerRadius: 16, padding: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("多源分歧：\(alert.title)，点击查看逐字段对照")
        }

        if let minutely = snapshot.minutely15,
           MinutelyPrecipitationEngine.hasPrecipitation(minutely) {
            MinutelyPrecipitationCard(points: minutely,
                                      timeZone: viewModel.selectedTimeZone)
        }

        if case .active(let typhoons) = typhoonModel.state,
           let first = typhoons.first {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) { selectedMode = .radar }
                WeatherViewMode.radar.save()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "hurricane")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.24))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("活跃台风 · \(first.displayName)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.primaryText)
                        Text("点击进入雷达云图查看路径与风圈")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.secondaryText)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.secondaryText)
                }
                .weatherGlassCard(cornerRadius: 16, padding: 12)
            }
            .buttonStyle(.plain)
        }
    }

    private var heroSection: some View {
        ZStack(alignment: .top) {
            if scenic {
                Color.clear.frame(height: min(565, max(240, viewportHeight * 0.63)))
            }
            VStack(spacing: 10) {
                HStack(spacing: 9) {
                    WeatherSymbol(code: snapshot.weatherCode, isDay: snapshot.isDay, size: 29)
                    Text(snapshot.qWeatherObservation?.condition ?? WMOCodeMapper.description(for: snapshot.weatherCode))
                        .font(.title3.weight(.semibold))
                }
                .shadow(color: .black.opacity(scenic ? 0.28 : 0), radius: 5, y: 1)
                Text(Self.heroTemperatureText(snapshot.temperature))
                    .accessibilityIdentifier("home.temperature")
                    .font(.system(size: scenic ? 112 : 88, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.53)
                    .padding(.vertical, -12)
                    .shadow(color: .black.opacity(scenic ? 0.34 : 0), radius: 8, y: 2)
                HStack(spacing: 12) {
                    Text("体感 \(Int(snapshot.apparentTemperature.rounded()))°")
                    Capsule().fill(detailInk.opacity(0.45)).frame(width: 1, height: 14)
                    Label("\(Int(snapshot.dailyHigh.rounded()))°", systemImage: "arrow.up")
                        .accessibilityLabel("最高 \(Int(snapshot.dailyHigh.rounded())) 度")
                    Label("\(Int(snapshot.dailyLow.rounded()))°", systemImage: "arrow.down")
                        .accessibilityLabel("最低 \(Int(snapshot.dailyLow.rounded())) 度")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(detailInk)
                .shadow(color: .black.opacity(scenic ? 0.26 : 0), radius: 4, y: 1)
                if let summary = WeatherSummaryEngine.summary(for: snapshot) {
                    Text(summary)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background {
                            let shape = Capsule()
                            if scenic {
                                ZStack {
                                    shape.fill(.ultraThinMaterial)
                                    shape.fill(Color.black.opacity(0.26))
                                }
                                .environment(\.colorScheme, .dark)
                            } else {
                                shape.fill(theme.surface.opacity(0.82))
                            }
                        }
                        .overlay(Capsule().stroke(.white.opacity(scenic ? 0.16 : 0.0), lineWidth: 0.6))
                        .padding(.top, 6)
                }
                if scenic {
                    // 克制的纯净实景微入口提示，不打断大景留白。
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("轻点观景")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.52))
                    .padding(.top, 2)
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                    .accessibilityHidden(true)
                }
            }
            .foregroundStyle(headingInk)
            .padding(.top, scenic ? 38 : 8)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpenPure)
        .accessibilityAction(named: "进入纯净实景天气", onOpenPure)
    }

    // MARK: - 区块分发（HomeSectionOrder 生效）

    @ViewBuilder
    private func sectionView(_ section: HomeSection) -> some View {
        switch section {
        case .yesterday:
            YesterdayComparisonSection(yesterday: snapshot.yesterday,
                                       todayHigh: snapshot.dailyHigh,
                                       todayLow: snapshot.dailyLow)
        case .metrics:
            metricsSection
        case .airQuality:
            if let air = viewModel.airQuality {
                AirQualityCard(airQuality: air)
            } else if case .failed(let message) = viewModel.airState {
                noticeRow("空气质量暂不可用：\(message)")
            }
        case .hourly:
            hourlySection
        case .daily:
            if let daily = snapshot.daily, !daily.isEmpty {
                DailyForecastSection(daily: daily,
                                     latitude: snapshot.location.latitude,
                                     longitude: snapshot.location.longitude,
                                     snapshot: snapshot,
                                     timeZone: viewModel.selectedTimeZone)
            }
        case .lifeIndex:
            LifeIndexSection(items: LifeIndexEngine.indices(for: snapshot))
        case .moon:
            moonSection
        }
    }

    /// “现在”显示首页实况。保留该小时的降水概率和后续预报，不修改源快照。
    private var hourlyStripPoints: [HourlyPoint] {
        var points = Array(snapshot.hourly.prefix(24))
        if let first = points.first, first.time.timeIntervalSince(snapshot.fetchedAt) < 60,
           let temperature = snapshot.temperature, temperature.isFinite {
            points[0].temperature = temperature
            points[0].weatherCode = snapshot.weatherCode
        }
        return points
    }

    private var hourlySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(snapshot.hourly.count >= 24 ? "未来 24 小时" : "逐小时预报", symbol: "clock")
            HourlyStrip(points: hourlyStripPoints,
                        referenceDate: snapshot.fetchedAt,
                        selectedDate: previewDate,
                        onSelect: { previewDate = $0 },
                        timeZone: viewModel.selectedTimeZone,
                        sunrise: snapshot.sunrise,
                        sunset: snapshot.sunset)
            HourlyPrecipitationChart(points: Array(snapshot.hourly.prefix(24)),
                                     timeZone: viewModel.selectedTimeZone,
                                     embedded: true)
            if !snapshot.hourly.isEmpty {
                NavigationLink {
                    HourlyReadings(points: snapshot.hourly, timeZone: viewModel.selectedTimeZone)
                } label: {
                    Label("查看全部 \(snapshot.hourly.count) 小时指标", systemImage: "list.bullet.rectangle")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
        }
        .weatherGlassCard(cornerRadius: 20, padding: 14)
    }

    @ViewBuilder
    private var metricsSection: some View {
        let values = readings
        let splitForHero = scenic && !typeSize.isAccessibilitySize && values.count > 4
        let primaryValues = splitForHero ? Array(values.prefix(4)) : values
        let secondaryValues = splitForHero ? Array(values.dropFirst(4)) : []
        VStack(alignment: .leading, spacing: 12) {
            if !primaryValues.isEmpty {
                metricsGrid(for: primaryValues)
                    .padding(.bottom, scenic && secondaryValues.isEmpty ? 12 : 0)
            }
            if !secondaryValues.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("更多实况指标", symbol: "gauge.with.dots.needle.33percent")
                    readingGrid(for: secondaryValues)
                }
                .weatherGlassCard(cornerRadius: 20, padding: 14)
            }
            if let detail = snapshot.qWeatherObservation {
                ObservationSummary(detail: detail, snapshot: snapshot, timeZone: viewModel.selectedTimeZone)
            }
            fallbackSourceNote(standalone: true)
            fallbackCrossCheck
            HourlyWindChart(points: Array(snapshot.hourly.prefix(24)),
                            timeZone: viewModel.selectedTimeZone)
        }
    }

    private struct Reading {
        let icon: String
        let name: String
        let text: String
        init(_ icon: String, _ name: String, _ text: String) {
            self.icon = icon
            self.name = name
            self.text = text
        }
    }

    private var readings: [Reading] {
        let value = ReferenceReadings.supplement(snapshot, from: reference?.patch).0
        var all = [
            Reading("wind", "风速", Self.windMetricText(speed: value.windSpeed, degrees: value.windDirection)),
            Reading("humidity.fill", "湿度", Self.humidityMetricText(value.humidity)),
            Reading("cloud.fill", "云量", Self.cloudCoverText(value.cloudCover)),
            Reading("eye", "能见度", Self.visibilityText(value.visibility)),
            Reading("barometer", "气压", Self.pressureText(value.pressureMSL)),
            Reading("thermometer.medium", "露点", Self.dewPointText(value.dewPoint)),
            Reading("wind", "阵风", Self.windGustText(value.windGusts))
        ]
        if let elevation = value.elevation, elevation.isFinite {
            all.append(Reading("mountain.2.fill", "本地海拔", "\(Int(elevation.rounded())) m"))
        } else if let terrain = viewModel.terrainProfile {
            all.append(Reading("mountain.2.fill", "地貌", terrain.tagText))
        }
        return all.filter { !$0.text.hasPrefix("--") }
    }

    @ViewBuilder
    private func readingGrid(for values: [Reading]) -> some View {
        let columns = typeSize.isAccessibilitySize ? 1 : min(2, values.count)
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 16) {
            ForEach(0..<((values.count + columns - 1) / columns), id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        if index < values.count {
                            readingCell(values[index])
                        } else {
                            Color.clear.frame(height: 1)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func metricsGrid(for values: [Reading]) -> some View {
        if !values.isEmpty {
            readingGrid(for: values)
                .padding(.horizontal, 2)
                .weatherGlassCard(cornerRadius: 20, padding: 16)
        }
    }

    private func readingCell(_ item: Reading) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon)
                .accessibilityHidden(true)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(scenic ? Color(red: 0.63, green: 0.87, blue: 1) : theme.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.caption.weight(.medium))
                    .foregroundStyle(detailInk)
                Text(item.text)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(headingInk)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func fallbackSourceNote(standalone: Bool) -> some View {
        if standalone {
            fallbackSourceNoteBody
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    scenic ? Color.black.opacity(0.24) : theme.surface.opacity(0.68),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(scenic ? 0.14 : 0.0), lineWidth: 0.6)
                )
        } else {
            fallbackSourceNoteBody
        }
    }

    @ViewBuilder
    private var fallbackSourceNoteBody: some View {
        if let request = referenceRequest {
            let supplements = ReferenceReadings.supplement(snapshot, from: reference?.patch).1
            VStack(alignment: .leading, spacing: 3) {
                Text("主源 \(Self.sourceName(request.primary)) · 备用 Open-Meteo")
                if !supplements.isEmpty {
                    Text("Open-Meteo 补充了\(supplements.joined(separator: "、"))")
                }
                if let failure = reference?.failure {
                    Text("Open-Meteo 对照失败 · \(failure)")
                } else if reference == nil {
                    Text("正在获取备用实况…")
                } else if let patch = reference?.patch {
                    Text("对照时刻 \(timeText(patch.capturedAt))")
                }
            }
            .font(.system(size: Theme.FontSize.footnote))
            .foregroundStyle(theme.secondaryText)
        } else if viewModel.activePrimarySourceID == .openMeteoForecast {
            FallbackSourceNote(snapshot: snapshot,
                               overlay: attributionCoordinator.solarOverlay,
                               provenance: attributionCoordinator.solarProvenance)
        }
    }

    @ViewBuilder
    private var fallbackCrossCheck: some View {
        if referenceRequest != nil {
            if let patch = reference?.patch, selectedMode == .multiSource {
                let fields: [WeatherFieldKey] = [.temperature, .humidity, .windSpeed, .windDirection,
                                                 .windGust, .dewPoint, .visibility, .pressure, .cloudCover]
                HStack {
                    Text("指标")
                    Spacer()
                    Text(Self.sourceName(viewModel.activePrimarySourceID))
                    Text("Open-Meteo").frame(minWidth: 98, alignment: .trailing)
                }
                .font(.caption.bold())
                ForEach(fields, id: \.self) { key in
                    if let number = patch.number(key),
                       let text = FallbackSourceNote.displayText(field: key, value: number) {
                        HStack {
                            Text(FallbackSourceNote.fieldLabel(key))
                            Spacer()
                            if let value = ReferenceReadings.primaryNumber(key, snapshot: snapshot),
                               viewModel.resolvedBundle?.fieldSources[key] != .openMeteoForecast,
                               let primary = FallbackSourceNote.displayText(field: key, value: value) {
                                Text(primary)
                            } else { Text("—") }
                            Text(text).frame(minWidth: 98, alignment: .trailing)
                        }
                        .font(.caption.monospacedDigit())
                    }
                }
            }
        } else if viewModel.activePrimarySourceID == .openMeteoForecast, let overlay = attributionCoordinator.solarOverlay {
            FallbackCrossCheck(snapshot: snapshot, overlay: overlay,
                               provenance: attributionCoordinator.solarProvenance)
        } else if selectedMode == .multiSource {
            Text("暂无其他来源的实况可对照。")
                .font(.footnote).foregroundStyle(theme.secondaryText)
        }
    }

    private var moonSection: some View {
        let moon = snapshot.moonPhase
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Image(systemName: moon.symbolName)
                    .font(.system(size: 30))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.accent)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(moon.name.rawValue)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.primaryText)
                    Text("照亮 \(moon.illuminationPercent)%")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .weatherGlassCard(cornerRadius: 20, padding: 14)

            DaylightCard(snapshot: snapshot,
                         overlay: attributionCoordinator.solarOverlay,
                         provenance: attributionCoordinator.solarProvenance,
                         timeZone: viewModel.selectedTimeZone)

            if let moonText = moonRiseSetText {
                Text(moonText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        scenic ? Color.black.opacity(0.24) : theme.surface.opacity(0.68),
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(Color.white.opacity(scenic ? 0.14 : 0.0), lineWidth: 0.6)
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            NavigationLink {
                HistoricalWeatherView(latitude: snapshot.location.latitude,
                                      longitude: snapshot.location.longitude)
            } label: {
                settingsLinkRow(icon: "clock.arrow.circlepath",
                                title: "过去 7 日",
                                detail: "回顾近期逐日气温与降水")
            }
            .buttonStyle(.plain)

            let profileCity = viewModel.directory.selectedCity ?? City(
                name: snapshot.location.displayCityTitle,
                latitude: snapshot.location.latitude,
                longitude: snapshot.location.longitude,
                isCurrentLocation: false
            )
            NavigationLink {
                ClimateProfileView(city: profileCity, currentYearHigh: snapshot.dailyHigh)
            } label: {
                settingsLinkRow(icon: "chart.bar.xaxis",
                                title: "气候档案",
                                detail: "查看本地历史气候特征与年度对比")
            }
            .buttonStyle(.plain)
        }
    }

    private var moonRiseSetText: String? {
        let events = MoonCalculator.moonEvents(for: snapshot.fetchedAt,
                                               latitude: snapshot.location.latitude,
                                               longitude: snapshot.location.longitude)
        var parts: [String] = []
        if let rise = events.rise { parts.append("月出 \(timeText(rise))") }
        if let set = events.set { parts.append("月落 \(timeText(set))") }
        if parts.isEmpty { return "今日无月出" }
        return parts.joined(separator: " · ")
    }

    // MARK: - ② 多源对比

    @ViewBuilder
    private var multiSourceContent: some View {
        compactHeaderBanner

        if let bundle = viewModel.resolvedBundle {
            NavigationLink {
                SourceComparisonView(snapshot: snapshot,
                                     bundle: bundle,
                                     timeZone: viewModel.selectedTimeZone, reference: reference?.patch)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .foregroundStyle(theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bundle.isDomesticFusionActive
                             ? "国内高精度主源已生效"
                             : "当前由 Open-Meteo 承担主源")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.primaryText)
                        Text("主源 \(Self.sourceName(bundle.primarySourceID)) · 逐字段来源可追溯")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.secondaryText)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.secondaryText)
                }
                .weatherGlassCard(cornerRadius: 16, padding: 12)
            }
            .buttonStyle(.plain)
        }

        if referenceRequest == nil && !credentialStore.hasCompleteCredentials && !credentialStore.hasCaiyunToken {
            NavigationLink(value: CityRoute.settings) {
                HStack(spacing: 12) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("配置彩云 / 和风，开启国内高精度主源")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.primaryText)
                        Text("当前已自动显示 Open-Meteo、MET Norway 与集合预报")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.secondaryText)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(theme.secondaryText)
                }
                .weatherGlassCard(cornerRadius: 18, padding: 12)
            }
            .buttonStyle(.plain)
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("实况多源交叉对照", symbol: "arrow.left.arrow.right")
                Spacer(minLength: 4)
                InfoPopoverButton(
                    title: "多源对照与融合口径",
                    message: "不同数值模式独立测算，主源有值时绝不被备源覆盖或取平均。"
                        + "主天气源可在设置中选择。实况、逐时和逐日齐全时直接使用国内主源。"
                        + "集合概率、海拔地形、潮汐/河道/地震与历史档案由 Open-Meteo / USGS / NMC 承担。"
                        + "401/403/429 或连续失败会自动冷却退场并无感回落 Open-Meteo。"
                )
            }
            fallbackSourceNote(standalone: false)
            fallbackCrossCheck
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .weatherGlassCard(cornerRadius: 18, padding: 14)

        if !CardVisibilityStore.isHidden(.qWeather) {
            QWeatherCard(model: qWeatherModel,
                         timeZone: viewModel.selectedTimeZone,
                         openMeteoDaily: viewModel.resolvedBundle?.primarySourceID == .openMeteoForecast ? snapshot.daily : nil,
                         country: viewModel.directory.selectedCity?.country,
                         latitude: viewModel.resolvedCoordinateForRadar.latitude,
                         longitude: viewModel.resolvedCoordinateForRadar.longitude)
        }

        if let forecast = viewModel.displayedEnsemble,
           let evidence = EnsembleProbabilityEngine.evidence(for: forecast) {
            EnsembleUncertaintyCard(evidence: evidence,
                                    timeZone: viewModel.selectedTimeZone)
        } else if case .failed(let message) = viewModel.ensembleState {
            noticeRow("集合预报暂不可用：\(message)")
        }

        if !CardVisibilityStore.isHidden(.warning),
           let warningState = viewModel.displayedOfficialWarning {
            OfficialWarningCard(state: warningState,
                                now: snapshot.fetchedAt,
                                timeZone: viewModel.selectedTimeZone)
        }
    }

    // MARK: - ③ 雷达 / 云图 / 台风

    @ViewBuilder
    private var radarContent: some View {
        compactHeaderBanner
        let allHidden = CardVisibilityStore.isHidden(.radar)
            && CardVisibilityStore.isHidden(.satellite)
            && CardVisibilityStore.isHidden(.typhoon)
        if allHidden {
            VStack(spacing: 10) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 26))
                    .foregroundStyle(theme.secondaryText)
                Text("空间视图卡片已全部隐藏")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                Text("可在设置 → 主屏卡片管理中重新开启雷达、卫星云图或台风路径。")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondaryText)
                    .multilineTextAlignment(.center)
                Button("恢复全部默认卡片") { CardVisibilityStore.reset() }
                    .font(.system(size: 13, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .weatherGlassCard(cornerRadius: 18, padding: 20)
        } else {
            if !CardVisibilityStore.isHidden(.radar) {
                RadarMapCard(model: radarModel, timeZone: viewModel.selectedTimeZone)
            }
            if !CardVisibilityStore.isHidden(.satellite) {
                SatelliteCard(model: satelliteModel, timeZone: viewModel.selectedTimeZone)
            }
            if !CardVisibilityStore.isHidden(.typhoon) {
                TyphoonCard(model: typhoonModel, currentYear: Date().currentYearValue)
            }
        }
    }

    // MARK: - ④ 专业观测

    @ViewBuilder
    private var proContent: some View {
        compactHeaderBanner

        HourlyPrecipitationChart(points: snapshot.hourly, timeZone: viewModel.selectedTimeZone)
        HourlyWindChart(points: snapshot.hourly, timeZone: viewModel.selectedTimeZone)

        if let airQuality = viewModel.airQuality {
            AirQualityCard(airQuality: airQuality)
            AirQualityPollutantCard(points: airQuality.hourly ?? [])
        } else if case .failed(let message) = viewModel.airState {
            noticeRow("空气质量暂不可用：\(message)")
        }

        if let tide = viewModel.displayedTide {
            TideCard(points: tide.pointsInNext24Hours(now: Date()),
                     timeZone: viewModel.selectedTimeZone)
        } else if case .failed(let message) = viewModel.marineState {
            noticeRow("潮汐暂不可用：\(message)")
        }

        if !CardVisibilityStore.isHidden(.flood) {
            FloodCard(model: floodModel, timeZone: viewModel.selectedTimeZone)
        }
        if !CardVisibilityStore.isHidden(.earthquake) {
            EarthquakeCard(model: earthquakeModel, timeZone: viewModel.selectedTimeZone)
        }

        NavigationLink {
            HistoricalWeatherView(latitude: snapshot.location.latitude,
                                  longitude: snapshot.location.longitude)
        } label: {
            settingsLinkRow(icon: "clock.arrow.circlepath",
                            title: "过去 7 日历史天气",
                            detail: "查看近期逐日气温与降水变化")
        }
        .buttonStyle(.plain)

        let profileCity = viewModel.directory.selectedCity ?? City(
            name: snapshot.location.displayCityTitle,
            latitude: snapshot.location.latitude,
            longitude: snapshot.location.longitude,
            isCurrentLocation: false
        )
        NavigationLink {
            ClimateProfileView(city: profileCity, currentYearHigh: snapshot.dailyHigh)
        } label: {
            settingsLinkRow(icon: "chart.bar.xaxis",
                            title: "气候档案",
                            detail: "历史气候特征与年度对比")
        }
        .buttonStyle(.plain)
    }

    // MARK: - 小件

    private var compactHeaderBanner: some View {
        HStack(spacing: 12) {
            WeatherSymbol(code: snapshot.weatherCode, isDay: snapshot.isDay, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Self.heroTemperatureText(snapshot.temperature))
                        .accessibilityIdentifier("home.temperature")
                        .font(.system(size: 20, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(theme.primaryText)
                    Text(snapshot.qWeatherObservation?.condition ?? WMOCodeMapper.description(for: snapshot.weatherCode))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.primaryText)
                }
                Text("体感 \(Int(snapshot.apparentTemperature.rounded()))° · 最高 \(Int(snapshot.dailyHigh.rounded()))° · 最低 \(Int(snapshot.dailyLow.rounded()))°")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .weatherGlassCard(cornerRadius: 16, padding: 12)
    }

    private func sectionHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.secondaryText)
            Text(title)
                .font(.system(size: Theme.FontSize.sectionTitle, weight: .semibold))
                .foregroundStyle(theme.secondaryText)
            Spacer(minLength: 0)
        }
    }

    private func settingsLinkRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.secondaryText)
        }
        .weatherGlassCard(cornerRadius: 16, padding: 14)
    }

    private var footerSection: some View {
        VStack(alignment: .center, spacing: 2) {
            Text(footerText)
                .font(.system(size: Theme.FontSize.footnote))
                .foregroundStyle(footerHighlighted ? (scenic ? Color(red: 0.64, green: 0.89, blue: 1) : theme.accentSecondary) : detailInk.opacity(0.85))
            Text(Self.sourceAttributionText(attributionCoordinator.attribution,
                                            primarySourceID: viewModel.activePrimarySourceID))
                .font(.system(size: Theme.FontSize.footnote))
                .foregroundStyle(footerHighlighted ? (scenic ? Color(red: 0.64, green: 0.89, blue: 1) : theme.accentSecondary) : detailInk.opacity(0.85))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 4)
    }

    private func noticeRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: Theme.FontSize.footnote))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(theme.accentSecondary)
    }

    // MARK: - 文案 / 格式

    static func sourceName(_ id: SourceID) -> String {
        SourceDirectory.descriptor(for: id)?.displayName ?? id.rawValue
    }

    private static func sourceAttributionText(_ attribution: SourceAttribution,
                                              primarySourceID: SourceID) -> String {
        let name = sourceName(primarySourceID)
        if attribution.hasFieldFallback {
            return "主源 \(name) 局部字段由备源补齐；数据经多源逐字段融合，不做平均。"
        }
        if primarySourceID == .caiyun || primarySourceID == .qWeather {
            return "主源 \(name)（国内高精度），逐字段来源可在多源对照查看。"
        }
        return "数据来自 \(name)"
    }

    private func dateTimeText(_ date: Date) -> String {
        WeatherTimeFormatter.string(from: date, format: "M月d日 HH:mm", timeZone: viewModel.selectedTimeZone)
    }

    private func timeText(_ date: Date) -> String {
        WeatherTimeFormatter.string(from: date, format: "HH:mm", timeZone: viewModel.selectedTimeZone)
    }

    static func heroTemperatureText(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "--°" }
        return "\(Int(celsius.rounded()))°"
    }

    static func pressureText(_ pressure: Double?) -> String {
        let symbol = UnitPreference.pressureSymbol()
        guard let pressure, pressure.isFinite else { return "-- \(symbol)" }
        let digits = UnitPreference.pressureFractionDigits(for: UnitPreference.pressureUnit())
        let value = UnitPreference.displayPressure(hPa: pressure)
        return String(format: "%.\(digits)f \(symbol)", value)
    }

    static func visibilityText(_ meters: Double?) -> String {
        guard let meters, meters.isFinite else { return "--" }
        guard meters >= 0, meters <= 500_000 else { return "--" }
        if meters >= 1000 { return String(format: "%.2f km", meters / 1000) }
        return String(format: "%.0f m", meters)
    }

    static func dewPointText(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "--" }
        return "\(Int(celsius.rounded()))°"
    }

    static func cloudCoverText(_ percent: Double?) -> String {
        guard let percent, percent.isFinite else { return "--" }
        return "\(Int(percent.rounded()))%"
    }

    static func windGustText(_ ms: Double?) -> String {
        guard let ms, ms.isFinite, ms >= 0 else { return "--" }
        let level = gustLevel(ms)
        let value = UnitPreference.displayWindSpeed(ms: ms)
        return "\(String(format: "%.1f", value)) \(UnitPreference.windSpeedSymbol()) · \(level)级"
    }

    // Gust speed equivalent on the extended Beaufort scale, not mean wind force.
    static func gustLevel(_ ms: Double) -> String {
        let lowerBounds = [0.3, 1.6, 3.4, 5.5, 8.0, 10.8, 13.9, 17.2, 20.8,
                           24.5, 28.5, 32.7, 37.0, 41.5, 46.2, 51.0, 56.1, 61.3]
        return lowerBounds.firstIndex(where: { ms < $0 }).map { String($0) } ?? "17+"
    }

    static func windMetricText(speed: Double?, degrees: Double?) -> String {
        guard let speed, speed.isFinite else { return "--" }
        let displayed = UnitPreference.displayWindSpeed(ms: speed)
        let speedPart = "\(String(format: "%.1f", displayed)) \(UnitPreference.windSpeedSymbol())"
        guard let degrees, degrees.isFinite else { return speedPart }
        return "\(speedPart) \(WindDirectionFormatter.text(from: degrees))"
    }

    static func humidityMetricText(_ percent: Int?) -> String {
        guard let percent else { return "--" }
        return "\(percent)%"
    }
}
