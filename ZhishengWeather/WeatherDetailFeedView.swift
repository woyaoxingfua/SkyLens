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
    @Binding var selectedMode: WeatherViewMode
    var footerText: String
    var footerHighlighted: Bool
    var onOpenPure: () -> Void
    /// 首页区块偏好的最近一次观察值（nil = 尚未收到变更，回退读静态存储）。
    @State private var observedSectionOrder: [HomeSection]?
    @State private var observedHiddenSections: Set<HomeSection>?

    private var credentialStore: SourceCredentialStore { SourceCredentialStore.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    if let street = snapshot.location.displayStreetSubtitle {
                        Text(street)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                    Text("更新于 \(dateTimeText(snapshot.fetchedAt))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换城市，当前 \(snapshot.location.displayCityTitle)")

            Spacer(minLength: 6)

            HStack(spacing: 8) {
                Button(action: onOpenPure) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("进入纯净实景天气")

                NavigationLink(value: CityRoute.settings) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.primaryText.opacity(0.86))
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("设置")

                Button {
                    Task { await viewModel.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.primaryText.opacity(0.86))
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新")
            }
        }
    }

    // MARK: - ① 实况（Hero + 情境卡 + 可排序区块）

    @ViewBuilder
    private var overviewContent: some View {
        contextualCards
        heroSection

        let order = observedSectionOrder ?? HomeSectionOrder.current()
        let hidden = observedHiddenSections ?? HomeSectionOrder.hidden()
        ForEach(order.filter { !hidden.contains($0) }) { section in
            sectionView(section)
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
                                     timeZone: viewModel.selectedTimeZone)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.left.arrow.right.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.accentSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text(alert.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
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
                            .foregroundStyle(Theme.primaryText)
                        Text("点击进入雷达云图查看路径与风圈")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
                .weatherGlassCard(cornerRadius: 16, padding: 12)
            }
            .buttonStyle(.plain)
        }
    }

    private var heroSection: some View {
        VStack(spacing: 9) {
            Text(Self.heroTemperatureText(snapshot.temperature))
                .font(.system(size: 94, weight: .thin))
                .foregroundStyle(Theme.primaryText)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            HStack(spacing: 10) {
                WeatherSymbol(code: snapshot.weatherCode,
                              isDay: snapshot.isDay,
                              size: 34)
                Text(WMOCodeMapper.description(for: snapshot.weatherCode))
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
            }

            HStack(spacing: 10) {
                Text("体感 \(Int(snapshot.apparentTemperature.rounded()))°")
                Text("·")
                Text("最高 \(Int(snapshot.dailyHigh.rounded()))°")
                Text("·")
                Text("最低 \(Int(snapshot.dailyLow.rounded()))°")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.secondaryText)

            if let summary = WeatherSummaryEngine.summary(for: snapshot) {
                Text(summary)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.primaryText.opacity(0.88))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule(style: .continuous))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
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

    private var hourlySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("未来 24 小时", symbol: "clock")
            HourlyStrip(points: snapshot.hourly,
                        timeZone: viewModel.selectedTimeZone,
                        sunrise: snapshot.sunrise,
                        sunset: snapshot.sunset)
            HourlyPrecipitationChart(points: snapshot.hourly,
                                     timeZone: viewModel.selectedTimeZone)
        }
        .weatherGlassCard(cornerRadius: 20, padding: 14)
    }

    private var metricsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("实况指标", symbol: "gauge.with.dots.needle.33percent")
            metricsGrid
            fallbackSourceNote
            fallbackCrossCheck
            HourlyWindChart(points: snapshot.hourly,
                            timeZone: viewModel.selectedTimeZone)
        }
    }

    private var metricsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                  spacing: 12) {
            MetricCell(icon: "wind",
                       value: Self.windMetricText(speed: snapshot.windSpeed,
                                                  degrees: snapshot.windDirection),
                       caption: "风速")
            MetricCell(icon: "humidity.fill",
                       value: Self.humidityMetricText(snapshot.humidity),
                       caption: "湿度")
            MetricCell(icon: "barometer", value: Self.pressureText(snapshot.pressureMSL), caption: "气压")
            MetricCell(icon: "eye", value: Self.visibilityText(snapshot.visibility), caption: "能见度")
            MetricCell(icon: "thermometer.medium", value: Self.dewPointText(snapshot.dewPoint), caption: "露点")
            MetricCell(icon: "cloud.fill", value: Self.cloudCoverText(snapshot.cloudCover), caption: "云量")
            MetricCell(icon: "wind", value: Self.windGustText(snapshot.windGusts), caption: "阵风")
            if let elevation = snapshot.elevation, elevation.isFinite {
                MetricCell(icon: "mountain.2.fill",
                           value: "\(Int(elevation.rounded())) m",
                           caption: "本地海拔")
            } else if let terrain = viewModel.terrainProfile {
                MetricCell(icon: "mountain.2.fill", value: terrain.tagText, caption: "地貌")
            } else {
                MetricCell(icon: "mountain.2.fill", value: "--", caption: "海拔")
            }
        }
    }

    @ViewBuilder
    private var fallbackSourceNote: some View {
        FallbackSourceNote(snapshot: snapshot,
                           overlay: attributionCoordinator.solarOverlay,
                           provenance: attributionCoordinator.solarProvenance)
    }

    @ViewBuilder
    private var fallbackCrossCheck: some View {
        FallbackCrossCheck(snapshot: snapshot,
                           overlay: attributionCoordinator.solarOverlay,
                           provenance: attributionCoordinator.solarProvenance)
    }

    private var moonSection: some View {
        let moon = snapshot.moonPhase
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Image(systemName: moon.symbolName)
                    .font(.system(size: 30))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(moon.name.rawValue)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                    Text("照亮 \(moon.illuminationPercent)%")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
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
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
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
                                     timeZone: viewModel.selectedTimeZone)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bundle.isDomesticFusionActive
                             ? "国内高精度主辅融合已生效"
                             : "当前由 Open-Meteo 承担主源")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text("主源 \(Self.sourceName(bundle.primarySourceID)) · 逐字段来源可追溯")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
                .weatherGlassCard(cornerRadius: 16, padding: 12)
            }
            .buttonStyle(.plain)
        }

        if !credentialStore.hasCompleteCredentials && !credentialStore.hasCaiyunToken {
            NavigationLink(value: CityRoute.settings) {
                HStack(spacing: 12) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("配置彩云 / 和风，开启国内高精度主源")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text("当前已自动显示 Open-Meteo、MET Norway 与集合预报")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(Theme.secondaryText)
                }
                .weatherGlassCard(cornerRadius: 18, padding: 12)
            }
            .buttonStyle(.plain)
        }

        if !CardVisibilityStore.isHidden(.qWeather) {
            QWeatherCard(model: qWeatherModel,
                         timeZone: viewModel.selectedTimeZone,
                         openMeteoDaily: snapshot.daily,
                         country: viewModel.directory.selectedCity?.country,
                         latitude: snapshot.location.latitude,
                         longitude: snapshot.location.longitude)
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("实况多源交叉对照", symbol: "arrow.left.arrow.right")
                Spacer(minLength: 4)
                InfoPopoverButton(
                    title: "多源对照与融合口径",
                    message: "不同数值模式独立测算，主源有值时绝不被备源覆盖或取平均。"
                        + "国内已配置彩云/和风时：实况核心、短时降水、逐时/近期逐日由国内高精度源为主；"
                        + "逐日第 8–15 天、集合概率、海拔地形、潮汐/河道/地震与历史档案由 Open-Meteo / USGS / NMC 承担。"
                        + "401/403/429 或连续失败会自动冷却退场并无感回落 Open-Meteo。"
                )
            }
            fallbackSourceNote
            fallbackCrossCheck
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .weatherGlassCard(cornerRadius: 18, padding: 14)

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
                    .foregroundStyle(Theme.secondaryText)
                Text("空间视图卡片已全部隐藏")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Text("可在设置 → 主屏卡片管理中重新开启雷达、卫星云图或台风路径。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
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
                    .task {
                        guard case .idle = typhoonModel.state else { return }
                        await typhoonModel.load(year: nil)
                    }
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
                        .font(.system(size: 20, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.primaryText)
                    Text(WMOCodeMapper.description(for: snapshot.weatherCode))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.primaryText)
                }
                Text("体感 \(Int(snapshot.apparentTemperature.rounded()))° · 最高 \(Int(snapshot.dailyHigh.rounded()))° · 最低 \(Int(snapshot.dailyLow.rounded()))°")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .weatherGlassCard(cornerRadius: 16, padding: 12)
    }

    private func sectionHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            Text(title)
                .font(.system(size: Theme.FontSize.sectionTitle, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 0)
        }
    }

    private func settingsLinkRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
        }
        .weatherGlassCard(cornerRadius: 16, padding: 14)
    }

    private var footerSection: some View {
        VStack(alignment: .center, spacing: 2) {
            Text(footerText)
                .font(.system(size: Theme.FontSize.footnote))
                .foregroundStyle(footerHighlighted ? Theme.accentSecondary : Theme.secondaryText)
            Text(Self.sourceAttributionText(attributionCoordinator.attribution,
                                            primarySourceID: viewModel.activePrimarySourceID))
                .font(.system(size: Theme.FontSize.footnote))
                .foregroundStyle(footerHighlighted ? Theme.accentSecondary : Theme.secondaryText)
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
        .foregroundStyle(Theme.accentSecondary)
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
            return "主源 \(name)（国内高精度）+ Open-Meteo 对照补全；逐字段来源可在多源对照查看。"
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
        if meters >= 1000 { return String(format: "%.1f km", meters / 1000) }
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
        guard let ms, ms.isFinite else { return "--" }
        let value = UnitPreference.displayWindSpeed(ms: ms)
        return "\(String(format: "%.1f", value)) \(UnitPreference.windSpeedSymbol())"
    }

    static func windMetricText(speed: Double?, degrees: Double?) -> String {
        guard let speed, speed.isFinite, let degrees, degrees.isFinite else { return "--" }
        let displayed = UnitPreference.displayWindSpeed(ms: speed)
        let speedPart = "\(String(format: "%.1f", displayed)) \(UnitPreference.windSpeedSymbol())"
        return "\(speedPart) \(WindDirectionFormatter.text(from: degrees))"
    }

    static func humidityMetricText(_ percent: Int?) -> String {
        guard let percent else { return "--" }
        return "\(percent)%"
    }
}
