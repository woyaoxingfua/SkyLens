import SwiftUI
import UIKit

struct ScrollSample {
    var count = 0, over25 = 0, over50 = 0, updates = 0
    var longest = 0.0
    mutating func add(_ ms: Double) {
        count += 1
        if ms > 25 { over25 += 1 }
        if ms > 50 { over50 += 1 }
        longest = max(longest, ms)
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
        let maxMS = String(format: "%.1f", s.longest)
        lines.insert("\(mode.title) · \(power) · \(s.count) 次间隔 · 最长 \(maxMS) ms\n>25 ms 共 \(s.over25) 次，>50 ms 共 \(s.over50) 次，容器更新 \(s.updates) 次", at: 0)
        lines = Array(lines.prefix(20))
    }
}

struct ScrollDiagnosticsView: View {
    @Bindable var meter = ScrollDiagnostics.shared
    var body: some View {
        List {
            Section {
                Toggle("记录实况和多源滚动", isOn: $meter.enabled)
                Text("iOS \(UIDevice.current.systemVersion) · 屏幕最高 \(UIScreen.main.maximumFramesPerSecond) Hz")
            } footer: {
                Text("开启后返回实况、多源上下滑动，停止后回这里查看。仅测量拖动和惯性滚动时主线程回调间隔，以及滚动容器桥接视图的更新次数，无法直接测量 GPU 掉帧。仅在本次运行中保留最近 20 条。")
            }
            if !meter.lines.isEmpty {
                Section("最近记录 · 新到旧") {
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
