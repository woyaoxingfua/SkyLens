//
//  HourlyWindChart.swift
//  ZhishengWeather（主 App target）  [D-C2]
//
//  风力可视化：未来约 24 小时的**平均风速**与**阵风**逐时并列。
//  数据取 `snapshot.hourly[].windSpeed`（m/s）与 `.windGusts`（m/s）——
//  **零新增网络请求**（P2 第 1 批已把这两个字段接进载荷）。
//
//  AC-C6（阵风与平均风速**视觉可区分**）：同一列里**两根柱 —— 实心 = 平均风速、
//  空心（描边）= 阵风**，空心高出实心的部分就是"阵风比平均大多少"。
//  两序列**共用同一把标尺**（窗口内两序列峰值为基准），故两根柱的高度可以直接比；
//  这一点与 `HourlyPrecipitationChart` 的"两把独立标尺"相反，是刻意的：
//  风速与阵风**同为 m/s**，只有同尺才谈得上比较。
//
//  ⚠️ **AC-C4（逐时风向）—— 已接入（P2 第二批 · AC-B17b）**：
//  上一版此处的说明是"请求面没有 `wind_direction_10m`，故不做、只如实占位"。
//  该缺口已补齐：`OpenMeteoEndpoint.hourlyFields` 追加了 `wind_direction_10m`
//  （**同一 query、不新增 URL，配额仍 ×1**），实测探针 72 条 / **0 个 null** / 6~360°。
//  本卡现在：
//    · 绘图区下方一行**逐时箭头**（`directionRow`），按「风的**去向**」旋转（`+180°`）；
//    · 页脚给出读图图例与**峰值风速那一小时**的 8 方位 + 角度值；
//    · `windDirection == nil` 的小时**该格留空**，**不影响**其风速柱（AC-C4b）；
//    · **仍然严禁**用 `snapshot.windDirection`（实况单值）填充逐时点（AC-C4c 红线）——
//      那等于拿一个时刻的值冒充整条时间序列。
//
//  ⚠️ 每列**只画箭头、不写中文**：24 列时每列可用宽度仅约 13pt，而「西南」两字在
//  9pt 下需约 18pt，逐列写中文必然与邻列压字。8 方位文字与角度值改由页脚承载。
//
//  单位（AC-C5）：风速/阵风渲染一律走**既有** `UnitPreference.displayWindSpeed(ms:)`
//  + `windSpeedSymbol()`（设置页写入 / 共享容器读取的单一真源），本文件不自建第二套
//  单位逻辑、不出现 "m/s" 字面量。（风向是**角度**，与 `wind_speed_unit` 无关，
//  **不参与**任何单位换算 —— 这也是它没有换算风险的原因。）
//
//  诚实纪律：`windSpeed` / `windGusts` 为 nil 的点**不画柱**（不是画 0）；
//  已知的 0.0 m/s 画 2pt 基线刻度（有数据、无风）。全 nil → **整块隐藏，不留空槽**。
//
//  @MainActor：与项目内其他 View 一致（SwiftUI 仅对 body 推断主 actor；且本卡时间
//  渲染经 @MainActor 的 `WeatherTimeFormatter`）。
//

import SwiftUI

/// 逐时风力图（实心＝平均风速 / 空心＝阵风）。
@MainActor
struct HourlyWindChart: View {

    /// 逐小时点（已按 now 起截取，≤ 24 条；与 `snapshot.hourly` 同源）。
    let points: [HourlyPoint]
    /// 时间渲染时区（D-4：选中城市时区；缺省设备时区）。
    var timeZone: TimeZone = .current

    @Environment(\.weatherTheme) private var theme

    /// 同列两根柱各自的宽度占列宽的比例（上限 0.4：同列两柱之间、相邻列之间都留白）。
    private static let multiBarWidthRatio: CGFloat = 0.38
    /// 同列两根柱的间距（pt）。
    private static let multiBarSpacing: CGFloat = 1.2
    /// 归一化基准下限（m/s）：微风时若按窗口峰值归一，柱高比例会失真。
    private static let minimumScalePeak: Double = 1
    /// 无风（0.0 m/s）的基线刻度高度（pt）——与之相对，nil **不画柱**。
    private static let calmBaselineHeight: CGFloat = 2

