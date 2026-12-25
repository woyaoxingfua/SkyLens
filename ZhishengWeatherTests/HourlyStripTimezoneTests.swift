//
//  HourlyStripTimezoneTests.swift
//  ZhishengWeatherTests
//

import XCTest
@testable import ZhishengWeather

final class HourlyStripTimezoneTests: XCTestCase {

    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private let newYork = TimeZone(identifier: "America/New_York")!

    private func date(_ iso: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        return try XCTUnwrap(formatter.date(from: iso))
    }

    func testDaytimeUsesPassedTimeZoneNotDeviceCalendar() throws {
        // 2026-01-15 12:00 上海 = 04:00 UTC（设备若为 UTC 旧逻辑会判成黑夜）。
        let shanghaiNoon = try date("2026-01-15T04:00:00Z")
        XCTAssertTrue(HourlyStrip.isDaytime(shanghaiNoon, timeZone: shanghai))
        // 同一绝对时刻在纽约是 1 月 14 日 23:00 → 夜。
        XCTAssertFalse(HourlyStrip.isDaytime(shanghaiNoon, timeZone: newYork))
    }

    func testSunriseSunsetBoundariesInCityTimeZone() throws {
        // 上海当地 2026-01-15：日出 06:50 (2026-01-14T22:50Z)，日落 17:10 (2026-01-15T09:10Z)。
        let sunrise = try date("2026-01-14T22:50:00Z")
        let sunset = try date("2026-01-15T09:10:00Z")
        let beforeSunrise = try date("2026-01-14T22:30:00Z") // 上海 06:30
        let morning = try date("2026-01-15T00:00:00Z")        // 上海 08:00
        let eveningAfterSunset = try date("2026-01-15T10:00:00Z") // 上海 18:00

        XCTAssertFalse(HourlyStrip.isDaytime(beforeSunrise, timeZone: shanghai,
                                             sunrise: sunrise, sunset: sunset))
        XCTAssertTrue(HourlyStrip.isDaytime(morning, timeZone: shanghai,
                                            sunrise: sunrise, sunset: sunset))
        XCTAssertFalse(HourlyStrip.isDaytime(eveningAfterSunset, timeZone: shanghai,
                                             sunrise: sunrise, sunset: sunset))
    }

    func testFallbackWithoutSunriseSunsetStillUsesPassedTimeZone() throws {
        let shanghaiNoon = try date("2026-01-15T04:00:00Z") // 上海 12:00
        XCTAssertTrue(HourlyStrip.isDaytime(shanghaiNoon, timeZone: shanghai))
        let shanghaiEvening = try date("2026-01-15T14:00:00Z") // 上海 22:00
        XCTAssertFalse(HourlyStrip.isDaytime(shanghaiEvening, timeZone: shanghai))
    }
}
