import XCTest
@testable import ZhishengWeather

final class LocalProductTests: XCTestCase {
    private func report(_ item: LocalProduct, _ json: String) throws -> LocalReport {
        try LocalReport.decode(Data(json.utf8), product: item, zone: .current, now: Date())
    }

    func testScrollSampleCountsOnlyLongIntervals() {
        var s = ScrollIntervals()
        for value in [8.3, 16.7, 25, 25.2, 50, 90] { s.add(value) }
        XCTAssertEqual(s.count, 6)
        XCTAssertEqual(s.over25, 3)
        XCTAssertEqual(s.over50, 1)
        XCTAssertEqual(s.longest, 90)
    }

    func testScrollClocksAndPhasesAreIndependent() {
        var s = ScrollSample()
        s.tick(now: 1, timestamp: 1, pan: .began)
        XCTAssertEqual(s.callback.count, 0)
        s.tick(now: 1.032, timestamp: 1.016, pan: .changed)
        s.tick(now: 1.040, timestamp: 1.032, pan: .ended)
        s.tick(now: 1.101, timestamp: 1.064, pan: .possible)
        XCTAssertEqual(s.callback.count, 3)
        XCTAssertEqual(s.callback.over25, 2)
        XCTAssertEqual(s.callback.over50, 1)
        XCTAssertEqual(s.draggingCount, 1)
        XCTAssertEqual(s.deceleratingCount, 2)
        XCTAssertEqual(s.draggingLong, 1)
        XCTAssertEqual(s.deceleratingLong, 1)
        XCTAssertEqual(s.display.over25, 1)
        XCTAssertEqual(s.display.over50, 0)
    }

    func testCoordinatesAndPaths() throws {
        for p in LocalProduct.allCases {
            let url = try p.url(host: "test.example.org", lat: 39.92, lon: 116.41)
            XCTAssertEqual(url.scheme, "https")
            if p == .rain || p == .life {
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(q?.first { $0.name == "location" }?.value, "116.41,39.92")
                if p == .life { XCTAssertEqual(q?.first { $0.name == "type" }?.value, "0") }
            } else { XCTAssertTrue(url.path.hasSuffix("/39.92/116.41")) }
            XCTAssertThrowsError(try p.url(host: "test.example.org", lat: .nan, lon: 116))
        }
    }

    func testRainAndIndices() throws {
        let rain = try report(.rain, #"{"code":"200","summary":"小雨","minutely":[{"fxTime":"2026-01-01T08:00+08:00","precip":"0.15","type":"rain"}]}"#)
        XCTAssertEqual(rain.rows.count, 2)
        XCTAssertTrue(rain.rows[1].title.contains("0.15 mm"))
        XCTAssertEqual(try report(.life, #"{"daily":[{"name":"穿衣","category":"凉","text":"外套"}]}"#).rows.first?.lines, ["凉","外套"])
        XCTAssertThrowsError(try report(.life, #"{"code":"429"}"#))
    }

    func testMissingWarningsAreNotAllClear() throws {
        XCTAssertThrowsError(try report(.alert, "{}"))
        XCTAssertEqual(try report(.alert, #"{"alerts":[]}"#).rows.count, 1)
        XCTAssertEqual(try report(.alert, #"{"alerts":[{"headline":"风","instruction":"防风"}]}"#).rows.first?.lines, ["防风"])
    }

    func testAirPeriodsAndUnits() throws {
        let raw = #"{"indexes":[{"name":"AQI","aqi":0}],"pollutants":[{"name":"CO","concentration":{"value":0.4,"unit":"ppm"}}]}"#
        for item in [LocalProduct.air, .hours, .days] {
            let key = item == .hours ? "hours" : "days"
            let result = try report(item, item == .air ? raw : "{\"" + key + "\":[" + raw + "]}")
            XCTAssertTrue(result.rows.first?.title.contains("AQI 0") == true)
            XCTAssertEqual(result.rows.last?.lines.first, "CO  0.4 ppm")
        }
    }
}
