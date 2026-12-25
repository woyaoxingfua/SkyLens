//
//  OfficialWarningMergeTests.swift
//  ZhishengWeatherTests
//
//  NMC 与国内源（彩云）预警合并去重（不覆盖、不丢弃、不重复展示）。
//

import XCTest
@testable import ZhishengWeather

final class OfficialWarningMergeTests: XCTestCase {

    private func warning(id: String,
                         kind: String = "暴雨",
                         title: String,
                         color: NmcAlarmColor = .orange) -> OfficialWarningItem {
        OfficialWarningItem(id: id,
                            region: "广东省",
                            cityName: "深圳市",
                            administrativeCode: nil,
                            kind: kind,
                            color: color,
                            issuedAt: nil,
                            detailURL: nil,
                            rawTitle: title)
    }

    func testSupplementalWarningsAreAppended() {
        let primary = warning(id: "nmc-1", title: "深圳市气象台发布暴雨橙色预警")
        let supplemental = warning(id: "cy-1",
                                   kind: "暴雨",
                                   title: "深圳市气象台发布暴雨橙色预警信号")
        let merged = OfficialWarningMerge.merge(primary: [primary], supplemental: [supplemental])
        XCTAssertEqual(merged.map(\.id), ["nmc-1", "cy-1"])
    }

    func testSameIDAndSameSignatureAreDeduplicated() {
        let primary = warning(id: "same", title: "大风黄色预警")
        let sameID = warning(id: "same", title: "另一条")
        let sameSignature = warning(id: "different-id", title: " 大风黄色预警 ")
        let merged = OfficialWarningMerge.merge(primary: [primary],
                                                supplemental: [sameID, sameSignature])
        XCTAssertEqual(merged.map(\.id), ["same"])
    }

    func testEmptyPrimaryStillKeepsDomesticSupplemental() {
        let supplemental = warning(id: "cy-only", title: "雷电黄色预警", color: .yellow)
        let merged = OfficialWarningMerge.merge(primary: [], supplemental: [supplemental])
        XCTAssertEqual(merged.map(\.id), ["cy-only"])
        XCTAssertEqual(merged.first?.color, .yellow)
    }
}
