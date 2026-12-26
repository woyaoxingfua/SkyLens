//
//  Phase1AtmosphereTests.swift
//  ZhishengWeatherTests
//
//  Phase 1 纯逻辑：街道精简、大气状态派生、引擎切换契约、渲染省电闸门与 Debug 预览直达。
//

import XCTest
@testable import ZhishengWeather

final class Phase1AtmosphereTests: XCTestCase {

    private let shanghai = TimeZone(identifier: "Asia/Shanghai") ?? .current

    private func previewDate(hour: Int, minute: Int = 0) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        return try XCTUnwrap(calendar.date(from: DateComponents(year: 2026,
                                                                month: 12,
                                                                day: 23,
                                                                hour: hour,
                                                                minute: minute)))
    }

    private func makeSnapshot(code: Int = 0, cloudCover: Double? = nil) -> WeatherSnapshot {
        var snapshot = WeatherSnapshot(
            location: LocationInfo(name: "深圳市", latitude: 22.5431, longitude: 114.0579,
                                   isFallback: false, country: "中国",
                                   administrativeArea: "广东省", locality: "深圳市",
                                   subLocality: "南山区", street: "科技南路15号"),
            temperature: 22,
            apparentTemperature: 21,
            weatherCode: code,
            windSpeed: 4,
            windDirection: 135,
            humidity: 65,
            isDay: true,
            hourly: [],
            dailyHigh: 25,
            dailyLow: 17,
            daily: nil,
            cloudCover: cloudCover,
            fetchedAt: Date(timeIntervalSince1970: 1_797_000_000)
        )
        snapshot.visibility = 12000
        snapshot.elevation = 47
        return snapshot
    }

    // MARK: - Street subtitle

    func testStreetFormatterPrefersRoadNameAndDropsBuildingUnit() {
        XCTAssertEqual(StreetDisplayFormatter.conciseStreet("福中三路市民中心C区1楼"), "福中三路")
        XCTAssertEqual(StreetDisplayFormatter.conciseStreet("粤海街道科技南路18号"), "科技南路")
        XCTAssertEqual(StreetDisplayFormatter.conciseStreet("滨海大道10000号"), "滨海大道")
        XCTAssertEqual(StreetDisplayFormatter.conciseStreet("深南大道"), "深南大道")
        XCTAssertEqual(StreetDisplayFormatter.conciseStreet("粤海街道"), "粤海街道")
        XCTAssertEqual(StreetDisplayFormatter.conciseStreet("深圳湾一号大厦C区1楼"), "深圳湾一号")
        XCTAssertNil(StreetDisplayFormatter.conciseStreet(nil))
        XCTAssertNil(StreetDisplayFormatter.conciseStreet("   "))
    }

    // MARK: - Solar / lunar phase

    func testSolarPositionNoonIsHighAndMidnightIsBelowHorizon() throws {
        let noon = try previewDate(hour: 12, minute: 30)
        let midnight = try previewDate(hour: 0)
        let noonPos = AtmosphereStateBuilder.solarPosition(for: noon, latitude: 22.5431,
                                                           longitude: 114.0579,
                                                           timeZone: shanghai)
        let midnightPos = AtmosphereStateBuilder.solarPosition(for: midnight, latitude: 22.5431,
                                                               longitude: 114.0579,
                                                               timeZone: shanghai)
        XCTAssertGreaterThan(noonPos.altitude, 35)
        XCTAssertLessThan(midnightPos.altitude, -35)
        XCTAssertTrue((150...210).contains(noonPos.azimuth), "正午太阳应位于南方附近")
    }

    func testGoldenHourIsLowPositiveAltitudeAndWestAzimuth() throws {
        let date = try previewDate(hour: 17, minute: 30)
        let pos = AtmosphereStateBuilder.solarPosition(for: date, latitude: 22.5431,
                                                       longitude: 114.0579,
                                                       timeZone: shanghai)
        XCTAssertGreaterThan(pos.altitude, -2)
        XCTAssertLessThan(pos.altitude, 8)
        XCTAssertTrue((225...275).contains(pos.azimuth))
    }

    func testMoonPhaseOverrideIsHonestAndWaningCrescentStaysWaning() throws {
        let noon = try previewDate(hour: 12)
        let snapshot = makeSnapshot()
        let full = AtmosphereStateBuilder.state(snapshot: snapshot, date: noon,
                                                timeZone: shanghai,
                                                moonAgeFractionOverride: 0.5)
        XCTAssertEqual(full.moonPhaseAngle, Double.pi, accuracy: 1e-9)
        XCTAssertEqual(full.moonIllumination, 1, accuracy: 1e-9)

        let crescent = AtmosphereStateBuilder.state(snapshot: snapshot, date: noon,
                                                    timeZone: shanghai,
                                                    moonAgeFractionOverride: 0.86)
        XCTAssertFalse(crescent.moonWaxing)
        XCTAssertLessThan(crescent.moonIllumination, 0.25)
        XCTAssertGreaterThan(crescent.moonIllumination, 0.05)
        XCTAssertGreaterThan(crescent.moonPhaseAngle, Double.pi * 1.5)
        XCTAssertLessThan(crescent.moonPhaseAngle, Double.pi * 2)
    }

    // MARK: - Weather derivation / normalization

    func testWeatherCodesDeriveCloudRainSnowAndThunder() {
        XCTAssertEqual(AtmosphereStateBuilder.defaultRain(for: 65), 0.90)
        XCTAssertEqual(AtmosphereStateBuilder.defaultSnow(for: 75), 0.78)
        XCTAssertEqual(AtmosphereStateBuilder.defaultCloudCover(for: 99), 0.94)
        XCTAssertGreaterThan(AtmosphereStateBuilder.defaultCloudCover(for: 3),
                             AtmosphereStateBuilder.defaultCloudCover(for: 0))
        let thunder = AtmosphereStateBuilder.state(snapshot: makeSnapshot(code: 99),
                                                   date: Date(timeIntervalSince1970: 1_797_000_000),
                                                   timeZone: shanghai)
        XCTAssertTrue(thunder.thunderstorm)
        XCTAssertGreaterThan(thunder.rainIntensity, 0.8)
    }

    func testStateNormalizesOverridesAndRidge() throws {
        let date = try previewDate(hour: 22)
        let snapshot = makeSnapshot(code: 3, cloudCover: 80)
        let state = AtmosphereStateBuilder.state(snapshot: snapshot,
                                                 date: date,
                                                 timeZone: shanghai,
                                                 aqi: -5,
                                                 roll: 4,
                                                 pitch: -4,
                                                 cloudCoverOverride: 1.5,
                                                 rainOverride: -0.2,
                                                 thunderOverride: true,
                                                 lightningFlash: 2)
        XCTAssertEqual(state.cloudCover, 1)
        XCTAssertEqual(state.rainIntensity, 0)
        XCTAssertEqual(state.thunderstorm, true)
        XCTAssertEqual(state.aqi, 0)
        XCTAssertEqual(state.roll, 1)
        XCTAssertEqual(state.pitch, -1)
        XCTAssertEqual(state.lightningFlash, 1)
        XCTAssertEqual(state.horizonRidge.count, TerrainProfileEngine.ridgePointCount)
        XCTAssertTrue(state.horizonRidge.allSatisfy { (0...1).contains($0) })
    }

    func testClearStateNeverUsesDateNowAndKeepsFiniteSolarMoon() {
        let date = Date(timeIntervalSince1970: 1_797_000_000)
        let state = AtmosphereStateBuilder.clearState(date: date,
                                                      timeZone: shanghai)
        XCTAssertTrue(state.solarAltitudeDegrees.isFinite)
        XCTAssertTrue(state.solarAzimuthDegrees.isFinite)
        XCTAssertTrue(state.moonAltitudeDegrees.isFinite)
        XCTAssertEqual(state.cloudCover, 0.12)
        XCTAssertEqual(state.horizonRidge.count, 12)
    }

    func testHomePullReleaseAndCancellation() {
        XCTAssertEqual(HomeDisplayPreferences.stage(69), 0)
        XCTAssertEqual(HomeDisplayPreferences.stage(70), 1)
        XCTAssertEqual(HomeDisplayPreferences.stage(141), 1)
        XCTAssertEqual(HomeDisplayPreferences.stage(142), 2)
        XCTAssertEqual(HomeDisplayPreferences.distance(CGSize(width: 160, height: 150)), 0)
        XCTAssertEqual(HomeDisplayPreferences.distance(CGSize(width: 0, height: -150)), 0)
    }

    // MARK: - Terrain engine contract

    func testTerrainEngineModeHasThreeStablePersistedCases() throws {
        XCTAssertEqual(TerrainEngineMode.allCases, [.a, .b, .c])
        XCTAssertEqual(TerrainEngineMode.allCases.map(\.rawValue), ["A", "B", "C"])
        XCTAssertEqual(TerrainEngineMode.fallback, .b)
        for mode in TerrainEngineMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            XCTAssertEqual(try JSONDecoder().decode(TerrainEngineMode.self, from: encoded), mode)
        }
    }

    func testTerrainEngineModePreferencePersistsAndFallsBackCleanly() throws {
        let suite = "zs.test.terrainEngineMode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preference = TerrainEngineModePreference(defaults: defaults)
        XCTAssertEqual(preference.mode(), .b)

        for mode in TerrainEngineMode.allCases {
            preference.setMode(mode)
            XCTAssertEqual(defaults.string(forKey: TerrainEngineModePreference.key), mode.rawValue)
            XCTAssertEqual(TerrainEngineModePreference(defaults: defaults).mode(), mode)
        }

        XCTAssertEqual(TerrainEngineModePreference.normalized(" b "), .b)
        defaults.set("not-an-engine", forKey: TerrainEngineModePreference.key)
        XCTAssertEqual(TerrainEngineModePreference(defaults: defaults).mode(), .b)
        defaults.removeObject(forKey: TerrainEngineModePreference.key)
        XCTAssertEqual(TerrainEngineModePreference(defaults: defaults).mode(), .b)
    }

    // MARK: - Render gate / preview args

    func testRenderGateRequiresVisibleForegroundSceneAndApp() {
        XCTAssertTrue(AtmosphereRenderGate.shouldRender(isVisible: true,
                                                        sceneIsActive: true,
                                                        appIsActive: true))
        XCTAssertFalse(AtmosphereRenderGate.shouldRender(isVisible: false,
                                                         sceneIsActive: true,
                                                         appIsActive: true))
        XCTAssertFalse(AtmosphereRenderGate.shouldRender(isVisible: true,
                                                         sceneIsActive: false,
                                                         appIsActive: true))
        XCTAssertFalse(AtmosphereRenderGate.shouldRender(isVisible: true,
                                                         sceneIsActive: true,
                                                         appIsActive: false))
    }

#if DEBUG
    func testPreviewLaunchArgumentsResolveSceneAndCleanFlag() {
        XCTAssertNil(AtmospherePreviewLaunch.resolve(arguments: ["ZhishengWeather"]))
        let launch = AtmospherePreviewLaunch.resolve(arguments: [
            "ZhishengWeather", "-atmospherePreview", "-atmosphereScene", "storm", "-atmosphereClean"
        ])
        XCTAssertEqual(launch?.scene, .thunderstorm)
        XCTAssertEqual(launch?.clean, true)
        XCTAssertEqual(AtmospherePreviewLaunch.resolve(arguments: [
            "ZhishengWeather", "-atmospherePreview"
        ])?.scene, .noonClear)
    }
#endif
}
