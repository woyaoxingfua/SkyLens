//
//  PureWeatherSceneTests.swift
//  ZhishengWeatherTests
//
//  纯净实景 24h 时间轴：跨日天光、播放时钟与逐时采样的诚实缺测边界。
//

import XCTest
@testable import ZhishengWeather

final class PureWeatherSceneTests: XCTestCase {

    private let timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

    private func makeSnapshot(fetchedAt: Date,
                              sunrise: Date? = nil,
                              sunset: Date? = nil,
                              hourly: [HourlyPoint] = [],
                              daily: [DailyForecast]? = nil) -> WeatherSnapshot {
        WeatherSnapshot(location: LocationInfo(name: "深圳市", latitude: 22.54, longitude: 113.95,
                                               isFallback: false),
                        temperature: 22,
                        apparentTemperature: 21,
                        weatherCode: 1,
                        windSpeed: 3,
                        windDirection: 120,
                        humidity: 55,
                        isDay: true,
                        hourly: hourly,
                        dailyHigh: 28,
                        dailyLow: 18,
                        daily: daily,
                        sunrise: sunrise,
                        sunset: sunset,
                        fetchedAt: fetchedAt)
    }

    private func localDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return try XCTUnwrap(calendar.date(from: DateComponents(year: year,
                                                                month: month,
                                                                day: day,
                                                                hour: hour)))
    }

    func testPlaybackClockStopsAt24WithoutDoubleWrap() {
        XCTAssertEqual(PureWeatherSceneView.playbackDuration(from: 0), 12, accuracy: 1e-9)
        XCTAssertEqual(PureWeatherSceneView.playbackDuration(from: 6), 9, accuracy: 1e-9)
        XCTAssertEqual(PureWeatherSceneView.playbackOffset(startOffset: 0, elapsed: 12),
                       24, accuracy: 1e-9)
        XCTAssertEqual(PureWeatherSceneView.playbackOffset(startOffset: 6, elapsed: 9),
                       24, accuracy: 1e-9)
        XCTAssertEqual(PureWeatherSceneView.playbackOffset(startOffset: 20, elapsed: 3),
                       24, accuracy: 1e-9)
    }

    func testSolarEventsUseTargetDayAndNextDayDailyRow() throws {
        let day1 = try localDate(2026, 1, 1)
        let day2 = day1.addingTimeInterval(86_400)
        let sunrise1 = day1.addingTimeInterval(7 * 3600 + 10 * 60)
        let sunset1 = day1.addingTimeInterval(17 * 3600 + 20 * 60)
        let sunrise2 = day2.addingTimeInterval(7 * 3600 + 11 * 60)
        let sunset2 = day2.addingTimeInterval(17 * 3600 + 21 * 60)
        let daily = [
            DailyForecast(date: day1, weatherCode: 1, tempMax: 20, tempMin: 10,
                          precipitationProbability: 0, sunrise: sunrise1, sunset: sunset1),
            DailyForecast(date: day2, weatherCode: 2, tempMax: 21, tempMin: 11,
                          precipitationProbability: 10, sunrise: sunrise2, sunset: sunset2)
        ]
        let snapshot = makeSnapshot(fetchedAt: day1.addingTimeInterval(10 * 3600),
                                    sunrise: sunrise1, sunset: sunset1, daily: daily)

        let nextDay = PureWeatherSceneView.solarEvents(for: day2.addingTimeInterval(12 * 3600),
                                                       snapshot: snapshot,
                                                       timeZone: timeZone)
        XCTAssertEqual(nextDay.sunrise, sunrise2)
        XCTAssertEqual(nextDay.sunset, sunset2)

        let beyondForecast = PureWeatherSceneView.solarEvents(for: day2.addingTimeInterval(3 * 86_400),
                                                              snapshot: snapshot,
                                                              timeZone: timeZone)
        XCTAssertNil(beyondForecast.sunrise)
        XCTAssertNil(beyondForecast.sunset)
    }

    func testFallbackSolarSkyFollowsTargetWallClockNotCurrentIsDay() throws {
        let noon = try localDate(2026, 1, 2, 12)
        let midnight = try localDate(2026, 1, 2, 0)
        let dayState = SolarSkyEngine.state(for: noon,
                                            sunrise: nil,
                                            sunset: nil,
                                            timeZone: timeZone,
                                            fallbackIsDay: false)
        let nightState = SolarSkyEngine.state(for: midnight,
                                              sunrise: nil,
                                              sunset: nil,
                                              timeZone: timeZone,
                                              fallbackIsDay: true)
        XCTAssertTrue(dayState.isDaylight)
        XCTAssertFalse(nightState.isDaylight)
        XCTAssertEqual(dayState.phase, .noonClear)
    }

    func testSampleWithinHourlyRangeDoesNotBackfillFutureFromSnapshot() throws {
        let start = try localDate(2026, 1, 1, 10)
        let hourly = [
            HourlyPoint(time: start, temperature: 10, weatherCode: 1,
                        windSpeed: 5, apparentTemperature: 9, windDirection: 90),
            HourlyPoint(time: start.addingTimeInterval(3600), temperature: 20, weatherCode: 3)
        ]
        let snapshot = makeSnapshot(fetchedAt: start, hourly: hourly)
        let future = PureWeatherSceneView.sample(snapshot: snapshot,
                                                 at: start.addingTimeInterval(1860),
                                                 isDay: true)
        XCTAssertEqual(future.temperature ?? 0, 15.1666667, accuracy: 1e-6)
        XCTAssertEqual(future.weatherCode, 3)
        XCTAssertNil(future.windSpeed, "未来小时缺风时不得用当前快照补值")
        XCTAssertNil(future.humidity, "未来小时不继承当前湿度")
    }

    func testSampleUsesCurrentSnapshotOnlyWithinCurrentWindow() throws {
        let start = try localDate(2026, 1, 1, 10)
        let snapshot = makeSnapshot(fetchedAt: start)
        let current = PureWeatherSceneView.sample(snapshot: snapshot, at: start, isDay: true)
        let future = PureWeatherSceneView.sample(snapshot: snapshot,
                                                 at: start.addingTimeInterval(7200),
                                                 isDay: true)
        XCTAssertEqual(current.temperature, 22)
        XCTAssertEqual(current.weatherCode, 1)
        XCTAssertEqual(current.windSpeed, 3)
        XCTAssertNil(future.temperature)
        XCTAssertNil(future.weatherCode)
        XCTAssertNil(future.windSpeed)
    }

    func testSampleOutsideHourlyWindowIsNilInsteadOfClamping() throws {
        let start = try localDate(2026, 1, 1, 10)
        let hourly = [
            HourlyPoint(time: start, temperature: 10, weatherCode: 1),
            HourlyPoint(time: start.addingTimeInterval(3600), temperature: 12, weatherCode: 2)
        ]
        let snapshot = makeSnapshot(fetchedAt: start, hourly: hourly)
        let after = PureWeatherSceneView.sample(snapshot: snapshot,
                                                at: start.addingTimeInterval(3 * 3600),
                                                isDay: true)
        XCTAssertNil(after.temperature)
        XCTAssertNil(after.weatherCode)
    }

    func testSceneStartsWithObservationEvenWhenForecastDisagreesOrStartsLater() throws {
        let now = try localDate(2026, 1, 1, 10)
        for delay in [0.0, 3600.0] {
            let point = HourlyPoint(time: now.addingTimeInterval(delay), temperature: 26,
                                    weatherCode: 95, windSpeed: 14)
            let real = makeSnapshot(fetchedAt: now, hourly: [point])
            let sample = PureWeatherSceneView.sample(snapshot: real, at: now, isDay: true)
            XCTAssertEqual(sample.temperature, real.temperature)
            XCTAssertEqual(sample.weatherCode, real.weatherCode)
            XCTAssertEqual(sample.windSpeed, real.windSpeed)
        }
    }

    func testTimelineChangesWeatherAlongWithTemperature() throws {
        let now = try localDate(2026, 1, 1, 10)
        let next = now.addingTimeInterval(3600)
        let point = HourlyPoint(time: next, temperature: 5, weatherCode: 95, windSpeed: 12,
                                windDirection: 260, visibility: 1200)
        var observation = makeSnapshot(fetchedAt: now, hourly: [point])
        observation.cloudCover = 0
        let hour = PureWeatherSceneView.sample(snapshot: observation, at: next, isDay: true)
        let state = PureWeatherSceneView.sceneState(snapshot: observation, sample: hour, date: next,
                                                     timeZone: timeZone, aqi: 87, terrain: nil)
        XCTAssertTrue(state.thunderstorm)
        XCTAssertGreaterThan(state.cloudCover, 0.6)
        XCTAssertEqual(state.windSpeed, 12)
        XCTAssertEqual(state.visibilityMeters, 1200)
        XCTAssertNil(state.aqi)
    }

    func testMissingFutureNeverRepeatsCurrentStorm() throws {
        let now = try localDate(2026, 1, 1, 10)
        let future = now.addingTimeInterval(7200)
        var storm = makeSnapshot(fetchedAt: now)
        storm.weatherCode = 95
        let missing = PureWeatherSceneView.sample(snapshot: storm, at: future, isDay: true)
        let state = PureWeatherSceneView.sceneState(snapshot: storm, sample: missing, date: future,
                                                     timeZone: timeZone, aqi: 50, terrain: nil)
        XCTAssertNil(missing.weatherCode)
        XCTAssertFalse(state.thunderstorm)
        XCTAssertEqual(state.rainIntensity, 0)
    }

    func testSceneRatePrioritizesMotionAndHonorsPowerLimits() {
        XCTAssertEqual(SceneCadence.fps(limited: false, active: false), 15)
        XCTAssertEqual(SceneCadence.fps(limited: false, active: true), 30)
        XCTAssertEqual(SceneCadence.fps(limited: true, active: false), 10)
        XCTAssertEqual(SceneCadence.fps(limited: true, active: true), 20)
        XCTAssertFalse(SceneCadence.needsMotion(AtmosphereVisualState()))
        XCTAssertTrue(SceneCadence.needsMotion(AtmosphereVisualState(rainIntensity: 0.5)))
        XCTAssertTrue(SceneCadence.needsMotion(AtmosphereVisualState(snowIntensity: 0.5)))
        XCTAssertTrue(SceneCadence.needsMotion(AtmosphereVisualState(thunderstorm: true)))
    }
}