    @ViewBuilder
    var body: some View {
        // 无任何可用值 → 整块不渲染（不留空槽）。
        if Self.isDataInsufficient(points) {
            EmptyView()
        } else {
            card
        }
    }

    // MARK: - 卡片骨架

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            plot
            HourlySeriesAxisRow(labels: axisLabels)
            footer
        }
        .weatherGlassCard(cornerRadius: 20, padding: 14)
    }

    /// 标题（右上角标注当前单位）+ 图例（AC-C6 的可辨识性由**填充方式 + 图例**共同保证）。
    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "wind")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.accent)
                Text("风力")
                    .font(.system(size: Theme.FontSize.sectionTitle, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                Spacer(minLength: 8)
                // 单位符号来自既有 UnitPreference（AC-C5），随设置页切换。
                Text("单位 \(UnitPreference.windSpeedSymbol())")
                    .font(.system(size: Theme.FontSize.footnote))
                    .foregroundStyle(theme.secondaryText)
            }
            Text("未来 \(points.count) 小时 · 实心＝平均风速 · 空心＝阵风（同标尺）")
                .font(.system(size: Theme.FontSize.footnote))
                .foregroundStyle(theme.secondaryText)
        }
    }

    // MARK: - 绘图区

    private var plot: some View {
        let peak = Self.scalePeak(points)
        let speedColor = theme.accent
        let gustColor = theme.accentSecondary
        let direction = points.contains { $0.windDirection != nil }
        return Canvas { context, size in
            let h = HourlySeriesChartLayout.plotHeight
            let w = barWidth(width: size.width)
            for (index, point) in points.enumerated() {
                let x = HourlySeriesChartLayout.columnCenterX(index: index, count: points.count, width: size.width)
                let both = point.windSpeed != nil && point.windGusts != nil
                let offset = both ? (w + Self.multiBarSpacing) / 2 : 0
                for (value, gust) in [(point.windSpeed, false), (point.windGusts, true)] {
                    guard let value, value.isFinite else { continue }
                    let height = value > 0 ? max(3, h * CGFloat(min(value / peak, 1))) : Self.calmBaselineHeight
                    let rect = CGRect(x: x + (gust ? offset : -offset) - w / 2, y: h - height, width: w, height: height)
                    let path = Path(roundedRect: rect, cornerRadius: min(w, height) / 2)
                    if gust { context.stroke(path, with: .color(gustColor), lineWidth: 1) }
                    else { context.fill(path, with: .color(speedColor)) }
                }
                if let degrees = point.windDirection, degrees.isFinite {
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: 0, y: 4))
                    arrow.addLine(to: CGPoint(x: 0, y: -4))
                    arrow.move(to: CGPoint(x: -3, y: -1))
                    arrow.addLine(to: CGPoint(x: 0, y: -4))
                    arrow.addLine(to: CGPoint(x: 3, y: -1))
                    let transform = CGAffineTransform(translationX: x, y: h + 15)
                        .rotated(by: CGFloat((degrees + 180) * .pi / 180))
                    context.stroke(arrow.applying(transform), with: .color(gustColor), lineWidth: 1.1)
                }
            }
        }
        .frame(height: HourlySeriesChartLayout.plotHeight + (direction ? 24 : 0))
        .background(alignment: .top) {
            RoundedRectangle(cornerRadius: 6).fill(theme.divider.opacity(0.12))
                .frame(height: HourlySeriesChartLayout.plotHeight)
        }
        .accessibilityLabel(direction ? "逐时风速、阵风和风向" : "逐时风速和阵风")
    }

    private var peakWindDirectionText: String? {
        guard let peak = peakValue(\.windSpeed) else { return nil }
        guard let point = points.first(where: { $0.windSpeed == peak.metersPerSecond }),
              let degrees = point.windDirection else { return nil }
        return "峰值风速时 \(WindDirectionFormatter.text(from: degrees)) \(Int(degrees.rounded()))°"
    }

    /// 单列：左实心（平均风速）+ 右空心（阵风），底部对齐、整列居中于柱心。
    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let peak = peakValue(\.windSpeed) {
                Text("峰值 平均风速 \(valueText(peak.metersPerSecond))（\(hourText(peak.time))）")
                    .font(.system(size: Theme.FontSize.footnote))
                    .foregroundStyle(theme.secondaryText)
            }
            if let peak = peakValue(\.windGusts) {
                Text("峰值 阵风 \(valueText(peak.metersPerSecond))（\(hourText(peak.time))）")
                    .font(.system(size: Theme.FontSize.footnote))
                    .foregroundStyle(theme.secondaryText)
            }
            // P2 · AC-B17b：逐时风向已接入（`hourlyFields` 追加 `wind_direction_10m`，
            // 探针实测 72 条 / 0 null / 6~360°）。此处给出**读图约定**与**峰值时刻的方位**。
            // 图例必须写清箭头约定：气象风向是「风**来向**」，而箭头画的是「风**去向**」
            // （`+180°`），不写明就会读反 180°。
            if peakWindDirectionText != nil {
                Text("箭头 = 风的去向（风向为来向）")
                    .font(.system(size: Theme.FontSize.footnote))
                    .foregroundStyle(theme.secondaryText)
                if let direction = peakWindDirectionText {
                    Text(direction)
                        .font(.system(size: Theme.FontSize.footnote))
                        .foregroundStyle(theme.secondaryText)
                }
            }
        }
    }

    // MARK: - 派生（纯计算，无副作用）

    /// 轴标签：首格「现在」+ 每 6 小时一格（与降水图共用同一派生，口径一致）。
    private var axisLabels: [String] {
        HourlySeriesAxis.labels(times: points.map(\.time), timeZone: timeZone)
    }

    /// 两根柱各自的宽度（列宽的 `multiBarWidthRatio`，下限 1.5pt 保证描边可见）。
    private func barWidth(width: CGFloat) -> CGFloat {
        let columnWidth = HourlySeriesChartLayout.columnWidth(count: points.count, width: width)
        return max(1.5, columnWidth * Self.multiBarWidthRatio)
    }

    /// 柱高：两序列**共用**的归一化基准（窗口内两序列最大值，下限 1 m/s）。
    /// - 0.0 m/s：2pt 基线刻度（有数据、无风）；
    /// - nil：**不进入本函数**（调用点不画柱）→ nil 与 0.0 在屏上可区分。
    private func peakValue(_ field: KeyPath<HourlyPoint, Double?>) -> (metersPerSecond: Double, time: Date)? {
        let values = points.compactMap { point -> (metersPerSecond: Double, time: Date)? in
            guard let metersPerSecond = point[keyPath: field] else { return nil }
            return (metersPerSecond, point.time)
        }
        return values.max { $0.metersPerSecond < $1.metersPerSecond }
    }

    /// 数值 + 单位符号：走**既有** `UnitPreference` 换算路径（AC-C5），
    /// 与主屏指标格的「风速 / 阵风」两格同源，单位切换时两者同步。
    private func valueText(_ metersPerSecond: Double) -> String {
        let value = UnitPreference.displayWindSpeed(ms: metersPerSecond)
        return "\(String(format: "%.1f", value)) \(UnitPreference.windSpeedSymbol())"
    }

    // MARK: - 纯函数（可静态推演）

    /// 整块隐藏判据：`hourly` 为空，或窗口内**风速与阵风全为 nil**（无任何可用值）。
    /// 任一项有值即渲染（只画有值的那一项，另一项留空 —— 不补 0）。
    static func isDataInsufficient(_ points: [HourlyPoint]) -> Bool {
        guard !points.isEmpty else { return true }
        return !points.contains { $0.windSpeed != nil || $0.windGusts != nil }
    }

    /// 两序列共用的归一化基准：窗口内 `windSpeed` / `windGusts` 的最大值，
    /// 下限 `minimumScalePeak`（避免微风窗口里柱高比例失真）。
    static func scalePeak(_ points: [HourlyPoint]) -> Double {
        let values: [Double] = points.flatMap { point in
            [point.windSpeed, point.windGusts].compactMap { $0 }
        }
        return max(values.max() ?? 0, minimumScalePeak)
    }

    // MARK: - 时间文案

    /// 「H时」——按选中城市时区渲染（`WeatherTimeFormatter` 内缓存格式器）。
    private func hourText(_ date: Date) -> String {
        WeatherTimeFormatter.string(from: date, format: "H时", timeZone: timeZone)
    }
}
