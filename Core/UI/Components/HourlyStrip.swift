//
//  HourlyStrip.swift
//  Core / UI / Components  [App + Widget 共用]
//
//  逐小时横向条（列宽 56pt）。首项显示「现在」。
//
//  ⚠️ **事实更正（经代码核实）**：本组件**只被主屏使用**，小组件不复用它。
//  历史上本文件头部曾写「主屏与 Medium 小组件复用」，该断言**不成立**：
//  `ZhishengWeatherWidget/MediumWeatherView` 明确注释「刻意不用 HourlyStrip」
//  （Medium 宽度仅约 338pt，横向滚动区在小组件里不可用），改用自己的布局；
//  `ZhishengWeatherWidget/LargeWeatherView` 亦自带逐时布局。
//  这个错误断言曾一路传导进 PRD 的 AC 与架构文档的设计理由（据此要求"加行不得
//  溢出小组件"），属**事实前提被证伪**。改动本组件时请以此段为准，
//  不要再据"小组件复用"推出任何约束。
//
//  D-4：时间渲染改按**传入时区**（默认设备时区）格式化，不再用写死设备时区的
//  静态格式器——App 侧由 VM 透传 selectedTimeZone，异地城市的逐小时时间才正确。
//

import SwiftUI

/// 逐小时横向滚动条。
/// @MainActor：与项目内其他 View 一致（SwiftUI 仅对 body 推断主 actor 隔离），
/// 且下方时间渲染经 `WeatherTimeFormatter`（@MainActor）——整体标注消除非隔离盲区。
@MainActor
struct HourlyStrip: View {

    /// 逐小时点（已按 now 起截取）。
    let points: [HourlyPoint]
    /// 首项文案（默认「现在」）。
    var leadingLabel: String = "现在"
    var referenceDate: Date? = nil
    var selectedDate: Date? = nil
    var onSelect: ((Date?) -> Void)? = nil

    @Environment(\.weatherTheme) private var theme

