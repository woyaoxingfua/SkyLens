//
//  StreetDisplayFormatter.swift
//  Core / Logic  [App + Widget 共用]
//
//  主屏/纯净模式/Widget/实时活动的街道副标题策略：
//  优先精简为道路名（如「福中三路」），避免直接露出「xx大厦C区1楼」这类门牌。
//  只做纯展示裁剪，原始 street 字段仍完整保留。
//

import Foundation

enum StreetDisplayFormatter {

    /// 道路后缀（长后缀优先；「街道」属行政区划，不在此列）。
    private static let roadSuffixes = [
        "大道", "大街", "环路", "公路", "高架路", "快速路",
        "路", "巷", "弄", "胡同", "径", "桥"
    ]

    /// 无道路后缀时，用于截断楼宇/门牌信息的标记。
    private static let buildingMarkers = [
        "大厦", "广场", "中心", "小区", "花园", "公寓", "科技园",
        "工业园", "商城", "酒店", "医院", "学校", "大学", "车站",
        "站", "号楼", "栋", "幢", "座", "单元", "楼", "室", "层"
    ]

    /// 街道/路名精简结果；nil = 无街道信息。
    static func conciseStreet(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 行政街道前缀（如「粤海街道科技南路18号」）先保留行政街道，
        // 如果后面还有真实道路名则优先取道路名。
        if let range = trimmed.range(of: "街道") {
            let prefix = String(trimmed[..<range.upperBound])
            let rest = String(trimmed[range.upperBound...])
            if let road = roadToken(in: rest) {
                return road
            }
            return prefix.count <= 8 ? prefix : nil
        }

        if let road = roadToken(in: trimmed) {
            return road
        }

        // 没有道路后缀：在第一个楼宇/门牌标记前截断。
        var cutIndex = trimmed.endIndex
        for marker in buildingMarkers {
            if let range = trimmed.range(of: marker), range.lowerBound < cutIndex {
                cutIndex = range.lowerBound
            }
        }
        let prefix = String(trimmed[..<cutIndex])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return nil }

        // 仍过长时只保留前 12 个字符并省略，绝不让门牌拖成长句。
        if prefix.count > 12 {
            return String(prefix.prefix(12)) + "…"
        }
        return prefix
    }

    /// 在字符串中找最早的完整道路后缀，并包含后缀本身。
    private static func roadToken(in text: String) -> String? {
        var bestRange: Range<String.Index>?
        var bestLength = 0
        for suffix in roadSuffixes {
            guard let range = text.range(of: suffix) else { continue }
            if let current = bestRange {
                if range.lowerBound < current.lowerBound
                    || (range.lowerBound == current.lowerBound
                        && suffix.count > bestLength) {
                    bestRange = range
                    bestLength = suffix.count
                }
            } else {
                bestRange = range
                bestLength = suffix.count
            }
        }
        guard let range = bestRange else { return nil }
        // 避免把「大道」截成「大」以外的短串：start 包含后缀全部。
        let road = String(text[..<range.upperBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !road.isEmpty else { return nil }
        if road.count > 16 { return String(road.prefix(16)) }
        return road
    }
}
