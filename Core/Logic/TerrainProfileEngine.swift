//
//  TerrainProfileEngine.swift
//  Core / Logic  [App + Widget 共用]
//
//  地貌分类纯函数：elevation / localRelief / isCoastal / hasSignificantRiver /
//  latitude / longitude / 城市特征 → TerrainProfile（六大地貌 + 归一化山脊轮廓）。
//
//  Core 纪律：仅 import Foundation；纯函数；无 Date()。
//

import Foundation

/// 六大地貌类型。
enum TerrainType: String, Codable, CaseIterable, Sendable {
    /// 沿海海滨。
    case coastal
    /// 高山高原（海拔 ≥ 1800m 或 10km 高差 ≥ 1200m）。
    case alpine
    /// 丘陵山城（10km 高差 250–1200m）。
    case mountainCity
    /// 水乡河谷（有显著河道 / 水系）。
    case riverValley
    /// 平原都市。
    case urbanPlain
    /// 西北干燥沙丘 / 戈壁。
    case aridDunes

    /// 展示名。
    var displayName: String {
        switch self {
        case .coastal: return "沿海"
        case .alpine: return "高山"
        case .mountainCity: return "山城"
        case .riverValley: return "河谷"
        case .urbanPlain: return "平原"
        case .aridDunes: return "干旱"
        }
    }
}

/// 本地地貌画像（随共享载荷可选下发，供小组件与主屏共享轮廓）。
struct TerrainProfile: Codable, Equatable, Sendable {
    var type: TerrainType
    /// 归一化 8–16 点山脊轮廓高度（0…1，12 点）。
    var ridgeProfile: [Double]
    /// 中心海拔（米）；nil = 缺测（UI 显示 "--"，绝不合成 0m）。
    var elevationMeters: Int?
    /// 展示标签，如「沿海 · 12m」「高山 · 2418m」。
    var tagText: String
    var localRelief: Double? = nil
    var isCoastal: Bool? = nil
}

/// 地貌分类与山脊轮廓生成（纯函数）。
enum TerrainProfileEngine {

    /// 山脊轮廓点数。
    static let ridgePointCount = 12
    /// 高山阈值：海拔 ≥ 1800m。
    static let alpineElevationThreshold: Double = 1800
    /// 高山阈值：10km 高差 ≥ 1200m。
    static let alpineReliefThreshold: Double = 1200
    /// 山城阈值：10km 高差 ≥ 250m。
    static let mountainReliefThreshold: Double = 250

    /// 地貌分类纯函数。
    static func classify(elevation: Double?,
                         localRelief: Double?,
                         isCoastal: Bool,
                         hasSignificantRiver: Bool,
                         latitude: Double?,
                         longitude: Double?,
                         cityName: String? = nil,
                         country: String? = nil) -> TerrainType {
        let elevationValue = elevation.flatMap { $0.isFinite ? $0 : nil }
        let reliefValue = localRelief.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }

