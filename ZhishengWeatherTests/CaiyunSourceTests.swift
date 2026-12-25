//
//  CaiyunSourceTests.swift
//  ZhishengWeatherTests
//

import XCTest
@testable import ZhishengWeather

final class CaiyunSourceTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    func testEndpointUsesLongitudeFirstAndAlertQueryForRealtime() throws {
        let url = try XCTUnwrap(CaiyunEndpoint.url(token: "test-token",
                                                   latitude: 39.9042,
                                                   longitude: 116.4074,
                                                   kind: .realtime))
        XCTAssertTrue(url.absoluteString.contains("/v2.6/test-token/116.4074,39.9042/realtime.json"))
        XCTAssertTrue(url.absoluteString.contains("alert=true"))

        let hourly = try XCTUnwrap(CaiyunEndpoint.url(token: "test-token",
                                                      latitude: 39.9042,
                                                      longitude: 116.4074,
                                                      kind: .hourly))
        XCTAssertTrue(hourly.absoluteString.contains("/hourly.json"))
        XCTAssertFalse(hourly.absoluteString.contains("alert=true"))
        XCTAssertNil(CaiyunEndpoint.url(token: "  ", latitude: 39.9, longitude: 116.4, kind: .daily))
        XCTAssertNil(CaiyunEndpoint.url(token: "x", latitude: .nan, longitude: 116.4, kind: .daily))
    }

    func testSkyconToWMOMappingIsHonest() {
        XCTAssertEqual(CaiyunMapper.wmoCode(from: "CLEAR_DAY"), 0)
        XCTAssertEqual(CaiyunMapper.wmoCode(from: "PARTLY_CLOUDY_NIGHT"), 2)
        XCTAssertEqual(CaiyunMapper.wmoCode(from: "MODERATE_RAIN"), 63)
        XCTAssertEqual(CaiyunMapper.wmoCode(from: "HEAVY_SNOW"), 75)
        XCTAssertNil(CaiyunMapper.wmoCode(from: "UNKNOWN_SKYCON"))
        XCTAssertNil(CaiyunMapper.wmoCode(from: nil))
        XCTAssertEqual(CaiyunMapper.isNight(skycon: "CLEAR_NIGHT"), true)
        XCTAssertEqual(CaiyunMapper.isNight(skycon: "CLEAR_DAY"), false)
    }

    func testMinutelyAggregatesIntoEightFifteenMinuteWindows() throws {
        // 120 分钟 × 每分钟强度 4 mm/h → 每个 15 分钟窗平均 4mm/h → 1.0mm/15min。
        let intensities: [LenientDouble?] = (0..<120).map { _ in LenientDouble(value: 4.0) }
        let probabilities: [LenientDouble?] = (0..<120).map { _ in LenientDouble(value: 0.5) }
        let dto = CaiyunMinutelyResponse(status: nil,
                                         result: .init(minutely: .init(datasource: nil,
                                                                       description: nil,
                                                                       precipitation_2h: intensities,
                                                                       precipitation: nil,
                                                                       probability: probabilities)))
        let points = try XCTUnwrap(CaiyunMapper.mapMinutely(dto, now: now))
        XCTAssertEqual(points.count, 8)
        XCTAssertEqual(points[0].precipitation, 1.0, accuracy: 1e-6)
        XCTAssertEqual(points[0].probability ?? 0, 50, accuracy: 1e-6)
        XCTAssertEqual(points[7].time, now.addingTimeInterval(7 * 15 * 60))
    }

    func testRealtimeMapperConvertsFractionsAndMissingRealtimeReturnsNil() throws {
        let json = """
        {
          "status": "ok",
          "result": {
            "realtime": {
              "temperature": 26.4,
              "apparent_temperature": 28.1,
              "skycon": "CLEAR_DAY",
              "humidity": 0.55,
              "cloudrate": 0.2,
              "visibility": 12.5,
              "pressure": 100820,
              "wind": { "speed": 3.2, "direction": 135 },
              "life_index": { "ultraviolet": { "index": 6 } },
              "air_quality": { "aqi": { "chn": 42, "usa": 38 } }
            }
          }
        }
        """
        let dto = try JSONDecoder().decode(CaiyunRealtimeResponse.self, from: Data(json.utf8))
        let realtime = try XCTUnwrap(CaiyunMapper.mapRealtime(dto))
        XCTAssertEqual(realtime.temperature, 26.4)
        XCTAssertEqual(realtime.weatherCode, 0)
        XCTAssertEqual(realtime.humidity, 55)
        XCTAssertEqual(realtime.visibility ?? 0, 12500, accuracy: 1e-6)
        XCTAssertEqual(realtime.aqi, 42)
        XCTAssertEqual(realtime.isDay, true)

        let empty = try JSONDecoder().decode(CaiyunRealtimeResponse.self, from: Data("{\"status\":\"ok\"}".utf8))
        XCTAssertNil(CaiyunMapper.mapRealtime(empty))
    }

    func testAlertMapperKeepsTitleAndColor() throws {
        let json = """
        {
          "status": "ok",
          "result": { "alert": { "content": [
            { "alertId": "a1", "title": "深圳市气象台发布暴雨橙色预警信号",
              "description": "未来3小时降雨", "code": "orange", "pubTime": "2026-01-15T10:00:00+08:00" }
          ] } }
        }
        """
        let dto = try JSONDecoder().decode(CaiyunAlertResponse.self, from: Data(json.utf8))
        let alerts = try XCTUnwrap(CaiyunMapper.mapAlerts(dto))
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.color, .orange)
        XCTAssertEqual(alerts.first?.kind, "暴雨")
        XCTAssertNotNil(alerts.first?.issuedAt)
    }
}
