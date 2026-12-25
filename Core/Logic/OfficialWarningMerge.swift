//
//  OfficialWarningMerge.swift
//  Core / Logic  [App + Widget 共用]
//
//  国内源预警（彩云）与 NMC 官方预警合并：按稳定 id 与「类型 + 原文标题」
//  去重，保留 NMC 条目在前、国内源补充条目在后，绝不覆盖或改色。
//
//  Core 纪律：仅 import Foundation；无 I/O / 无 Date()。
//

import Foundation

enum OfficialWarningMerge {

    /// 合并两组预警，结果按传入顺序保持稳定。
    static func merge(primary: [OfficialWarningItem],
                      supplemental: [OfficialWarningItem]) -> [OfficialWarningItem] {
        guard !supplemental.isEmpty else { return primary }
        var result = primary
        var ids = Set(result.map(\.id))
        var signatures = Set(result.map(signature))
        for item in supplemental {
            let key = signature(item)
            guard !ids.contains(item.id), !signatures.contains(key) else { continue }
            result.append(item)
            ids.insert(item.id)
            signatures.insert(key)
        }
        return result
    }

    private static func signature(_ item: OfficialWarningItem) -> String {
        let kind = item.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = item.rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(kind)|\(title)"
    }
}