        if let elevationValue, elevationValue >= alpineElevationThreshold {
            return .alpine
        }
        if let reliefValue, reliefValue >= alpineReliefThreshold {
            return .alpine
        }
        if isCoastal {
            return .coastal
        }
        if hasSignificantRiver {
            return .riverValley
        }
        if isAridDunes(elevation: elevationValue,
                       relief: reliefValue,
                       latitude: latitude,
                       longitude: longitude,
                       cityName: cityName) {
            return .aridDunes
        }
        if let reliefValue, reliefValue >= mountainReliefThreshold {
            return .mountainCity
        }
        // 高差缺测但海拔较高（500–1800m）的内陆城市按山城处理（不伪造数值，仅分类）。
        if reliefValue == nil, let elevationValue, elevationValue >= 500 {
            return .mountainCity
        }
        return .urbanPlain
    }

    /// 生成地貌画像（主入口）。
    static func profile(elevation: Double?,
                        localRelief: Double?,
                        isCoastal: Bool,
                        hasSignificantRiver: Bool,
                        latitude: Double?,
                        longitude: Double?,
                        cityName: String? = nil,
                        country: String? = nil) -> TerrainProfile {
        let type = classify(elevation: elevation,
                            localRelief: localRelief,
                            isCoastal: isCoastal,
                            hasSignificantRiver: hasSignificantRiver,
                            latitude: latitude,
                            longitude: longitude,
                            cityName: cityName,
                            country: country)
        let elevationValue = elevation.flatMap { $0.isFinite ? $0 : nil }
        let reliefValue = localRelief.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let elevationInt = elevationValue.map { Int($0.rounded()) }
        let tag: String
        if let elevationInt {
            tag = "\(type.displayName) · \(elevationInt)m"
        } else {
            tag = "\(type.displayName) · 海拔 --"
        }
        let ridge = ridgeProfile(type: type,
                                 relief: reliefValue,
                                 latitude: latitude,
                                 longitude: longitude)
        return TerrainProfile(type: type,
                              ridgeProfile: ridge,
                              elevationMeters: elevationInt,
                              tagText: tag,
                              localRelief: reliefValue,
                              isCoastal: isCoastal)
    }

    /// 别名：按快照/已有值构造（与 `profile` 同源）。
    static func makeProfile(elevation: Double?,
                            localRelief: Double?,
                            isCoastal: Bool,
                            hasSignificantRiver: Bool,
                            latitude: Double?,
                            longitude: Double?,
                            cityName: String? = nil,
                            country: String? = nil) -> TerrainProfile {
        profile(elevation: elevation,
                localRelief: localRelief,
                isCoastal: isCoastal,
                hasSignificantRiver: hasSignificantRiver,
                latitude: latitude,
                longitude: longitude,
                cityName: cityName,
                country: country)
    }

    /// 确定性归一化山脊轮廓（12 点，0…1）。
    static func ridgeProfile(type: TerrainType,
                             relief: Double?,
                             latitude: Double?,
                             longitude: Double?) -> [Double] {
        let count = ridgePointCount
        // 地形幅度：真实高差驱动远山高低；缺测时仅保留低平基准，不夸大。
        let amplitude: Double
        let base: Double
        switch type {
        case .alpine:
            amplitude = relief.map { min(0.85, max(0.35, $0 / 1600.0)) } ?? 0.55
            base = 0.28
        case .mountainCity:
            amplitude = relief.map { min(0.70, max(0.18, $0 / 1000.0)) } ?? 0.22
            base = 0.16
        case .coastal:
            amplitude = relief.map { min(0.45, max(0.06, $0 / 1800.0)) } ?? 0.10
            base = 0.10
        case .riverValley:
            amplitude = relief.map { min(0.40, max(0.05, $0 / 1800.0)) } ?? 0.10
            base = 0.08
        case .aridDunes:
            amplitude = relief.map { min(0.45, max(0.08, $0 / 1200.0)) } ?? 0.14
            base = 0.10
        case .urbanPlain:
            amplitude = relief.map { min(0.28, max(0.02, $0 / 2500.0)) } ?? 0.04
            base = 0.06
        }
        let phase = ((latitude ?? 0) * 0.73 + (longitude ?? 0) * 1.17)
        var values: [Double] = []
        values.reserveCapacity(count)
        for index in 0..<count {
            let x = Double(index) / Double(max(count - 1, 1))
            let wave1 = sin(x * .pi * 2.1 + phase) * 0.5 + 0.5
            let wave2 = sin(x * .pi * 4.7 + phase * 1.9) * 0.5 + 0.5
            let raw = base + amplitude * (0.68 * wave1 + 0.32 * wave2)
            values.append(min(max(raw, 0), 1))
        }
        return values
    }

    /// 将任意数组重采样并归一化到 8–16 点、0…1（供外部真实轮廓数据复用）。
    static func normalizedRidge(from raw: [Double], count: Int = 12) -> [Double] {
        let target = min(max(count, 8), 16)
        guard !raw.isEmpty else { return Array(repeating: 0, count: target) }
        let finite = raw.map { $0.isFinite ? $0 : 0 }
        let maxValue = finite.max() ?? 0
        let minValue = finite.min() ?? 0
        let span = maxValue - minValue
        guard span > 1e-9 else {
            let flat = min(max(abs(maxValue), 0), 1)
            return Array(repeating: flat, count: target)
        }
        return (0..<target).map { index in
            let position = Double(index) / Double(max(target - 1, 1)) * Double(finite.count - 1)
            let lower = Int(position.rounded(.down))
            let upper = min(lower + 1, finite.count - 1)
            let fraction = position - Double(lower)
            let interpolated = finite[lower] * (1 - fraction) + finite[upper] * fraction
            return min(max((interpolated - minValue) / span, 0), 1)
        }
    }

    // MARK: - 西北干燥区判定

    private static func isAridDunes(elevation: Double?,
                                    relief: Double?,
                                    latitude: Double?,
                                    longitude: Double?,
                                    cityName: String?) -> Bool {
        let keywords = ["新疆", "甘肃", "宁夏", "内蒙古", "青海", "敦煌", "吐鲁番",
                        "喀什", "和田", "哈密", "酒泉", "嘉峪关", "银川", "中卫",
                        "阿拉善", "戈壁", "沙漠", "克拉玛依", "库尔勒", "阿克苏"]
        if let cityName, keywords.contains(where: { cityName.contains($0) }) {
            return true
        }
        guard let latitude, let longitude,
              latitude.isFinite, longitude.isFinite else { return false }
        let inNorthwest = (35.0...48.0).contains(latitude)
            && (73.0...106.0).contains(longitude)
        guard inNorthwest else { return false }
        // 有显著高差且非干旱盆地 → 更可能是山地；高差低/缺测的西北城市按干旱地貌。
        if let relief, relief >= 600 { return false }
        if let elevation, elevation < 500 { return false }
        return true
    }
}
