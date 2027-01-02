//
//  Phase3DEMTerrainTests.swift
//  ZhishengWeatherTests
//
//  Phase 3 引擎 C（真实 DEM 3D 物理浮雕）单元测试。
//  严格遵守 SC-31：无 try! / fatalError / as!。
//

import XCTest
import simd
@testable import ZhishengWeather

private final class DEMMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requestCountValue: Int = 0
    nonisolated(unsafe) private static var handlerBlock: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static func configure(handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        defer { lock.unlock() }
        requestCountValue = 0
        handlerBlock = handler
    }

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requestCountValue
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        requestCountValue = 0
        handlerBlock = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
        Self.lock.lock()
        Self.requestCountValue += 1
        handler = Self.handlerBlock
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class Phase3DEMTerrainTests: XCTestCase {

    func testMapPinsRemainDistinctWithinCityGrid() throws {
        var list = CityDirectory.initial()
        let first = try XCTUnwrap(City.pin(name: "A", latitude: 33.641, longitude: 114.80))
        let second = try XCTUnwrap(City.pin(name: "B", latitude: 33.643, longitude: 114.80))
        XCTAssertTrue(list.add(first))
        XCTAssertTrue(list.add(second))
        XCTAssertFalse(list.add(first))
        XCTAssertEqual(list.selectedCity, first)
        XCTAssertFalse(second.matches(first.locationInfo))
        let encoded = try JSONEncoder().encode(list.cities)
        XCTAssertEqual(try JSONDecoder().decode([City].self, from: encoded), list.cities)
        XCTAssertNil(City.pin(name: "", latitude: .nan, longitude: 0))
        XCTAssertNil(City.pin(name: "", latitude: 0, longitude: 181))
    }

    func testExplicitLocationBesideManualCity() {
        var list = CityDirectory.initial()
        let loc = City.beijingDefault.locationInfo
        XCTAssertTrue(list.upsertCurrentLocation(loc, explicit: true))
        XCTAssertEqual(Set(list.cities.map(\.id)).count, 2)
        XCTAssertFalse(list.upsertCurrentLocation(.beijing, explicit: true))
        XCTAssertEqual(list.cities.filter(\.isCurrentLocation).count, 1)
    }

    func testRainRequiresPhenomenonAndUsesAmount() {
        XCTAssertEqual(AtmosphereStateBuilder.rainSignal(code: 0, millimeters: 5), 0)
        XCTAssertEqual(AtmosphereStateBuilder.rainSignal(code: 71, millimeters: 5), 0)
        XCTAssertGreaterThan(AtmosphereStateBuilder.rainSignal(code: 61, millimeters: 6),
                             AtmosphereStateBuilder.rainSignal(code: 61, millimeters: 0.1))
    }

    override func tearDown() {
        DEMMockURLProtocol.reset()
        super.tearDown()
    }

    func testOrbitHasFixedPivotAndClearsRelief() {
        for relief in [10.0, 600.0, 1400.0] {
            var radii: [Float] = []
            for angle in stride(from: 0.0, through: 360.0, by: 15.0) {
                let cam = DEMTerrainMeshBuilder.camera(relief: relief, elevation: 100, bearing: 0,
                                                       roll: 0, pitch: 0, yawOffsetDegrees: angle,
                                                       pitchOffsetDegrees: 16)
                XCTAssertEqual(cam.target.x, 0)
                XCTAssertEqual(cam.target.z, 0)
                XCTAssertGreaterThan(cam.eye.y, Float(min(0.76, relief / 1650)))
                radii.append(cam.eye.x * cam.eye.x + cam.eye.z * cam.eye.z)
            }
            for value in radii { XCTAssertEqual(value, radii[0], accuracy: 0.00001) }
        }
    }

    func testGridKeyIsStableAndGroupsNearbyCoordinates() {
        let k1 = ElevationGridService.gridKey(latitude: 22.541, longitude: 114.051)
        let k2 = ElevationGridService.gridKey(latitude: 22.549, longitude: 114.059)
        let k3 = ElevationGridService.gridKey(latitude: 23.100, longitude: 114.051)
        XCTAssertEqual(k1, k2)
        XCTAssertNotEqual(k1, k3)
        XCTAssertEqual(ElevationGridService.gridKey(latitude: .nan, longitude: .infinity), "0_0")
    }

    func testSampleCoordinatesCoverNineByNineAndHandleHighLatitude() {
        let coords = ElevationGridService.sampleCoordinates(latitude: 22.54, longitude: 114.05)
        XCTAssertEqual(coords.count, 81)
        XCTAssertGreaterThan(coords[0].latitude, coords[80].latitude)
        XCTAssertLessThan(coords[0].longitude, coords[8].longitude)

        let arctic = ElevationGridService.sampleCoordinates(latitude: 84.5, longitude: 179.9)
        XCTAssertEqual(arctic.count, 81)
        for point in arctic {
            XCTAssertTrue(point.latitude.isFinite && point.longitude.isFinite)
            XCTAssertTrue((-85.0...85.0).contains(point.latitude))
            XCTAssertTrue((-180.0...180.0).contains(point.longitude))
        }
    }

    func testURLValidationRejectsInvalidCoordinates() {
        XCTAssertNotNil(ElevationGridService.url(latitude: 22.54, longitude: 114.05))
        XCTAssertNil(ElevationGridService.url(latitude: .nan, longitude: 114.05))
        XCTAssertNil(ElevationGridService.url(latitude: 95.0, longitude: 114.05))
        XCTAssertNil(ElevationGridService.url(latitude: 22.54, longitude: 200.0))
    }

    func testBuildGridFillsMissingAndNonFiniteValues() {
        let raw: [Double?] = [100, nil, .nan, 200, .infinity]
        let grid = ElevationGridService.buildGrid(latitude: 30,
                                                  longitude: 120,
                                                  spanKilometers: 10,
                                                  size: 3,
                                                  rawElevations: raw,
                                                  sampledAt: nil)
        XCTAssertEqual(grid.elevations.count, 9)
        XCTAssertTrue(grid.elevations.allSatisfy(\.isFinite))
        XCTAssertEqual(grid.minElevation, 100, accuracy: 1e-6)
        XCTAssertEqual(grid.maxElevation, 200, accuracy: 1e-6)
        XCTAssertEqual(grid.elevations[1], 150, accuracy: 1e-6)
        XCTAssertEqual(grid.elevations[8], 150, accuracy: 1e-6)
    }

    func testFallbackGridIsDeterministicAndDistinguishesRelief() {
        let plainA = ElevationGridService.fallbackGrid(latitude: 39.9, longitude: 116.4, elevation: 40, relief: 0, bearing: 90)
        let plainB = ElevationGridService.fallbackGrid(latitude: 39.9, longitude: 116.4, elevation: 40, relief: 0, bearing: 90)
        XCTAssertEqual(plainA, plainB)

        let mountain = ElevationGridService.fallbackGrid(latitude: 29.5, longitude: 103.5, elevation: 600, relief: 1200, bearing: 30)
        let plainSpan = plainA.maxElevation - plainA.minElevation
        let mountainSpan = mountain.maxElevation - mountain.minElevation
        XCTAssertLessThan(plainSpan, 5.0)
        XCTAssertGreaterThan(mountainSpan, 1100.0)
    }

    func testFetchCachesForThirtyDaysAndRefetchesAfterExpiry() async throws {
        let suiteName = "zs.test.demGrid.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { store.removePersistentDomain(forName: suiteName) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DEMMockURLProtocol.self]
        let session = URLSession(configuration: config)
        let service = ElevationGridService(session: session, defaults: store)

        let values = (0..<81).map { Double(50 + $0 * 5) }
        let payload = try JSONSerialization.data(withJSONObject: ["elevation": values])

        DEMMockURLProtocol.configure { request in
            guard let reqURL = request.url,
                  let response = HTTPURLResponse(url: reqURL,
                                                 statusCode: 200,
                                                 httpVersion: nil,
                                                 headerFields: nil) else {
                throw URLError(.badServerResponse)
            }
            return (response, payload)
        }

        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        let firstGrid = try await service.fetch(latitude: 22.54, longitude: 114.05, now: t0)
        XCTAssertEqual(firstGrid.elevations.count, 81)
        XCTAssertEqual(DEMMockURLProtocol.requestCount, 1)

        // 29 天内命中缓存，不发网
        let withinTTL = t0.addingTimeInterval(29 * 24 * 3600)
        let cachedGrid = try await service.fetch(latitude: 22.54, longitude: 114.05, now: withinTTL)
        XCTAssertEqual(cachedGrid, firstGrid)
        XCTAssertEqual(DEMMockURLProtocol.requestCount, 1)

        // 超过 30 天过期，重新发网
        let expired = t0.addingTimeInterval(31 * 24 * 3600)
        let refreshedGrid = try await service.fetch(latitude: 22.54, longitude: 114.05, now: expired)
        XCTAssertEqual(refreshedGrid.sampledAt, expired)
        XCTAssertEqual(DEMMockURLProtocol.requestCount, 2)
        let adjacent = try await service.fetch(latitude: 22.542, longitude: 114.05, now: expired)
        XCTAssertEqual(adjacent.centerLatitude, 22.542, accuracy: 0.000001)
        XCTAssertEqual(DEMMockURLProtocol.requestCount, 3)
        let wider = try await service.fetch(latitude: 22.542, longitude: 114.05, spanKilometers: 22, now: expired)
        XCTAssertEqual(wider.spanKilometers, 22)
        XCTAssertEqual(DEMMockURLProtocol.requestCount, 4)
    }

    func testBuildMeshProducesValidGeometryNormalsAndReliefAmplitude() {
        let plainGrid = ElevationGridService.fallbackGrid(latitude: 31.2, longitude: 121.5, elevation: 5, relief: 0, bearing: 0)
        let mountainGrid = ElevationGridService.fallbackGrid(latitude: 27.9, longitude: 86.9, elevation: 2200, relief: 1200, bearing: 45)

        let plainMesh = DEMTerrainMeshBuilder.buildMesh(from: plainGrid, resolution: 33)
        let mountainMesh = DEMTerrainMeshBuilder.buildMesh(from: mountainGrid, resolution: 33)

        XCTAssertEqual(mountainMesh.positions.count, 1089)
        XCTAssertEqual(mountainMesh.normals.count, 1089)
        XCTAssertEqual(mountainMesh.indices.count, 6144)

        for index in 0..<mountainMesh.positions.count {
            let pos = mountainMesh.positions[index]
            let nrm = mountainMesh.normals[index]
            XCTAssertTrue(pos.x.isFinite && pos.y.isFinite && pos.z.isFinite)
            XCTAssertTrue(nrm.x.isFinite && nrm.y.isFinite && nrm.z.isFinite)
            XCTAssertGreaterThan(nrm.y, 0)
            XCTAssertEqual(simd_length(nrm), 1.0, accuracy: 1e-4)
        }

        let plainMaxY = plainMesh.positions.map(\.y).max() ?? 0
        let mountainMaxY = mountainMesh.positions.map(\.y).max() ?? 0
        XCTAssertGreaterThan(mountainMaxY, plainMaxY * 5.0)
    }

    func testLightDirectionSwitchesBetweenSunAndMoon() {
        let dayLight = DEMTerrainMeshBuilder.lightDirection(
            solarAltitudeDegrees: 38,
            solarAzimuthDegrees: 150,
            moonAltitudeDegrees: 22,
            moonAzimuthDegrees: 240
        )
        XCTAssertFalse(dayLight.isMoonlight)
        XCTAssertEqual(simd_length(dayLight.direction), 1.0, accuracy: 1e-5)

        let nightLight = DEMTerrainMeshBuilder.lightDirection(
            solarAltitudeDegrees: -18,
            solarAzimuthDegrees: 300,
            moonAltitudeDegrees: 42,
            moonAzimuthDegrees: 210
        )
        XCTAssertTrue(nightLight.isMoonlight)
        XCTAssertEqual(simd_length(nightLight.direction), 1.0, accuracy: 1e-5)
    }

    func testCameraHandlesNormalAndInvalidInputs() {
        let normalCam = DEMTerrainMeshBuilder.camera(relief: 600, elevation: 300, bearing: 90, roll: 0.2, pitch: -0.1)
        XCTAssertNotEqual(normalCam.eye, normalCam.target)
        XCTAssertTrue(normalCam.eye.x.isFinite && normalCam.eye.y.isFinite && normalCam.eye.z.isFinite)

        let fallbackCam = DEMTerrainMeshBuilder.camera(relief: .nan, elevation: .infinity, bearing: .nan, roll: 5, pitch: -5)
        XCTAssertTrue(fallbackCam.eye.x.isFinite && fallbackCam.eye.y.isFinite && fallbackCam.eye.z.isFinite)
        XCTAssertNotEqual(fallbackCam.eye, fallbackCam.target)
    }

    func testCameraSupportsInteractiveYawAndPitchOffsets() {
        let baseCam = DEMTerrainMeshBuilder.camera(relief: 600, elevation: 300, bearing: 0, roll: 0, pitch: 0)
        let rotatedCam = DEMTerrainMeshBuilder.camera(relief: 600, elevation: 300, bearing: 0, roll: 0, pitch: 0,
                                                      yawOffsetDegrees: 90, pitchOffsetDegrees: 0)
        let tiltedDown = DEMTerrainMeshBuilder.camera(relief: 600, elevation: 300, bearing: 0, roll: 0, pitch: 0,
                                                      yawOffsetDegrees: 0, pitchOffsetDegrees: -30)
        let tiltedUp = DEMTerrainMeshBuilder.camera(relief: 600, elevation: 300, bearing: 0, roll: 0, pitch: 0,
                                                    yawOffsetDegrees: 0, pitchOffsetDegrees: 30)

        XCTAssertGreaterThan(abs(rotatedCam.eye.x - baseCam.eye.x), 0.5)
        XCTAssertGreaterThan(tiltedDown.eye.y, tiltedUp.eye.y)
        XCTAssertTrue(tiltedUp.eye.y.isFinite && tiltedDown.eye.y.isFinite)
    }
}
