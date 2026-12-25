//
//  SourceDivergenceEngine.swift
//  Core / Logic  [App + Widget 共用]
//
//  多源明显分歧检测（纯函数）：只在触发显著阈值时输出 Alert，
//  供主屏情境提示卡主动曝光，点击进入完整逐字段对照页。
//

import Foundation

/// 多源分歧告警（主源 vs 对照源）。
struct SourceDivergenceAlert: Identifiable, Equatable, Sendable {

    enum Kind: String, Codable, Sendable {
        /// 实况/午后最高温温差过大。
        case temperatureGap
        /// 降水结论矛盾（一方大概率降水，另一方几乎无雨）。
        case precipitationConflict
    }

    /// 稳定标识（同源同类型唯一）。
    var id: String
    var kind: Kind
    /// 展示标题（如「多源温差 4℃」「降水判断分歧」）。
    var title: String
    /// 一句话说明主源与对照源各自读数。
    var summary: String
    /// 完整对照说明（点击进入详情页展示）。
    var detail: String
    var primarySourceID: SourceID
    var comparisonSourceID: SourceID
    var primaryValue: Double?
    var comparisonValue: Double?
    var delta: Double?
}

/// 多源分歧检测引擎（纯函数）。
enum SourceDivergenceEngine {

    /// 温度差阈值（℃）：>= 3℃ 视为明显分歧。
    static let temperatureThreshold: Double = 3.0
    /// 降水高概率阈值（%）：一方 >= 60%。
    static let precipitationHighThreshold: Double = 60.0
    /// 降水低概率阈值（%）：另一方 < 20%。
    static let precipitationLowThreshold: Double = 20.0

    // MARK: - 快照 vs 快照

    /// 对比主源与对照源快照；只在明显分歧时返回非空数组。
    static func detect(primary: WeatherSnapshot,
                       comparison: WeatherSnapshot,
                       primarySourceID: SourceID = .caiyun,
                       comparisonSourceID: SourceID = .openMeteoForecast) -> [SourceDivergenceAlert] {
        var alerts: [SourceDivergenceAlert] = []

        // ① 温度：实况温差 / 当日最高温差，取较大者只出一条，避免刷屏。
        var bestDelta: Double = 0
        var bestPrimary: Double?
        var bestComparison: Double?
        var bestField = ""
        if let p = primary.temperature, let c = comparison.temperature,
           p.isFinite, c.isFinite {
            let delta = abs(p - c)
            if delta > bestDelta {
                bestDelta = delta
                bestPrimary = p
                bestComparison = c
                bestField = "实况气温"
            }
        }
        if primary.dailyHigh.isFinite, comparison.dailyHigh.isFinite {
            let delta = abs(primary.dailyHigh - comparison.dailyHigh)
            if delta > bestDelta {
                bestDelta = delta
                bestPrimary = primary.dailyHigh
                bestComparison = comparison.dailyHigh
                bestField = "今日最高温"
            }
        }
        if bestDelta >= temperatureThreshold,
           let p = bestPrimary, let c = bestComparison {
            let rounded = Int(bestDelta.rounded())
            alerts.append(SourceDivergenceAlert(
                id: "temperature.\(primarySourceID.rawValue).\(comparisonSourceID.rawValue)",
                kind: .temperatureGap,
                title: "多源温差 \(rounded)℃",
                summary: "\(bestField)相差 \(String(format: "%.1f", bestDelta))℃",
                detail: "\(sourceName(primarySourceID)) \(String(format: "%.1f", p))℃ vs "
                    + "\(sourceName(comparisonSourceID)) \(String(format: "%.1f", c))℃，"
                    + "\(bestField)相差 \(String(format: "%.1f", bestDelta))℃。"
                    + "不同数值模式对本地地形与城市热岛刻画不同，建议结合实况与官方预警判断。",
                primarySourceID: primarySourceID,
                comparisonSourceID: comparisonSourceID,
                primaryValue: p,
                comparisonValue: c,
                delta: bestDelta
            ))
        }

        // ② 降水概率：一方 >=60% 而另一方 <20% 视为结论矛盾。
        //    nil（缺测）绝不当作 0% 参与比较。
        if let p = precipitationProbability(of: primary),
           let c = precipitationProbability(of: comparison) {
            let conflict = (p >= precipitationHighThreshold && c < precipitationLowThreshold)
                || (c >= precipitationHighThreshold && p < precipitationLowThreshold)
            if conflict {
                alerts.append(SourceDivergenceAlert(
                    id: "precipitation.\(primarySourceID.rawValue).\(comparisonSourceID.rawValue)",
                    kind: .precipitationConflict,
                    title: "降水判断分歧",
                    summary: "\(sourceName(primarySourceID)) \(Int(p.rounded()))% vs "
                        + "\(sourceName(comparisonSourceID)) \(Int(c.rounded()))%",
                    detail: "\(sourceName(primarySourceID)) 预测降水概率 \(Int(p.rounded()))%，"
                        + "\(sourceName(comparisonSourceID)) 为 \(Int(c.rounded()))%。"
                        + "建议携带雨具并关注短时临近更新；本应用不取平均，主源概率优先展示并以本提示明示分歧。",
                    primarySourceID: primarySourceID,
                    comparisonSourceID: comparisonSourceID,
                    primaryValue: p,
                    comparisonValue: c,
                    delta: abs(p - c)
                ))
            }
        }
        return alerts
    }

