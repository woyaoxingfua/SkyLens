//
//  PureWeatherSceneTests.swift
//  ZhishengWeatherTests
//
//  纯净实景 24h 时间轴：跨日天光、播放时钟与逐时采样的诚实缺测边界。
//

import XCTest
import MetalKit
@testable import ZhishengWeather

final class PureWeatherSceneTests: XCTestCase {

    private let timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

    func testPreviewBoundToCityCoordinatesAndIssueTime() {
        let start = Date(timeIntervalSince1970: 1780318800)
        let date = start.addingTimeInterval(10800)
        let rain = HourlyPoint(time: date, temperature: 21, weatherCode: 63, precipitation: 2.5)
        var snapshot = makeSnapshot(fetchedAt: start, hourly: [rain])
        let selection = HomeForecastSelection(cityID: "A", snapshot: snapshot, date: date)
        XCTAssertEqual(selection.resolve(cityID: "A", snapshot: snapshot), rain)
        XCTAssertNil(selection.resolve(cityID: "B", snapshot: snapshot))
        let original = snapshot.location.latitude
        snapshot.location.latitude += 0.001
        XCTAssertNil(selection.resolve(cityID: "A", snapshot: snapshot))
        snapshot.location.latitude = original
        snapshot.fetchedAt = start.addingTimeInterval(1)
        XCTAssertNil(selection.resolve(cityID: "A", snapshot: snapshot))
    }

    func testMidnightRainAndMissingForecast() {
        let start = Date(timeIntervalSince1970: 1780318800)
        let date = start.addingTimeInterval(10800)
        let rain = HourlyPoint(time: date, temperature: 21, weatherCode: 63,
                               precipitationProbability: 90, precipitation: 2.5)
        var snapshot = makeSnapshot(fetchedAt: start, hourly: [rain])
        snapshot.rain = 20
        snapshot.weatherCode = 95
        func state(_ time: Date) -> AtmosphereVisualState {
            let sample = PureWeatherSceneView.sample(snapshot: snapshot, at: time, isDay: false)
            return PureWeatherSceneView.sceneState(snapshot: snapshot, sample: sample, date: time,
                                                  timeZone: timeZone, aqi: nil, terrain: nil)
        }
        XCTAssertEqual(state(date).rainIntensity, AtmosphereStateBuilder.rainSignal(code: 63, millimeters: 2.5))
        XCTAssertFalse(state(date).thunderstorm)
        XCTAssertEqual(state(date.addingTimeInterval(3600)).rainIntensity, 0)
        XCTAssertEqual(PureWeatherSceneView.precipitationText(rain), "降水 2.5 mm · 概率 90%")
        XCTAssertNil(PureWeatherSceneView.precipitationText(HourlyPoint(time: date, temperature: 20, weatherCode: 0)))
    }

    func testEnginesShareWeatherAndProjectAnglesOnlyOnce() {
        let site = TerrainSite(latitude: 22, longitude: 113, bearing: 30)
        var state = AtmosphereVisualState(solarAltitudeDegrees: 25, solarAzimuthDegrees: 100,
                                          moonAzimuthDegrees: 245, weatherCode: 95, cloudCover: 0.9,
                                          rainIntensity: 0.8, thunderstorm: true, windDirectionDegrees: 120)
        state.cameraYawOffsetDegrees = 60
        for mode in TerrainEngineMode.allCases {
            let projected = SceneProjection.sky(state, site: site, mode: mode)
            XCTAssertEqual(projected.solarAzimuthDegrees, 10)
            XCTAssertEqual(projected.moonAzimuthDegrees, 155)
            XCTAssertEqual(projected.windDirectionDegrees, 30)
            var restored = projected
            restored.solarAzimuthDegrees += 90
            restored.moonAzimuthDegrees += 90
            restored.windDirectionDegrees += 90
            restored.terrainBlendStart = state.terrainBlendStart
            XCTAssertEqual(restored, state)
        }
        let camera = DEMTerrainMeshBuilder.camera(relief: 0, elevation: 0, bearing: 30,
                                                 roll: 0, pitch: 0, yawOffsetDegrees: 60)
        XCTAssertLessThan(camera.eye.x, 0)
        XCTAssertEqual(camera.eye.z, 0, accuracy: 0.001)
        var clear = AtmosphereVisualState(solarAltitudeDegrees: 40, cloudCover: 0)
        let sunlight = TerrainLighting(clear)
        clear.cloudCover = 1
        XCTAssertGreaterThan(TerrainLighting(clear).strength, sunlight.strength)
        XCTAssertEqual(TerrainLighting(clear).directSun, 0)
    }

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

    @MainActor
    func testHomeSurfaceSuspendsAndResumes() {
        let surface = AtmosphereMTKView(frame: CGRect(x: 0, y: 0, width: 400, height: 860),
                                        device: MTLCreateSystemDefaultDevice())
        surface.homeSurface = true
        surface.configureBudget()
        let coordinator = AtmosphereRendererView.Coordinator()
        coordinator.attach(view: surface)
        defer { coordinator.teardown() }
        coordinator.setWindowVisible(true)
        XCTAssertEqual(surface.preferredFramesPerSecond, 15)
        XCTAssertFalse(surface.isPaused)
        coordinator.setSceneActive(false)
        XCTAssertTrue(surface.isPaused)
        coordinator.setSceneActive(true)
        XCTAssertFalse(surface.isPaused)
        coordinator.animated = false
        coordinator.applyGate()
        XCTAssertTrue(surface.isPaused)
        XCTAssertTrue(surface.enableSetNeedsDisplay)
        coordinator.setWindowVisible(false)
        XCTAssertTrue(surface.isPaused)
    }

    func testHomePowerPolicy() {
        XCTAssertFalse(HomeRenderPolicy.constrained(lowPower: false, thermal: .fair))
        XCTAssertTrue(HomeRenderPolicy.constrained(lowPower: false, thermal: .serious))
        XCTAssertTrue(HomeRenderPolicy.constrained(lowPower: false, thermal: .critical))
        XCTAssertTrue(HomeRenderPolicy.constrained(lowPower: true, thermal: .nominal))
        XCTAssertEqual(HomeRenderPolicy(scrolling: true, constrained: false).fps, 0)
        XCTAssertEqual(HomeRenderPolicy(scrolling: false, constrained: true).fps, 0)
    }

    @MainActor
    func testHomeAndSceneUseForecastWeatherAndOriginalCoordinates() {
        let date = Date(timeIntervalSince1970: 1780329600)
        let point = HourlyPoint(time: date, temperature: 16, weatherCode: 63, precipitation: 3)
        let snapshot = makeSnapshot(fetchedAt: date.addingTimeInterval(-1800), hourly: [point])
        let frame = WeatherSceneFrame(snapshot: snapshot, date: date, timeZone: timeZone, aqi: 150, terrain: nil)
        XCTAssertEqual(frame.site.latitude, snapshot.location.latitude)
        XCTAssertEqual(frame.site.longitude, snapshot.location.longitude)
        XCTAssertEqual(frame.sample.temperature, 16)
        XCTAssertEqual(frame.state.weatherCode, 63)
        XCTAssertTrue(frame.state.rainIntensity > 0)
        XCTAssertNil(frame.state.aqi)
        XCTAssertFalse(frame.state.isDay)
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
