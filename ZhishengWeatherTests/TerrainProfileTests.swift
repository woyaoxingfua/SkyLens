//
//  TerrainProfileTests.swift
//  ZhishengWeatherTests
//

import XCTest
@testable import ZhishengWeather

final class TerrainProfileTests: XCTestCase {

    func testSixTerrainClassifications() {
        XCTAssertEqual(TerrainProfileEngine.classify(elevation: 2418, localRelief: 80,
                                                     isCoastal: false, hasSignificantRiver: false,
                                                     latitude: 29.65, longitude: 91.1),
                       .alpine)
        XCTAssertEqual(TerrainProfileEngine.classify(elevation: 200, localRelief: 1300,
                                                     isCoastal: false, hasSignificantRiver: false,
                                                     latitude: 30, longitude: 110),
                       .alpine)
        XCTAssertEqual(TerrainProfileEngine.classify(elevation: 12, localRelief: 30,
                                                     isCoastal: true, hasSignificantRiver: false,
                                                     latitude: 36.07, longitude: 120.38),
                       .coastal)
        XCTAssertEqual(TerrainProfileEngine.classify(elevation: 320, localRelief: 600,
                                                     isCoastal: false, hasSignificantRiver: false,
                                                     latitude: 28.68, longitude: 115.86),
                       .mountainCity)
        XCTAssertEqual(TerrainProfileEngine.classify(elevation: 15, localRelief: 20,
                                                     isCoastal: false, hasSignificantRiver: true,
                                                     latitude: 31.23, longitude: 121.47),
                       .riverValley)
        XCTAssertEqual(TerrainProfileEngine.classify(elevation: 45, localRelief: 25,
                                                     isCoastal: false, hasSignificantRiver: false,
                                                     latitude: 39.90, longitude: 116.40),
                       .urbanPlain)
        XCTAssertEqual(TerrainProfileEngine.classify(elevation: 1100, localRelief: 120,
                                                     isCoastal: false, hasSignificantRiver: false,
                                                     latitude: 40.14, longitude: 94.66,
                                                     cityName: "敦煌"),
                       .aridDunes)
    }

    func testProfileTagAndRidgeNormalization() {
        let coastal = TerrainProfileEngine.profile(elevation: 12, localRelief: 40,
                                                   isCoastal: true, hasSignificantRiver: false,
                                                   latitude: 36.07, longitude: 120.38)
        XCTAssertEqual(coastal.type, .coastal)
        XCTAssertEqual(coastal.tagText, "沿海 · 12m")
        XCTAssertEqual(coastal.elevationMeters, 12)
        XCTAssertEqual(coastal.ridgeProfile.count, 12)
        XCTAssertTrue(coastal.ridgeProfile.allSatisfy { $0 >= 0 && $0 <= 1 })

        let alpine = TerrainProfileEngine.profile(elevation: 2418, localRelief: 900,
                                                  isCoastal: false, hasSignificantRiver: false,
                                                  latitude: 29.65, longitude: 91.1)
        XCTAssertEqual(alpine.tagText, "高山 · 2418m")
        XCTAssertGreaterThan(alpine.ridgeProfile.max() ?? 0, coastal.ridgeProfile.max() ?? 0,
                             "真实高差更高的高山应驱动更高的远山轮廓")
    }

    func testMissingElevationStaysNilNotZero() {
        let profile = TerrainProfileEngine.profile(elevation: nil, localRelief: nil,
                                                   isCoastal: false, hasSignificantRiver: false,
                                                   latitude: 39.9, longitude: 116.4)
        XCTAssertNil(profile.elevationMeters)
        XCTAssertTrue(profile.tagText.contains("海拔 --"))
        XCTAssertEqual(profile.ridgeProfile.count, 12)
        XCTAssertTrue(profile.ridgeProfile.allSatisfy { $0 >= 0 && $0 <= 0.25 },
                      "缺测时只保留低平基准，不夸大成山脉")
    }

    // MARK: - ElevationProfileService 格网 / 9 点采样

    func testGridKeySnapsToFiveKilometerGrid() {
        let a = ElevationProfileService.gridKey(latitude: 22.5401, longitude: 113.9502)
        let b = ElevationProfileService.gridKey(latitude: 22.5420, longitude: 113.9480)
        let far = ElevationProfileService.gridKey(latitude: 31.2304, longitude: 121.4737)
        XCTAssertEqual(a, b, "0.05° 格网内同一城市应共享缓存键")
        XCTAssertNotEqual(a, far)
    }

    func testNineSampleCoordinatesCenterAndEightBearings() {
        let samples = ElevationProfileService.sampleCoordinates(latitude: 30, longitude: 120)
        XCTAssertEqual(samples.count, 9)
        XCTAssertEqual(samples[0].latitude, 30, accuracy: 1e-9)
        XCTAssertEqual(samples[0].longitude, 120, accuracy: 1e-9)
        XCTAssertNil(samples[0].bearing)
        XCTAssertEqual(samples.dropFirst().compactMap(\.bearing), [0, 45, 90, 135, 180, 225, 270, 315])
    }

    func testComputeProfileReliefAndDominantPeakBearing() throws {
        let sampledAt = Date(timeIntervalSince1970: 1_780_000_000)
        let response = ElevationResponse(elevation: [50, 55, 80, 60, 58, 52, 48, 47, 45])
        let profile = try ElevationProfileService.computeProfile(response, sampledAt: sampledAt)
        XCTAssertEqual(profile.centerElevation, 50)
        XCTAssertEqual(profile.localRelief, 35, accuracy: 1e-9)
        XCTAssertEqual(profile.dominantPeakBearing, 45)
        XCTAssertEqual(profile.sampledAt, sampledAt)

        let flat = try ElevationProfileService.computeProfile(
            ElevationResponse(elevation: [50, 45, 48, 49, 50, 47, 46, 44, 43]),
            sampledAt: sampledAt
        )
        XCTAssertNil(flat.dominantPeakBearing, "最高点不高于中心时方位角为 nil")
        XCTAssertThrowsError(try ElevationProfileService.computeProfile(
            ElevationResponse(elevation: [nil, nil]), sampledAt: sampledAt))
    }

    func testElevationURLContainsNineCoordinates() throws {
        let url = try XCTUnwrap(ElevationProfileService.url(latitude: 30, longitude: 120))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let lat = try XCTUnwrap(items.first { $0.name == "latitude" }?.value)
        let lon = try XCTUnwrap(items.first { $0.name == "longitude" }?.value)
        XCTAssertEqual(lat.split(separator: ",").count, 9)
        XCTAssertEqual(lon.split(separator: ",").count, 9)
    }
}
