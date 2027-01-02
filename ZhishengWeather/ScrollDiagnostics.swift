import SwiftUI
import UIKit

struct ScrollIntervals {
    var count = 0, over25 = 0, over50 = 0
    var longest = 0.0
    mutating func add(_ ms: Double) {
        count += 1
        if ms > 25 { over25 += 1 }
        if ms > 50 { over50 += 1 }
        longest = max(longest, ms)
    }
}

struct ScrollSample {
    private(set) var callback = ScrollIntervals()
    private(set) var display = ScrollIntervals()
    private(set) var draggingCount = 0
    var deceleratingCount: Int { callback.count - draggingCount }
    private(set) var draggingLong = 0
    private(set) var deceleratingLong = 0
    var updates = 0
    private var previous: (callback: Double, display: Double)?

    // Classify each interval by the phase at its end.
    mutating func tick(now: Double, timestamp: Double, pan: UIGestureRecognizer.State) {
        defer { previous = (now, timestamp) }
        guard let previous else { return }
        let elapsed = (now - previous.callback) * 1000
        callback.add(elapsed)
        display.add((timestamp - previous.display) * 1000)
        // UIScrollView.isDragging alone did not separate the post-pan tail in UI tests.
        let dragging = pan == .began || pan == .changed
        if dragging { draggingCount += 1 }
        if elapsed > 25 {
            if dragging { draggingLong += 1 } else { deceleratingLong += 1 }
        }
    }
}

@Observable @MainActor final class ScrollDiagnostics {
    static let shared = ScrollDiagnostics()
    var enabled = false
    private(set) var lines: [String] = []
    func clear() { lines.removeAll() }
    func record(_ s: ScrollSample, mode: WeatherViewMode) {
        guard enabled else { return }
        let power = ProcessInfo.processInfo.isLowPowerModeEnabled ? "省电" : "正常供电模式"
        func summary(_ intervals: ScrollIntervals) -> String {
            let longest = String(format: "%.1f", intervals.longest)
            return "最长 \(longest) ms，超 25 ms \(intervals.over25) 次，超 50 ms \(intervals.over50) 次"
        }
        lines.insert("""
        \(mode.title) · \(power) · \(s.callback.count) 次间隔
        主线程回调 · \(summary(s.callback))
        回调超 25 ms / 总数 · 拖动 \(s.draggingLong)/\(s.draggingCount)，松手后 \(s.deceleratingLong)/\(s.deceleratingCount)
        显示时间戳 · \(summary(s.display))
        容器更新 \(s.updates) 次
        """, at: 0)
        lines = Array(lines.prefix(20))
    }
}

struct ScrollDiagnosticsView: View {
    @Bindable var meter = ScrollDiagnostics.shared
    private var deviceInfo: String {
        "iOS \(UIDevice.current.systemVersion) · 屏幕最高 \(UIScreen.main.maximumFramesPerSecond) Hz"
    }

    var body: some View {
        List {
            Section {
                Toggle("记录实况和多源滚动", isOn: $meter.enabled)
                Text(deviceInfo)
            } footer: {
                Text("开启后返回实况、多源上下滑动，停止后回这里查看。回调按主线程实际执行时间计，显示时间戳取自系统显示链接，两者都不能直接测量 GPU 掉帧。容器更新仅统计滚动桥接视图。本次运行保留最近 20 条。")
            }
            if !meter.lines.isEmpty {
                Section("最近记录 · 新到旧") {
                    ShareLink(item: ([deviceInfo] + meter.lines).joined(separator: "\n\n")) {
                        Label("分享滚动记录", systemImage: "square.and.arrow.up")
                    }
                    ForEach(meter.lines.indices, id: \.self) { i in
                        Text(meter.lines[i]).font(.footnote).monospacedDigit()
                    }
                    Button("清空记录", role: .destructive) { meter.clear() }
                }
            }
        }
        .navigationTitle("滚动诊断")
        .navigationBarTitleDisplayMode(.inline)
    }
}