    // MARK: - 国内源数据 vs Open-Meteo 快照

    static func detect(primary: DomesticWeatherData,
                       openMeteo: WeatherSnapshot,
                       now: Date,
                       timeZone: TimeZone,
                       comparisonSourceID: SourceID = .openMeteoForecast) -> [SourceDivergenceAlert] {
        let primaryTemp = primary.realtime?.temperature
        let primaryHigh = primary.daily?.first?.tempMax
        var bestDelta: Double = 0
        var bestPrimary: Double?
        var bestComparison: Double?
        var bestField = ""
        if let p = primaryTemp, let c = openMeteo.temperature, p.isFinite, c.isFinite {
            let delta = abs(p - c)
            if delta > bestDelta {
                bestDelta = delta; bestPrimary = p; bestComparison = c; bestField = "实况气温"
            }
        }
        if let p = primaryHigh, openMeteo.dailyHigh.isFinite {
            let delta = abs(p - openMeteo.dailyHigh)
            if delta > bestDelta {
                bestDelta = delta; bestPrimary = p; bestComparison = openMeteo.dailyHigh
                bestField = "今日最高温"
            }
        }
        var alerts: [SourceDivergenceAlert] = []
        if bestDelta >= temperatureThreshold,
           let p = bestPrimary, let c = bestComparison {
            let rounded = Int(bestDelta.rounded())
            alerts.append(SourceDivergenceAlert(
                id: "temperature.\(primary.sourceID.rawValue).\(comparisonSourceID.rawValue)",
                kind: .temperatureGap,
                title: "多源温差 \(rounded)℃",
                summary: "\(bestField)相差 \(String(format: "%.1f", bestDelta))℃",
                detail: "\(sourceName(primary.sourceID)) \(String(format: "%.1f", p))℃ vs "
                    + "\(sourceName(comparisonSourceID)) \(String(format: "%.1f", c))℃，"
                    + "\(bestField)相差 \(String(format: "%.1f", bestDelta))℃。"
                    + "不同数值模式对本地地形与城市热岛刻画不同，建议结合实况与官方预警判断。",
                primarySourceID: primary.sourceID,
                comparisonSourceID: comparisonSourceID,
                primaryValue: p,
                comparisonValue: c,
                delta: bestDelta
            ))
        }
        let primaryProb = precipitationProbability(of: primary)
        let comparisonProb = precipitationProbability(of: openMeteo)
        if let p = primaryProb, let c = comparisonProb {
            let conflict = (p >= precipitationHighThreshold && c < precipitationLowThreshold)
                || (c >= precipitationHighThreshold && p < precipitationLowThreshold)
            if conflict {
                alerts.append(SourceDivergenceAlert(
                    id: "precipitation.\(primary.sourceID.rawValue).\(comparisonSourceID.rawValue)",
                    kind: .precipitationConflict,
                    title: "降水判断分歧",
                    summary: "\(sourceName(primary.sourceID)) \(Int(p.rounded()))% vs "
                        + "\(sourceName(comparisonSourceID)) \(Int(c.rounded()))%",
                    detail: "\(sourceName(primary.sourceID)) 预测降水概率 \(Int(p.rounded()))%，"
                        + "\(sourceName(comparisonSourceID)) 为 \(Int(c.rounded()))%。"
                        + "建议携带雨具并关注短时临近更新；本应用不取平均，主源概率优先展示并以本提示明示分歧。",
                    primarySourceID: primary.sourceID,
                    comparisonSourceID: comparisonSourceID,
                    primaryValue: p,
                    comparisonValue: c,
                    delta: abs(p - c)
                ))
            }
        }
        return alerts
    }

    // MARK: - Helpers

    /// 短时（2h 分钟/15 分钟序列）最高降水概率；缺测 → nil（不伪造 0）。
    static func precipitationProbability(of snapshot: WeatherSnapshot) -> Double? {
        if let minutely = snapshot.minutely15 {
            let values = minutely.compactMap(\.probability).filter(\.isFinite)
            if let max = values.max() { return clampPercent(max) }
        }
        let hourlyValues = snapshot.hourly.prefix(12).compactMap(\.precipitationProbability).filter(\.isFinite)
        if let max = hourlyValues.max() { return clampPercent(max) }
        if let dailyProb = snapshot.daily?.first?.precipitationProbability {
            return clampPercent(Double(dailyProb))
        }
        return nil
    }

    static func precipitationProbability(of data: DomesticWeatherData) -> Double? {
        if let minutely = data.minutely {
            let values = minutely.compactMap(\.probability).filter(\.isFinite)
            if let max = values.max() { return clampPercent(max) }
        }
        let hourly = (data.hourly ?? []).prefix(12).compactMap(\.precipitationProbability).filter(\.isFinite)
        if let max = hourly.max() { return clampPercent(max) }
        if let dailyProb = data.daily?.first?.precipitationProbability {
            return clampPercent(Double(dailyProb))
        }
        return nil
    }

    private static func clampPercent(_ value: Double) -> Double {
        min(max(value <= 1.0 && value > 0 ? value * 100.0 : value, 0), 100)
    }

    private static func sourceName(_ id: SourceID) -> String {
        SourceDirectory.descriptor(for: id)?.displayName ?? id.rawValue
    }
}