    private func representsNow(_ index: Int, _ point: HourlyPoint) -> Bool {
        guard let referenceDate else { return index == 0 }
        return index == 0 && point.time.timeIntervalSince(referenceDate) < 60
    }
    /// 列宽。
    var columnWidth: CGFloat = 56
    /// 图标字号。
    var symbolSize: CGFloat = 16
    /// 时间渲染时区（D-4）。默认设备时区；App 侧由 ContentView 透传
    /// `viewModel.selectedTimeZone`，小组件侧沿用默认（widget 载荷无时区，本轮不涉及）。
    var timeZone: TimeZone = .current
    /// 今日真实日出/日落（用于逐时图标昼夜判定；nil → 按城市时区 6–18 点视觉兜底）。
    var sunrise: Date? = nil
    var sunset: Date? = nil
    /// 是否渲染「降水概率」行（P2 数据补全，已取到未展示的补渲染）。
    ///
    /// 默认 `true`：本组件**当前唯一调用点是主屏**（见文件头的「事实更正」段，
    /// 小组件不复用本组件），主屏可用即应展示。
    ///
    /// 该开关保留的意义是"将来出现高度受限的调用点时可关掉"，**不是**为了小组件
    /// ——早期设计理由（"保护小组件 Medium 不溢出"）建立在被证伪的复用前提上。
    /// 带默认值保证既有调用点不改也能编译。
    var showsPrecipitationProbability: Bool = true

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 4) {
                if points.count > 1 {
                    trendChart
                        .frame(width: contentWidth, height: 38)
                        .padding(.horizontal, 2)
                }
                LazyHStack(spacing: 8) {
                    ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                        if let onSelect, let referenceDate,
                           representsNow(index, point) || (60...86400).contains(point.time.timeIntervalSince(referenceDate)) {
                            let now = representsNow(index, point)
                            let selected = now ? selectedDate == nil : selectedDate == point.time
                            Button { onSelect(now || selected ? nil : point.time) } label: {
                                column(index: index, point: point)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home.hour.\(index)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        } else {
                            column(index: index, point: point)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    // MARK: - Private

    /// 内容总宽度（N 列 + 间距 + 左右内边距）。
    private var contentWidth: CGFloat {
        let count = CGFloat(max(points.count, 1))
        return count * columnWidth + max(0, count - 1) * 8 + 4
    }

    /// 平滑温度趋势折线 + 柔和渐变填充（与下方逐时列同一横向节奏）。
    private var trendChart: some View {
        let temps = points.map(\.temperature)
        let minTemp = temps.min() ?? 0
        let maxTemp = temps.max() ?? 1
        let span = max(maxTemp - minTemp, 0.001)
        let count = CGFloat(points.count)
        let usableWidth = contentWidth - 4
        let step = count > 1 ? usableWidth / count : usableWidth
        let pointsXY: [CGPoint] = points.enumerated().map { index, point in
            let x = 2 + step * (CGFloat(index) + 0.5)
            let normalized = (point.temperature - minTemp) / span
            let y = 32 - CGFloat(normalized) * 26
            return CGPoint(x: x, y: y)
        }
        let bottomY: CGFloat = 36
        return ZStack {
            Path { path in
                guard let first = pointsXY.first, let last = pointsXY.last else { return }
                path.move(to: CGPoint(x: first.x, y: bottomY))
                path.addLine(to: first)
                for index in 1..<pointsXY.count {
                    let previous = pointsXY[index - 1]
                    let current = pointsXY[index]
                    let mid = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)
                    path.addQuadCurve(to: mid, control: previous)
                    if index == pointsXY.count - 1 {
                        path.addQuadCurve(to: current, control: mid)
                    }
                }
                path.addLine(to: CGPoint(x: last.x, y: bottomY))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [theme.accent.opacity(0.32), theme.accent.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Path { path in
                guard let first = pointsXY.first else { return }
                path.move(to: first)
                for index in 1..<pointsXY.count {
                    let previous = pointsXY[index - 1]
                    let current = pointsXY[index]
                    let mid = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)
                    path.addQuadCurve(to: mid, control: previous)
                    if index == pointsXY.count - 1 {
                        path.addQuadCurve(to: current, control: mid)
                    }
                }
            }
            .stroke(
                LinearGradient(
                    colors: [theme.accentSecondary, theme.accent],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            )
        }
        .drawingGroup()
        .accessibilityHidden(true)
    }

    private func column(index: Int, point: HourlyPoint) -> some View {
        let now = representsNow(index, point)
        let selected = selectedDate.map { $0 == point.time } ?? now
        return VStack(spacing: 8) {
            Text(now
                 ? leadingLabel
                 : WeatherTimeFormatter.string(from: point.time,
                                               format: "H时",
                                               timeZone: timeZone))
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? theme.primaryText : theme.secondaryText)
                .lineLimit(1)

            WeatherSymbol(code: point.weatherCode,
                          isDay: Self.isDaytime(point.time,
                                                timeZone: timeZone,
                                                sunrise: sunrise,
                                                sunset: sunset),
                          size: max(symbolSize, 20))
                .frame(height: 24)

            Text("\(Int(point.temperature.rounded()))°")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.primaryText)
                .monospacedDigit()
                .lineLimit(1)

            // P2 数据补全：已取到未展示的补渲染——逐时降水概率。
            // nil（服务端未返回 / 元素 null / 旧缓存）→ 显示 "--"，绝不显示 0%；
            // 概率 ≥ 20 用清透雨蓝标示，否则淡灰（复用同一概率值，不另起数字）。
            if showsPrecipitationProbability {
                if let probability = point.precipitationProbability {
                    let pct = Int(probability.rounded())
                    Text("\(pct)%")
                        .font(.system(size: 11, weight: pct >= 50 ? .semibold : .regular))
                        .foregroundStyle(pct >= 20
                                         ? theme.accent
                                         : theme.secondaryText.opacity(0.65))
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text("--")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.secondaryText.opacity(0.6))
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .frame(width: columnWidth)
        .background(
            selected ? theme.accent.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    /// 依据传入时区与真实日出/日落判断某时刻是否白天（仅用于图标选择）。
    ///
    /// 优先用 sunrise/sunset 在城市时区下的墙钟秒数比较（支持跨日与极昼跨午夜）；
    /// 两者缺失时回退城市时区 6:00–17:59 的视觉兜底，**绝不**使用设备 Calendar.current。
    nonisolated static func isDaytime(_ date: Date,
                                      timeZone: TimeZone = .current,
                                      sunrise: Date? = nil,
                                      sunset: Date? = nil) -> Bool {
        if let sunrise, let sunset {
            let rise = secondsOfDay(sunrise, in: timeZone)
            let set = secondsOfDay(sunset, in: timeZone)
            let current = secondsOfDay(date, in: timeZone)
            if abs(set - rise) > 60 {
                if rise < set {
                    return current >= rise && current < set
                }
                // 极昼/跨午夜：日照跨过 0 点。
                return current >= rise || current < set
            }
        }
        let seconds = secondsOfDay(date, in: timeZone)
        return seconds >= 6 * 3600 && seconds < 18 * 3600
    }

    private nonisolated static func secondsOfDay(_ date: Date, in timeZone: TimeZone) -> TimeInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hours = TimeInterval(components.hour ?? 0)
        let minutes = TimeInterval(components.minute ?? 0)
        let seconds = TimeInterval(components.second ?? 0)
        return hours * 3600 + minutes * 60 + seconds
    }
}
