//
//  WeatherViewModelConfigurationRefreshTests.swift
//  ZhishengWeatherTests
//
//  凭据/首选源变更的即时重取：清健康门闩、在途刷新不丢、不重定位，
//  以及切城竞态下旧失败不得回滚新选中城市。
//

import XCTest
@testable import ZhishengWeather

private actor ScriptedWeather: WeatherProviding {
    struct Coordinate: Equatable {
        let latitude: Double
        let longitude: Double
    }

    private var callCount = 0
    private var coordinates: [Coordinate] = []
    private let firstDelayNanos: UInt64
    private let failingLatitude: Double?
    private let failingDelayNanos: UInt64

    init(firstDelayNanos: UInt64 = 0,
         failingLatitude: Double? = nil,
         failingDelayNanos: UInt64 = 0) {
        self.firstDelayNanos = firstDelayNanos
        self.failingLatitude = failingLatitude
        self.failingDelayNanos = failingDelayNanos
    }

    func calls() -> Int { callCount }

    func recordedCoordinates() -> [Coordinate] { coordinates }

    func fetch(latitude: Double, longitude: Double) async throws -> WeatherSnapshot {
        callCount += 1
        let currentCall = callCount
        coordinates.append(Coordinate(latitude: latitude, longitude: longitude))
        if currentCall == 1, firstDelayNanos > 0 {
            try? await Task.sleep(nanoseconds: firstDelayNanos)
        }
        if let failingLatitude, abs(latitude - failingLatitude) < 0.05 {
            if failingDelayNanos > 0 {
                try? await Task.sleep(nanoseconds: failingDelayNanos)
            }
            throw WeatherError.network("stub slow failure")
        }
        let temperature = 20.0 + Double(currentCall)
        return WeatherSnapshot(location: LocationInfo(name: "测试城市",
                                                      latitude: latitude,
                                                      longitude: longitude,
                                                      isFallback: false),
                               temperature: temperature,
                               apparentTemperature: temperature,
                               weatherCode: 1,
                               windSpeed: 2,
                               windDirection: 90,
                               humidity: 50,
                               isDay: true,
                               hourly: [],
                               dailyHigh: temperature + 2,
                               dailyLow: temperature - 2,
                               daily: nil,
                               fetchedAt: Date())
    }
}

private struct FailingAirStub: AirQualityProviding {
    func fetch(latitude: Double, longitude: Double) async throws -> AirQuality {
        throw WeatherError.badStatus(503)
    }
}

private struct FailingEnsembleStub: EnsembleProviding {
    func fetch(latitude: Double, longitude: Double) async throws -> EnsembleForecast {
        throw WeatherError.badStatus(503)
    }
}

@MainActor
final class WeatherViewModelConfigurationRefreshTests: XCTestCase {

    private var storeSuite = ""
    private var credentialSuite = ""
    private var healthSuite = ""
    private var storeDefaults: UserDefaults?
    private var credentialDefaults: UserDefaults?
    private var healthDefaults: UserDefaults?

    override func setUpWithError() throws {
        let sName = "zs.test.vmcfg.store.\(UUID().uuidString)"
        let cName = "zs.test.vmcfg.cred.\(UUID().uuidString)"
        let hName = "zs.test.vmcfg.health.\(UUID().uuidString)"
        storeSuite = sName
        credentialSuite = cName
        healthSuite = hName
        storeDefaults = try XCTUnwrap(UserDefaults(suiteName: sName))
        credentialDefaults = try XCTUnwrap(UserDefaults(suiteName: cName))
        healthDefaults = try XCTUnwrap(UserDefaults(suiteName: hName))
    }

    override func tearDown() {
        for (name, defaults) in [(storeSuite, storeDefaults),
                                 (credentialSuite, credentialDefaults),
                                 (healthSuite, healthDefaults)] {
            if let defaults, !name.isEmpty {
                defaults.removePersistentDomain(forName: name)
            }
        }
        storeDefaults = nil
        credentialDefaults = nil
        healthDefaults = nil
        storeSuite = ""
        credentialSuite = ""
        healthSuite = ""
        super.tearDown()
    }

    private func makeHealth() throws -> SourceHealthTracker {
        let healthDefaults = try XCTUnwrap(healthDefaults)
        return SourceHealthTracker(ledger: SourceHealthLedger(defaults: healthDefaults),
                                   preferences: SourcePreferences(defaults: healthDefaults))
    }

    private func makeVM(service: any WeatherProviding,
                        selected: City? = nil,
                        health: SourceHealthTracker? = nil) async throws -> WeatherViewModel {
        return try makeVMAndStore(service: service, selected: selected, health: health).0
    }

    private func makeVMAndStore(service: any WeatherProviding,
                                selected: City? = nil,
                                health: SourceHealthTracker? = nil) throws
        -> (WeatherViewModel, AppGroupStore) {
        let storeDefaults = try XCTUnwrap(storeDefaults)
        let credentialDefaults = try XCTUnwrap(credentialDefaults)
        let store = AppGroupStore(defaults: storeDefaults)
        let beijing = City.beijingDefault
        let second = City(name: "杭州市", latitude: 30.25, longitude: 120.17,
                          isCurrentLocation: false)
        let third = City(name: "成都市", latitude: 30.57, longitude: 104.06,
                         isCurrentLocation: false)
        try store.saveCities([beijing, second, third])
        try store.saveSelectedCityID((selected ?? beijing).id)
        let resolvedHealth: SourceHealthTracker
        if let health {
            resolvedHealth = health
        } else {
            resolvedHealth = try makeHealth()
        }
        let vm = WeatherViewModel(service: service,
                                  store: store,
                                  airService: FailingAirStub(),
                                  ensembleService: FailingEnsembleStub(),
                                  alarmService: OfflineNmcAlarmStub(),
                                  credentialStore: SourceCredentialStore(defaults: credentialDefaults),
                                  healthTracker: resolvedHealth)
        return (vm, store)
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool,
                           timeout: TimeInterval = 2) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func waitForCalls(_ stub: ScriptedWeather,
                              atLeast count: Int,
                              timeout: TimeInterval = 2) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await stub.calls() >= count { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await stub.calls() >= count
    }

