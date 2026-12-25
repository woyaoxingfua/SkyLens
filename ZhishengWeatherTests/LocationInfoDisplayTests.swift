//
//  LocationInfoDisplayTests.swift
//  ZhishengWeatherTests
//

import XCTest
@testable import ZhishengWeather

final class LocationInfoDisplayTests: XCTestCase {

    func testMunicipalityDeduplicatesCityAndShowsDistrict() {
        let info = LocationInfo(name: "当前位置",
                                latitude: 39.92, longitude: 116.45,
                                isFallback: false,
                                country: "中国",
                                administrativeArea: "北京市",
                                locality: "北京市",
                                subLocality: "朝阳区",
                                street: "三里屯街道")
        XCTAssertEqual(info.displayCityTitle, "北京 · 朝阳区")
        XCTAssertEqual(info.displayStreetSubtitle, "三里屯街道")
    }

    func testPrefectureCityKeepsCityAndDistrict() {
        let info = LocationInfo(name: "当前位置",
                                latitude: 22.54, longitude: 113.95,
                                isFallback: false,
                                country: "中国",
                                administrativeArea: "广东省",
                                locality: "深圳市",
                                subLocality: "南山区",
                                street: "粤海街道")
        XCTAssertEqual(info.displayCityTitle, "深圳市 · 南山区")
        XCTAssertEqual(info.displayStreetSubtitle, "粤海街道")
    }

    func testMissingStreetReturnsNilAndMissingAddressFallsBackToName() {
        let noStreet = LocationInfo(name: "当前位置",
                                    latitude: 30.27, longitude: 120.16,
                                    isFallback: false,
                                    locality: "杭州市",
                                    subLocality: "西湖区")
        XCTAssertEqual(noStreet.displayCityTitle, "杭州市 · 西湖区")
        XCTAssertNil(noStreet.displayStreetSubtitle)

        let bare = LocationInfo(name: "当前位置",
                                latitude: 30.27, longitude: 120.16,
                                isFallback: false)
        XCTAssertEqual(bare.displayCityTitle, "当前位置")
        XCTAssertNil(bare.displayStreetSubtitle)
        XCTAssertEqual(LocationInfo.beijing.displayCityTitle, "北京")
    }

    func testLegacyLocationJSONWithoutAddressFieldsDecodesCompatibly() throws {
        let json = """
        { "name": "北京", "latitude": 39.9042, "longitude": 116.4074, "isFallback": true }
        """
        let info = try JSONDecoder().decode(LocationInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info.name, "北京")
        XCTAssertNil(info.country)
        XCTAssertNil(info.administrativeArea)
        XCTAssertNil(info.locality)
        XCTAssertNil(info.subLocality)
        XCTAssertNil(info.street)
        XCTAssertEqual(info.displayCityTitle, "北京")
        XCTAssertNil(info.displayStreetSubtitle)
    }

    func testNewAddressFieldsRoundTripThroughJSON() throws {
        let info = LocationInfo(name: "当前位置",
                                latitude: 22.54, longitude: 113.95,
                                isFallback: false,
                                country: "中国",
                                administrativeArea: "广东省",
                                locality: "深圳市",
                                subLocality: "南山区",
                                street: "粤海街道")
        let data = try JSONEncoder().encode(info)
        let decoded = try JSONDecoder().decode(LocationInfo.self, from: data)
        XCTAssertEqual(decoded, info)
        XCTAssertEqual(decoded.displayCityTitle, "深圳市 · 南山区")
    }

    func testSearchedCityWithoutLocalityShowsCityNameNotProvince() {
        let city = City(name: "杭州", latitude: 30.25, longitude: 120.17,
                        isCurrentLocation: false,
                        country: "中国", admin1: "浙江")
        let info = city.locationInfo
        XCTAssertEqual(info.locality, "杭州")
        XCTAssertEqual(info.displayCityTitle, "杭州")
    }
}
