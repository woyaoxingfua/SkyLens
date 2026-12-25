//
//  WeatherProvider.swift
//  ZhishengWeatherWidget（Widget target）
//
//  AppIntentTimelineProvider：配合 AppIntentConfiguration（全仓唯一构造点）
//  支持逐实例城市 / 底色选择；读取共享容器选中城市与载荷，缺失时允许
//  小组件定位或回退内置北京并真实联网取数（绝不返回假样本）。
//

import WidgetKit
import Foundation
import AppIntents

/// 小组件时间线提供者（AppIntentConfiguration 专用）。
struct WeatherProvider: AppIntentTimelineProvider {

    typealias Entry = WeatherEntry
    typealias Intent = WidgetCitySelectionIntent

    private let store: AppGroupStore
    private let weather: WeatherProviding
    private let location: WidgetLocationProviding

    init(store: AppGroupStore = AppGroupStore(),
         weather: WeatherProviding = WidgetWeatherService.makeDefault(),
         location: WidgetLocationProviding = WidgetLocationService()) {
        self.store = store
        self.weather = weather
        self.location = location
    }

    /// 占位条目（画廊首帧）。
    func placeholder(in context: Context) -> WeatherEntry {
        WidgetTrace.placeholder(family: Self.familyToken(context.family),
                                isPreview: context.isPreview)
        return WeatherEntry(date: Date(),
                            resolution: .placeholder,
                            backgroundStyle: .glass)
    }

    /// 快速快照（只走本地，不联网）。
    func snapshot(for configuration: WidgetCitySelectionIntent,
                  in context: Context) async -> WeatherEntry {
        let now = Date()
        let seq = WidgetTrace.enter(call: "snapshot",
                                    family: Self.familyToken(context.family),
                                    isPreview: context.isPreview,
                                    mode: .followApp)
        let resolution = await WidgetTrace.withSeq(seq) {
            await makeResolution(configuration: configuration,
                                 now: now,
                                 allowNetwork: false,
                                 seq: seq)
        }
        WidgetTrace.exit(seq: seq, call: "snapshot", resolution: resolution)
        let finalResolution = (context.isPreview && !resolution.hasPayload)
            ? WidgetEntryResolution.placeholder
            : resolution
        return WeatherEntry(date: now,
                            resolution: finalResolution,
                            backgroundStyle: configuration.backgroundStyle)
    }

    /// 生成时间线（必拉真实数据，45 分钟刷新一次）。
    func timeline(for configuration: WidgetCitySelectionIntent,
                  in context: Context) async -> Timeline<WeatherEntry> {
        let now = Date()
        let seq = WidgetTrace.enter(call: "timeline",
                                    family: Self.familyToken(context.family),
                                    isPreview: context.isPreview,
                                    mode: .followApp)
        let resolution = await WidgetTrace.withSeq(seq) {
            await makeResolution(configuration: configuration,
                                 now: now,
                                 allowNetwork: true,
                                 seq: seq)
        }
        WidgetTrace.exit(seq: seq, call: "timeline", resolution: resolution)

        let refreshDate = now.addingTimeInterval(45 * 60)
        let entries: [WeatherEntry]
        if WidgetRuntime.isIOS17OrLater {
            entries = [WeatherEntry(date: now,
                                    resolution: resolution,
                                    backgroundStyle: configuration.backgroundStyle)]
        } else {
            entries = [
                WeatherEntry(date: now,
                             resolution: resolution,
                             backgroundStyle: configuration.backgroundStyle),
                WeatherEntry(date: now.addingTimeInterval(30 * 60),
                             resolution: resolution,
                             backgroundStyle: configuration.backgroundStyle)
            ]
        }
        return Timeline(entries: entries, policy: .after(refreshDate))
    }

    // MARK: - 城市与数据解析

    private func makeResolution(configuration: WidgetCitySelectionIntent,
                                now: Date,
                                allowNetwork: Bool,
                                seq: Int) async -> WidgetEntryResolution {
        let rawCities = WidgetCityCatalog.rawCities(from: store.loadCities())
        let container = WidgetContainerSnapshot(
            cities: rawCities,
            selectedID: store.selectedCityID,
            containerAvailable: AppGroupStore.isSharedContainerAvailable
        )

        let locationProvider = location
        let locationSource: () async -> WidgetLocationOutcome = allowNetwork
            ? { await locationProvider.currentLocationFix(budget: WidgetLocationResolver.fixBudget) }
            : { .unavailable }

        let entity = configuration.city ?? WidgetCityEntity.followApp
        let selection = WidgetCitySelection(id: entity.id,
                                            name: entity.name,
                                            subtitle: entity.subtitle)

        // 配置优先：跟随 App / 当前位置 / 固定城市（均经 Core 纯函数解析）。
        var cityOutcome = await WidgetCityResolver.resolveOutcome(
            selection: selection,
            container: container,
            builtIn: WidgetBuiltInCities.cities,
            location: locationSource
        )

        // 跟随 App 但容器无选中城市且允许联网 → 尝试小组件定位。
        if cityOutcome.city == nil, allowNetwork, selection.id == WidgetCityResolver.followAppID {
            let locOutcome = await WidgetCityResolver.resolveOutcome(
                selection: WidgetCitySelection(id: WidgetCityResolver.currentLocationID,
                                               name: "当前位置",
                                               subtitle: nil),
                container: container,
                builtIn: WidgetBuiltInCities.cities,
                location: locationSource
            )
            if locOutcome.city != nil {
                cityOutcome = locOutcome
            }
        }

        // 仍无城市（无 App Group 且无定位权限）→ 自动回退内置北京并真正联网取数。
        if cityOutcome.city == nil {
            let fallbackCity = City(name: City.beijingDefault.name,
                                    latitude: City.beijingDefault.latitude,
                                    longitude: City.beijingDefault.longitude,
                                    isCurrentLocation: false,
                                    timeZoneIdentifier: "Asia/Shanghai")
            cityOutcome = .resolved(fallbackCity)
        }

        WidgetTrace.city(seq: seq,
                         outcome: cityOutcome,
                         cityID: cityOutcome.city?.id)

        return await WidgetDataResolver.resolve(cityOutcome: cityOutcome,
                                                containerAvailable: container.containerAvailable,
                                                loadResult: store.loadResult(),
                                                now: now,
                                                allowNetwork: allowNetwork,
                                                weather: weather,
                                                seq: seq)
    }

    private static func familyToken(_ family: WidgetFamily) -> String {
        switch family {
        case .systemSmall: return "small"
        case .systemMedium: return "medium"
        case .systemLarge: return "large"
        case .systemExtraLarge: return "xlarge"
        case .accessoryCircular: return "accCircular"
        case .accessoryRectangular: return "accRect"
        case .accessoryInline: return "accInline"
        @unknown default: return "unknown"
        }
    }
}