    func testConfigurationRefreshClearsDomesticExclusionsAndUsesSelectedCity() async throws {
        let hangzhou = City(name: "杭州市", latitude: 30.25, longitude: 120.17,
                            isCurrentLocation: false)
        let stub = ScriptedWeather()
        let health = try makeHealth()
        let vm = try await makeVM(service: stub, selected: hangzhou, health: health)
        let now = Date()
        _ = await health.recordHTTPStatus(.caiyun, status: 401, at: now)
        _ = await health.recordHTTPStatus(.qWeather, status: 429, at: now)
        let beforeCaiyun = await health.exclusionReason(for: .caiyun, now: now.addingTimeInterval(1))
        XCTAssertEqual(beforeCaiyun, .auth)

        await vm.refreshForConfigurationChange()

        let afterCaiyun = await health.exclusionReason(for: .caiyun, now: now.addingTimeInterval(1))
        let afterQWeather = await health.exclusionReason(for: .qWeather, now: now.addingTimeInterval(1))
        XCTAssertNil(afterCaiyun)
        XCTAssertNil(afterQWeather)
        let coordinates = await stub.recordedCoordinates()
        XCTAssertEqual(coordinates.count, 1)
        XCTAssertEqual(coordinates.first?.latitude ?? 0, 30.25, accuracy: 1e-6)
        guard case .loaded(let snapshot) = vm.state else {
            return XCTFail("配置刷新后应处于 loaded，实际 \(vm.state)")
        }
        XCTAssertEqual(snapshot.temperature, 21)
    }

    func testConfigurationRefreshDuringInFlightIsQueuedNotDropped() async throws {
        let stub = ScriptedWeather(firstDelayNanos: 250_000_000)
        let vm = try await makeVM(service: stub)

        let first = Task { await vm.refreshForConfigurationChange() }
        let started = await waitForCalls(stub, atLeast: 1)
        XCTAssertTrue(started)

        await vm.refreshForConfigurationChange()
        await first.value

        let totalCalls = await stub.calls()
        XCTAssertEqual(totalCalls, 2, "在途刷新期间的新配置刷新必须排队补跑")
        guard case .loaded(let snapshot) = vm.state else {
            return XCTFail("第二次刷新应落到 loaded，实际 \(vm.state)")
        }
        XCTAssertEqual(snapshot.temperature, 22)
    }

    func testStaleCityFailureDoesNotRollbackNewerSelection() async throws {
        let hangzhou = City(name: "杭州市", latitude: 30.25, longitude: 120.17,
                            isCurrentLocation: false)
        let chengdu = City(name: "成都市", latitude: 30.57, longitude: 104.06,
                           isCurrentLocation: false)
        let stub = ScriptedWeather(failingLatitude: 30.25,
                                   failingDelayNanos: 250_000_000)
        let vm = try await makeVM(service: stub)

        let slow = Task { await vm.select(hangzhou.id) }
        let selectedSlow = await waitUntil { vm.directory.selectedID == hangzhou.id }
        XCTAssertTrue(selectedSlow)

        await vm.select(chengdu.id)
        await slow.value

        XCTAssertEqual(vm.directory.selectedID, chengdu.id,
                       "迟到的旧城失败不得把当前选中城市回滚")
        guard case .loaded(let snapshot) = vm.state else {
            return XCTFail("较新的成都成功结果应保留，实际 \(vm.state)")
        }
        XCTAssertEqual(snapshot.temperature, 22)
    }

    func testStaleCityCompletionDoesNotOverwriteSharedPayloadOrBundle() async throws {
        let hangzhou = City(name: "杭州市", latitude: 30.25, longitude: 120.17,
                            isCurrentLocation: false)
        let chengdu = City(name: "成都市", latitude: 30.57, longitude: 104.06,
                           isCurrentLocation: false)
        let stub = ScriptedWeather(firstDelayNanos: 250_000_000)
        let (vm, store) = try makeVMAndStore(service: stub, selected: hangzhou)

        let slow = Task { await vm.refreshForConfigurationChange() }
        let started = await waitForCalls(stub, atLeast: 1)
        XCTAssertTrue(started)

        await vm.select(chengdu.id)
        await slow.value

        XCTAssertEqual(vm.directory.selectedID, chengdu.id)
        XCTAssertEqual(vm.resolvedBundle?.snapshot.temperature, 22,
                       "旧城迟到结果不得覆盖当前 resolvedBundle")
        XCTAssertEqual(store.loadSnapshot()?.temperature, 22,
                       "旧城迟到结果不得覆盖 App Group 共享载荷")
        guard case .loaded(let snapshot) = vm.state else {
            return XCTFail("成都结果应保持 loaded，实际 \(vm.state)")
        }
        XCTAssertEqual(snapshot.temperature, 22)
    }
}
