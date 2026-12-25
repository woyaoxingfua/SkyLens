//
//  TerrainSilhouetteShape.swift
//  Core / UI  [App + Widget 共用]
//
//  轻量静态矢量地形轮廓 Shape：主 App 与桌面小组件（Small/Medium/Large）
//  共享同一套山脊数据，绘制本地真实起伏的远山剪影。
//

import SwiftUI

/// 归一化山脊剖面（0…1）→ 闭合地形剪影路径。
struct TerrainSilhouetteShape: Shape {

    /// 8–16 个 0…1 高度点（空数组 → 低平地平线）。
    var profile: [Double]
    /// 垂直占比（0…1，避免顶到天空区域）。
    var verticalScale: CGFloat = 0.82
    /// 最低基线高度（占 rect 高度比例）。
    var baseline: CGFloat = 0.02

    init(profile: [Double], verticalScale: CGFloat = 0.82, baseline: CGFloat = 0.02) {
        self.profile = profile
        self.verticalScale = verticalScale
        self.baseline = baseline
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.width > 0, rect.height > 0 else { return path }
        let points = Self.normalized(profile)
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        for (index, value) in points.enumerated() {
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(max(points.count - 1, 1))
            let height = (baseline + CGFloat(value) * verticalScale) * rect.height
            let y = rect.maxY - min(max(height, 0), rect.height)
            if index == 0 {
                path.addLine(to: CGPoint(x: x, y: y))
            } else {
                let previousX = rect.minX + rect.width * CGFloat(index - 1) / CGFloat(max(points.count - 1, 1))
                let previousValue = points[index - 1]
                let previousY = rect.maxY - min(max((baseline + CGFloat(previousValue) * verticalScale) * rect.height, 0), rect.height)
                let midX = (previousX + x) / 2
                path.addQuadCurve(to: CGPoint(x: x, y: y),
                                  control: CGPoint(x: midX, y: previousY))
            }
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    /// 过滤非有限值并限制在 8–16 点 / 0…1；空输入 → 12 点低平地平线。
    static func normalized(_ raw: [Double]) -> [Double] {
        let cleaned = raw.map { $0.isFinite ? min(max($0, 0), 1) : 0 }
        if cleaned.isEmpty {
            return Array(repeating: 0.06, count: 12)
        }
        if cleaned.count >= 8 && cleaned.count <= 16 {
            return cleaned
        }
        let target = min(max(cleaned.count, 8), 16)
        return (0..<target).map { index in
            let position = Double(index) / Double(max(target - 1, 1)) * Double(cleaned.count - 1)
            let lower = Int(position.rounded(.down))
            let upper = min(lower + 1, cleaned.count - 1)
            let t = position - Double(lower)
            return cleaned[lower] * (1 - t) + cleaned[upper] * t
        }
    }
}
