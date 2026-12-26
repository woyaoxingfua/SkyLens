//
//  SourceComparisonView.swift
//  ZhishengWeather（主 App target）
//
//  完整多源逐字段对照页：主源 / 辅助源 / 分段来源 / 分歧详情。
//

import SwiftUI

@MainActor
struct SourceComparisonView: View {

    let snapshot: WeatherSnapshot
    let bundle: ResolvedWeatherBundle?
    var timeZone: TimeZone = .current
    var reference: FieldPatch? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var backdrop: some View {
        let sky = SolarSkyEngine.state(for: snapshot.fetchedAt,
                                       sunrise: snapshot.sunrise,
                                       sunset: snapshot.sunset,
                                       latitude: snapshot.location.latitude,
                                       longitude: snapshot.location.longitude,
                                       timeZone: timeZone,
                                       fallbackIsDay: snapshot.isDay)
        return LinearGradient(colors: sky.skyColors, startPoint: .top, endPoint: .bottom)
            .overlay(Theme.background.opacity(colorScheme == .dark ? 0.72 : 0.76))
            .ignoresSafeArea()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let bundle {
                    overviewCard(bundle)
                    if !bundle.divergences.isEmpty {
                        divergenceSection(bundle.divergences)
                    }
                    fieldSourceSection(bundle)
                    segmentSection(bundle)
                } else {
                    Text("尚无可追溯的多源路由记录，请先刷新天气。")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .weatherGlassCard(cornerRadius: 16, padding: 16)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .scrollContentBackground(.hidden)
        .background(backdrop)
        .navigationTitle("多源逐字段对照")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func overviewCard(_ bundle: ResolvedWeatherBundle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(bundle.usedSources.count > 1 ? "多源融合" : "单一预报源")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
            Text("主源：\(sourceName(bundle.primarySourceID))")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.accent)
            if !bundle.degradedSources.isEmpty {
                Text("已降级/冷却：\(bundle.degradedSources.map(sourceName).joined(separator: "、"))")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accentSecondary)
            }
            Text("口径：不取平均；逐字段优先主源，缺测才由后续源补缺，全部保留真实来源。")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .weatherGlassCard(cornerRadius: 18, padding: 14)
    }

    private func divergenceSection(_ alerts: [SourceDivergenceAlert]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("明显分歧提示", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.28))
            ForEach(alerts) { alert in
                VStack(alignment: .leading, spacing: 4) {
                    Text(alert.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                    Text(alert.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .weatherGlassCard(cornerRadius: 18, padding: 14)
    }

    private func fieldSourceSection(_ bundle: ResolvedWeatherBundle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("逐字段真实来源")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
            let orderedKeys: [WeatherFieldKey] = [
                .temperature, .apparentTemperature, .humidity, .weatherCode,
                .windSpeed, .windDirection, .windGust, .visibility, .dewPoint, .pressure,
                .precipitation, .precipitationProbability, .uvIndex, .cloudCover
            ]
            ForEach(orderedKeys, id: \.self) { key in
                HStack {
                    Text(fieldName(key))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 8)
                    let referenceName = reference?.number(key) != nil ? "Open-Meteo · 补充" : "暂无"
                    Text(bundle.fieldSources[key].map(sourceName) ?? referenceName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.primaryText)
                    if bundle.domesticSourceID != nil,
                       let source = bundle.fieldSources[key], source != .openMeteoForecast {
                        Text("主")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.14), in: Capsule())
                    }
                }
            }
            if let aqi = bundle.aqiValue {
                HStack {
                    Text("AQI")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 8)
                    Text("\(aqi) · \(sourceName(bundle.aqiSource ?? bundle.primarySourceID))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.primaryText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .weatherGlassCard(cornerRadius: 18, padding: 14)
    }

    private func segmentSection(_ bundle: ResolvedWeatherBundle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("能力 / 时间分片来源")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
            ForEach(bundle.segments) { segment in
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(segment.sourceID == .openMeteoForecast ? Theme.secondaryText : Theme.accent)
                        .frame(width: 6, height: 6)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(segment.rangeDescription)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.primaryText)
                        Text("\(sourceName(segment.sourceID)) · \(segment.capability)")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .weatherGlassCard(cornerRadius: 18, padding: 14)
    }

    private func sourceName(_ id: SourceID) -> String {
        SourceDirectory.descriptor(for: id)?.displayName ?? id.rawValue
    }

    private func fieldName(_ key: WeatherFieldKey) -> String {
        switch key {
        case .temperature: return "气温"
        case .apparentTemperature: return "体感温度"
        case .humidity: return "湿度"
        case .pressure: return "气压"
        case .weatherCode: return "天气现象"
        case .windSpeed: return "风速"
        case .windDirection: return "风向"
        case .windGust: return "阵风"
        case .precipitation: return "降水量"
        case .precipitationProbability: return "降水概率"
        case .precipitationSum: return "累计降水"
        case .uvIndex: return "紫外线"
        case .visibility: return "能见度"
        case .dewPoint: return "露点"
        case .cloudCover: return "云量"
        case .sunrise: return "日出"
        case .sunset: return "日落"
        case .daylightDuration: return "昼长"
        case .sunshineDuration: return "日照时数"
        case .solarNoon: return "太阳正午"
        }
    }
}
