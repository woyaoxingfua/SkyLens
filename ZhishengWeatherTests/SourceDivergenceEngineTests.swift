//
//  SourceDivergenceEngineTests.swift
//  ZhishengWeatherTests
//

import XCTest
@testable import ZhishengWeather

final class SourceDivergenceEngineTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    private func snapshot(temperature: Double?,
                          dailyHigh: Double,
                          minutelyProbability: Double?) -> WeatherSnapshot {
        var minutely: [MinutelyPrecipitationPoint]? = nil
        if let minutelyProbability {
            minutely = (0..<8).map { index in
                MinutelyPrecipitationPoint(time: now.addingTimeInterval(Double(index) * 900),
                                           precipitation: 0.2,
                                           probability: minutelyProbability)
            }
        }
        return WeatherSnapshot(location: .beijing,
                               temperature: temperature,
                               apparentTemperature: 20,
                               weatherCode: 2,
                               windSpeed: 3,
                               windDirection: 90,
                               humidity: 60,
                               isDay: true,
                               hourly: [],
                               dailyHigh: dailyHigh,
                               dailyLow: 15,
                               fetchedAt: now,
                               minutely15: minutely)
    }

    func testTemperatureGapAtThresholdProducesAlert() {
        let alerts = SourceDivergenceEngine.detect(
            primary: snapshot(temperature: 24, dailyHigh: 25, minutelyProbability: 10),
            comparison: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 10)
        )
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.kind, .temperatureGap)
        XCTAssertEqual(alerts.first?.delta, 4)
    }

    func testTemperatureGapBelowThreeDegreesProducesNoAlert() {
        let alerts = SourceDivergenceEngine.detect(
            primary: snapshot(temperature: 22.9, dailyHigh: 25.5, minutelyProbability: 10),
            comparison: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 10)
        )
        XCTAssertTrue(alerts.isEmpty)
    }

    func testPrecipitationContradictionAt60Vs20Thresholds() {
        let triggers = SourceDivergenceEngine.detect(
            primary: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 60),
            comparison: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 19)
        )
        XCTAssertEqual(triggers.map(\.kind), [.precipitationConflict])

        let boundaryNotTrigger = SourceDivergenceEngine.detect(
            primary: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 59),
            comparison: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 20)
        )
        XCTAssertTrue(boundaryNotTrigger.isEmpty)
    }

    func testMissingPrecipitationProbabilityIsNotTreatedAsZero() {
        let alerts = SourceDivergenceEngine.detect(
            primary: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 85),
            comparison: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: nil)
        )
        XCTAssertTrue(alerts.isEmpty, "nil（缺测）绝不当作 0% 参与降水矛盾判定")
    }

    func testBothDivergencesReturnedInStableOrder() {
        let alerts = SourceDivergenceEngine.detect(
            primary: snapshot(temperature: 25, dailyHigh: 25, minutelyProbability: 80),
            comparison: snapshot(temperature: 20, dailyHigh: 25, minutelyProbability: 5)
        )
        XCTAssertEqual(alerts.map(\.kind), [.temperatureGap, .precipitationConflict])
    }

    func testDomesticFeedVersusOpenMeteoDetection() {
        let feed = DomesticWeatherData(sourceID: .caiyun,
                                       realtime: DomesticRealtime(temperature: 24),
                                       minutely: [MinutelyPrecipitationPoint(time: now, precipitation: 0.5, probability: 80)],
                                       hourly: nil, daily: nil, warnings: nil, attributions: [],
                                       fetchedAt: now)
        let alerts = SourceDivergenceEngine.detect(
            primary: feed,
            openMeteo: snapshot(temperature: 20, dailyHigh: 24, minutelyProbability: 10),
            now: now,
            timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current
        )
        XCTAssertEqual(alerts.map(\.kind), [.temperatureGap, .precipitationConflict])
        XCTAssertEqual(alerts.first?.primarySourceID, .caiyun)
    }
}
