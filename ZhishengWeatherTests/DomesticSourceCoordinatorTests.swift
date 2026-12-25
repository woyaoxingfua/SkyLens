//
//  DomesticSourceCoordinatorTests.swift
//  ZhishengWeatherTests
//
//  国内源取数前健康门闩与凭据更新后的恢复路径。
//

import XCTest
@testable import ZhishengWeather

private actor SpyQWeatherProviding: QWeatherProviding {
    private var currentCallCount = 0
    private var cardCallCount = 0

    func calls() -> Int { currentCallCount }
    func cardCalls() -> Int { cardCallCount }

    func fetchDaily(latitude: Double,
                    longitude: Double,
                    days: Int) async throws -> QWeatherDailyForecast {
        cardCallCount += 1
        return QWeatherDailyForecast(attributions: [], tag: nil, days: [])
    }

    func fetchHourly(latitude: Double,
                     longitude: Double,
                     hours: Int) async throws -> QWeatherHourlyForecast {
        cardCallCount += 1
        return QWeatherHourlyForecast(attributions: [], tag: nil, hours: [])
    }

    func fetchCityLookup(latitude: Double,
                         longitude: Double,
                         number: Int) async throws -> QWeatherResolvedPlaces {
        throw WeatherError.dataMissing("stub lookup")
    }

    func fetchCurrent(latitude: Double,
                      longitude: Double) async throws -> QWeatherCurrent {
        currentCallCount += 1
        return QWeatherCurrent(temperature: 21,
                               apparentTemperature: 20,
                               humidityFraction: 0.55,
                               windSpeed: 2.5,
                               windDirection: 90,
                               visibilityMeters: 10_000,
                               pressureHPa: 1012,
                               weatherCode: 1,
                               cloudCoverFraction: 0.25,
                               uvIndex: 3,
                               precipitationMM: 0,
                               isDay: true)
    }
}

/// 实况成功但逐日子端点限流的和风桩：验证错误不再被 `try?` 吞掉。
private actor SubrequestFailingQWeather: QWeatherProviding {
    func fetchDaily(latitude: Double,
                    longitude: Double,
                    days: Int) async throws -> QWeatherDailyForecast {
        throw WeatherError.badStatus(429)
    }

    func fetchHourly(latitude: Double,
                     longitude: Double,
                     hours: Int) async throws -> QWeatherHourlyForecast {
        throw WeatherError.badStatus(401)
    }

    func fetchCityLookup(latitude: Double,
                         longitude: Double,
                         number: Int) async throws -> QWeatherResolvedPlaces {
        throw WeatherError.dataMissing("stub lookup")
    }

    func fetchCurrent(latitude: Double,
                      longitude: Double) async throws -> QWeatherCurrent {
        QWeatherCurrent(temperature: 20,
                        apparentTemperature: 20,
                        humidityFraction: 0.5,
                        windSpeed: 2,
                        windDirection: 90,
                        visibilityMeters: 10_000,
                        pressureHPa: 1010,
                        weatherCode: 1,
                        cloudCoverFraction: 0.2,
                        uvIndex: 3,
                        precipitationMM: 0,
                        isDay: true)
    }
}

@MainActor
final class DomesticSourceCoordinatorTests: XCTestCase {

    private var credentialSuite = ""
    private var trackerSuite = ""
    private var credentialDefaults: UserDefaults?
    private var trackerDefaults: UserDefaults?

    override func setUpWithError() throws {
        let cName = "zs.test.domestic.cred.\(UUID().uuidString)"
        let tName = "zs.test.domestic.tracker.\(UUID().uuidString)"
        credentialSuite = cName
        trackerSuite = tName
        credentialDefaults = try XCTUnwrap(UserDefaults(suiteName: cName))
        trackerDefaults = try XCTUnwrap(UserDefaults(suiteName: tName))
    }

    override func tearDown() {
        if let credentialDefaults, !credentialSuite.isEmpty {
            credentialDefaults.removePersistentDomain(forName: credentialSuite)
        }
        if let trackerDefaults, !trackerSuite.isEmpty {
            trackerDefaults.removePersistentDomain(forName: trackerSuite)
        }
        credentialDefaults = nil
        trackerDefaults = nil
        credentialSuite = ""
        trackerSuite = ""
        super.tearDown()
    }

    private func makeConfiguredStore() throws -> SourceCredentialStore {
        let defaults = try XCTUnwrap(credentialDefaults)
        let store = SourceCredentialStore(defaults: defaults)
        store.save(SourceCredentialFields(apiHost: "example.re.qweatherapi.com",
                                          projectID: "project",
                                          credentialID: "credential",
                                          privateKeyPEM: "stub-key"))
        return store
    }

    private func makeTracker() throws -> SourceHealthTracker {
        let defaults = try XCTUnwrap(trackerDefaults)
        return SourceHealthTracker(ledger: SourceHealthLedger(defaults: defaults),
                                   preferences: SourcePreferences(defaults: defaults))
    }

