import XCTest
@testable import ZhishengWeather

final class Phase2TerrainTests: XCTestCase {
    func testLegacyMigrationDoesNotOverwriteNewPreference() throws {
        let name = "terrain.\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        store.set(" c ", forKey: "zs.weather.terrainEngineMode")
        let pref = TerrainEngineModePreference(defaults: store)
        XCTAssertEqual(pref.mode(), .c)
        pref.setMode(.a)
        XCTAssertEqual(store.string(forKey: "zs.weather.sceneEngine"), "A")
        XCTAssertEqual(TerrainEngineModePreference(defaults: store).mode(), .a)
    }

    func testMountainPullsBackAndLooksFurther() {
        func plan(_ relief: Double, _ elevation: Double) -> TerrainCameraPlan {
            TerrainCameraPlan(latitude: 22, longitude: 114, relief: relief,
                              elevation: elevation, bearing: 0, roll: 0, tilt: 0)
        }
        let city = plan(0, 0), peak = plan(1200, 0)
        XCTAssertGreaterThan(peak.distance, city.distance)
        XCTAssertGreaterThan(peak.latitude, city.latitude)
        XCTAssertGreaterThan(plan(0, 2200).distance, city.distance)
        XCTAssertGreaterThan(city.latitude, 22)
    }

    func testMotionBoundsAndDateline() {
        let p = TerrainCameraPlan(latitude: 0, longitude: 179.9999, relief: 0,
                                  elevation: 0, bearing: 85, roll: 2, tilt: 1)
        XCTAssertLessThan(p.longitude, -179)
        XCTAssertEqual(p.pitch, 74)
        XCTAssertEqual(p.heading, 90)
    }

    func testInvalidDataProducesFiniteCamera() {
        let p = TerrainCameraPlan(latitude: .nan, longitude: .infinity, relief: .nan,
                                  elevation: .nan, bearing: .nan, roll: .nan, tilt: .nan)
        XCTAssertTrue(p.latitude.isFinite && p.longitude.isFinite)
        XCTAssertTrue((70...74).contains(p.pitch))
    }

    func testNightRainRetainsSatelliteContrastAndFogRespondsToVisibility() {
        var state = AtmosphereVisualState(solarAltitudeDegrees: -25, weatherCode: 63, cloudCover: 1, rainIntensity: 0.8)
        let night = TerrainLighting(state)
        XCTAssertLessThan(night.aerialTint, 0.50)
        XCTAssertGreaterThan(night.aerialTint, 0.35)
        XCTAssertEqual(night.directSun, 0)
        state.visibilityMeters = 500
        XCTAssertGreaterThan(TerrainLighting(state).aerialHaze, night.aerialHaze)
        state.solarAltitudeDegrees = 40
        let day = TerrainLighting(state)
        XCTAssertEqual(day.aerialTint, min(day.strength, 0.68), accuracy: 0.001)
    }

    func testNightAndHaze() {
        var state = AtmosphereVisualState()
        let noon = TerrainLighting(state)
        state.visibilityMeters = 800
        state.aqi = 180
        XCTAssertGreaterThan(TerrainLighting(state).haze, noon.haze)
        state.solarAltitudeDegrees = -24
        XCTAssertGreaterThan(TerrainLighting(state).strength, 0.65)
        XCTAssertLessThan(TerrainLighting(state, style: .white).strength,
                          TerrainLighting(state, style: .satellite).strength)
    }
}