    func testExcludedQWeatherIsSkippedBeforeNetworkAndResumesAfterReset() async throws {
        let store = try makeConfiguredStore()
        let tracker = try makeTracker()
        let spy = SpyQWeatherProviding()
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        _ = await tracker.recordHTTPStatus(.qWeather, status: 429, at: now)

        let coordinator = DomesticSourceCoordinator(store: store,
                                                    qWeather: spy,
                                                    health: tracker)
        let skipped = await coordinator.fetchResults(region: .china,
                                                     latitude: 22.54,
                                                     longitude: 113.95,
                                                     now: now.addingTimeInterval(10),
                                                     timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current)
        let callsWhileCooling = await spy.calls()
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(callsWhileCooling, 0, "冷却中的源必须在发请求前跳过")

        await tracker.resetRuntimeExclusion(.qWeather)
        let resumed = await coordinator.fetchResults(region: .china,
                                                     latitude: 22.54,
                                                     longitude: 113.95,
                                                     now: now.addingTimeInterval(20),
                                                     timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current)
        let callsAfterReset = await spy.calls()
        XCTAssertEqual(callsAfterReset, 1)
        guard let qWeatherResult = resumed.first(where: { $0.sourceID == .qWeather }),
              case .success(let data) = qWeatherResult else {
            return XCTFail("重置后应重新尝试和风源，实际 \(resumed)")
        }
        XCTAssertEqual(data.sourceID, .qWeather)
        XCTAssertEqual(data.realtime?.temperature, 21)
    }

    func testResetRuntimeExclusionClearsAuthAndFailureCounter() async throws {
        let tracker = try makeTracker()
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        _ = await tracker.recordHTTPStatus(.qWeather, status: 401, at: now)
        let authBefore = await tracker.exclusionReason(for: .qWeather, now: now)
        XCTAssertEqual(authBefore, .auth)

        await tracker.resetRuntimeExclusion(.qWeather)
        let authAfter = await tracker.exclusionReason(for: .qWeather, now: now)
        XCTAssertNil(authAfter)

        _ = await tracker.recordFetchFailure(.qWeather, at: now)
        _ = await tracker.recordFetchFailure(.qWeather, at: now)
        await tracker.resetRuntimeExclusion(.qWeather)
        let third = await tracker.recordFetchFailure(.qWeather, at: now)
        XCTAssertNil(third, "重置后连续失败计数应重新从 0 开始")
    }

    func testQWeatherCardSkipsExcludedSourceAndResumesAfterReset() async throws {
        let tracker = try makeTracker()
        let spy = SpyQWeatherProviding()
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        _ = await tracker.recordHTTPStatus(.qWeather, status: 401, at: now)
        let model = QWeatherCardModel(service: spy, health: tracker)

        await model.load(latitude: 22.54, longitude: 113.95, now: now)
        let skippedCalls = await spy.cardCalls()
        XCTAssertEqual(skippedCalls, 0, "被摘除的和风源不应继续发请求")
        XCTAssertEqual(model.state,
                       .unavailable("和风天气暂不可用：\(ExclusionReason.auth.displayText)"))

        await tracker.resetRuntimeExclusion(.qWeather)
        await model.load(latitude: 22.54, longitude: 113.95,
                         now: now.addingTimeInterval(1))
        let resumedCalls = await spy.cardCalls()
        XCTAssertEqual(resumedCalls, 2, "重置后逐日/逐时应重新尝试")
    }

    func testQWeatherCardMissingCredentialsDoesNotTriggerCooldown() async throws {
        let tracker = try makeTracker()
        let spy = SpyQWeatherProviding()
        let model = QWeatherCardModel(service: spy, health: tracker)
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        for _ in 0..<3 {
            await model.load(latitude: 22.54, longitude: 113.95, now: now)
        }
        let reason = await tracker.exclusionReason(for: .qWeather,
                                                   now: now.addingTimeInterval(1))
        XCTAssertNil(reason, "未配置凭据的 dataMissing 不得被累计成连续失败并误冷却")
    }

    func testQWeatherOptionalSubrequestFailurePropagatesToRouterHealth() async throws {
        let store = try makeConfiguredStore()
        let tracker = try makeTracker()
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let coordinator = DomesticSourceCoordinator(store: store,
                                                    qWeather: SubrequestFailingQWeather(),
                                                    health: tracker)
        let results = await coordinator.fetchResults(region: .china,
                                                     latitude: 22.54,
                                                     longitude: 113.95,
                                                     now: now,
                                                     timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current)
        guard let result = results.first(where: { $0.sourceID == .qWeather }),
              case .failure(let id, let error) = result,
              case .badStatus(let status) = error else {
            return XCTFail("可选子端点 429/401 必须收敛为源失败，实际 \(results)")
        }
        XCTAssertEqual(id, .qWeather)
        XCTAssertTrue(status == 429 || status == 401)

        let openMeteo = WeatherSnapshot(location: .beijing,
                                        temperature: 20,
                                        apparentTemperature: 20,
                                        weatherCode: 1,
                                        windSpeed: 2,
                                        windDirection: 90,
                                        humidity: 50,
                                        isDay: true,
                                        hourly: [],
                                        dailyHigh: 25,
                                        dailyLow: 15,
                                        daily: nil,
                                        fetchedAt: now)
        let router = PrimarySourceRouter(health: tracker)
        let bundle = await router.route(openMeteo: openMeteo,
                                        region: .china,
                                        results: [result],
                                        preferredOrder: [.qWeather],
                                        now: now,
                                        timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current)
        XCTAssertEqual(bundle.primarySourceID, .openMeteoForecast)
        XCTAssertTrue(bundle.degradedSources.contains(.qWeather))
        let reason = await tracker.exclusionReason(for: .qWeather,
                                                   now: now.addingTimeInterval(1))
        XCTAssertEqual(reason, .rateLimit(until: now.addingTimeInterval(600)))
    }
}
