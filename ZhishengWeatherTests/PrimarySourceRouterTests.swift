//
//  PrimarySourceRouterTests.swift
//  ZhishengWeatherTests
//

import XCTest
@testable import ZhishengWeather

final class PrimarySourceRouterTests: XCTestCase {

    private let timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    // MARK: - Helpers

    private func openSnapshot() -> WeatherSnapshot {
        let start = Calendar(identifier: .gregorian).startOfDay(for: now)
        let hourly = (0..<24).map { offset in
            HourlyPoint(time: now.addingTimeInterval(Double(offset) * 3600),
                        temperature: 20 + Double(offset) * 0.1,
                        weatherCode: 3,
                        precipitationProbability: 15)
        }
        let daily = (0..<15).map { offset in
            DailyForecast(date: start.addingTimeInterval(Double(offset) * 86_400),
                          weatherCode: 3,
                          tempMax: 25 + Double(offset),
                          tempMin: 15 + Double(offset),
                          precipitationProbability: 10)
        }
        let minutely = (0..<8).map { index in
            MinutelyPrecipitationPoint(time: now.addingTimeInterval(Double(index) * 900),
                                       precipitation: 0,
                                       probability: 10)
        }
        return WeatherSnapshot(location: LocationInfo(name: "深圳市", latitude: 22.54, longitude: 113.95, isFallback: false),
                               temperature: 20,
                               apparentTemperature: 19,
                               weatherCode: 3,
                               windSpeed: 5,
                               windDirection: 90,
                               humidity: 70,
                               isDay: true,
                               hourly: hourly,
                               dailyHigh: 25,
                               dailyLow: 15,
                               daily: daily,
                               visibility: 8000,
                               fetchedAt: now,
                               minutely15: minutely)
    }

    private func caiyunFeed() -> DomesticWeatherData {
        let start = Calendar(identifier: .gregorian).startOfDay(for: now)
        let hourly = (0..<72).map { offset in
            HourlyPoint(time: now.addingTimeInterval(Double(offset) * 3600),
                        temperature: 26,
                        weatherCode: 0)
        }
        let daily = (0..<7).map { offset in
            DailyForecast(date: start.addingTimeInterval(Double(offset) * 86_400),
                          weatherCode: 0,
                          tempMax: 30,
                          tempMin: 22,
                          precipitationProbability: 5)
        }
        let minutely = (0..<8).map { index in
            MinutelyPrecipitationPoint(time: now.addingTimeInterval(Double(index) * 900),
                                       precipitation: 0.4,
                                       probability: 85)
        }
        return DomesticWeatherData(sourceID: .caiyun,
                                   realtime: DomesticRealtime(temperature: 26.5,
                                                              apparentTemperature: 27,
                                                              weatherCode: 0,
                                                              humidity: 55,
                                                              windSpeed: 3,
                                                              windDirection: 180,
                                                              visibility: 12000,
                                                              pressureMSL: 1008,
                                                              aqi: 42,
                                                              isDay: true,
                                                              precipitation: 0,
                                                              uvIndex: 6,
                                                              cloudCover: 12),
                                   minutely: minutely,
                                   hourly: hourly,
                                   daily: daily,
                                   warnings: nil,
                                   attributions: ["彩云天气"],
                                   fetchedAt: now)
    }

    private func qWeatherFeed() -> DomesticWeatherData {
        DomesticWeatherData(sourceID: .qWeather,
                            realtime: DomesticRealtime(temperature: 24,
                                                       apparentTemperature: 24,
                                                       weatherCode: 2,
                                                       humidity: 62,
                                                       windSpeed: 4,
                                                       windDirection: 45,
                                                       visibility: nil,
                                                       pressureMSL: 1010,
                                                       aqi: nil,
                                                       isDay: true,
                                                       precipitation: nil,
                                                       uvIndex: nil,
                                                       cloudCover: 40),
                            minutely: nil,
                            hourly: nil,
                            daily: nil,
                            warnings: nil,
                            attributions: [],
                            fetchedAt: now)
    }

    private func makeTracker() throws -> (SourceHealthTracker, String) {
        let suite = "zs.test.router.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let tracker = SourceHealthTracker(policy: .default,
                                          ledger: SourceHealthLedger(defaults: defaults),
                                          preferences: SourcePreferences(defaults: defaults))
        return (tracker, suite)
    }

    // MARK: - 国内分片融合

    func testChinaDomesticFusionUsesCaiyunForRealtimeMinutelyHourlyAndDailyTailOpenMeteo() {
        let open = openSnapshot()
        let caiyun = caiyunFeed()
        let bundle = PrimarySourceRouter.fuse(openMeteo: open,
                                              region: .china,
                                              feeds: [caiyun],
                                              preferredOrder: [.caiyun, .qWeather],
                                              now: now,
                                              timeZone: timeZone)
        XCTAssertEqual(bundle.primarySourceID, .caiyun)
        XCTAssertEqual(bundle.domesticSourceID, .caiyun)
        XCTAssertEqual(bundle.snapshot.temperature, 26.5)
        XCTAssertEqual(bundle.snapshot.weatherCode, 0)
        XCTAssertEqual(bundle.snapshot.humidity, 55)
        XCTAssertEqual(bundle.snapshot.visibility, 12000)
        XCTAssertEqual(bundle.fieldSources[.temperature], .caiyun)
        XCTAssertEqual(bundle.fieldSources[.humidity], .caiyun)
        XCTAssertEqual(bundle.fieldSources[.visibility], .caiyun)
        XCTAssertEqual(bundle.aqiSource, .caiyun)
        XCTAssertEqual(bundle.aqiValue, 42)
        XCTAssertEqual(bundle.snapshot.minutely15?.first?.probability, 85)
        XCTAssertEqual(bundle.snapshot.hourly.count, 72)
        XCTAssertEqual(bundle.snapshot.daily?.count, 15)
        XCTAssertEqual(bundle.snapshot.daily?.first?.tempMax, 30, "国内近期逐日为主")
        XCTAssertEqual(bundle.snapshot.daily?.last?.tempMax, 39, "第 8–15 天由 Open-Meteo 顺延补全")
        XCTAssertEqual(bundle.snapshot.dailyHigh, 30)
        XCTAssertTrue(bundle.usedSources.contains(.caiyun))
        XCTAssertTrue(bundle.usedSources.contains(.openMeteoForecast))
        XCTAssertTrue(bundle.segments.contains { $0.sourceID == .caiyun && $0.capability == "minutelyPrecipitation" })
        XCTAssertTrue(bundle.segments.contains { $0.sourceID == .openMeteoForecast && $0.id == "daily-tail" })
    }

    func testOverseasAndUnknownNeverUseDomesticPrimary() {
        for region in [WeatherRegion.overseas, .unknown] {
            let bundle = PrimarySourceRouter.fuse(openMeteo: openSnapshot(),
                                                  region: region,
                                                  feeds: [caiyunFeed()],
                                                  preferredOrder: [.caiyun, .qWeather],
                                                  now: now,
                                                  timeZone: timeZone)
            XCTAssertEqual(bundle.primarySourceID, .openMeteoForecast)
            XCTAssertNil(bundle.domesticSourceID)
            XCTAssertEqual(bundle.snapshot.temperature, 20)
            XCTAssertEqual(bundle.fieldSources[.temperature], .openMeteoForecast)
            XCTAssertFalse(bundle.isDomesticFusionActive)
        }
    }

    func testFieldLevelFallbackUsesSecondDomesticThenOpenMeteo() {
        let bundle = PrimarySourceRouter.fuse(openMeteo: openSnapshot(),
                                              region: .china,
                                              feeds: [caiyunFeed(), qWeatherFeed()],
                                              preferredOrder: [.caiyun, .qWeather],
                                              now: now,
                                              timeZone: timeZone)
        XCTAssertEqual(bundle.snapshot.temperature, 26.5)
        XCTAssertEqual(bundle.fieldSources[.temperature], .caiyun)
        XCTAssertEqual(bundle.snapshot.humidity, 55)
        XCTAssertEqual(bundle.fieldSources[.humidity], .caiyun)

        // 彩云缺 visibility 时，下一国内源和风若有则用和风，否则 Open-Meteo。
        var qWeather = qWeatherFeed()
        var realtime = qWeather.realtime ?? DomesticRealtime()
        realtime.visibility = 10000
        realtime.humidity = 66
        qWeather.realtime = realtime
        var partial = caiyunFeed()
        var partialRealtime = partial.realtime ?? DomesticRealtime()
        partialRealtime.visibility = nil
        partialRealtime.humidity = nil
        partial.realtime = partialRealtime
        let fallback = PrimarySourceRouter.fuse(openMeteo: openSnapshot(),
                                                region: .china,
                                                feeds: [partial, qWeather],
                                                preferredOrder: [.caiyun, .qWeather],
                                                now: now,
                                                timeZone: timeZone)
        XCTAssertEqual(fallback.fieldSources[.visibility], .qWeather)
        XCTAssertEqual(fallback.fieldSources[.humidity], .qWeather)
        XCTAssertEqual(fallback.snapshot.visibility, 10000)
    }

    func testDefaultPriorityIsCaiyunThenQWeatherThenOpenMeteo() {
        XCTAssertEqual(PrimarySourceRouter.preferredOrder(preference: .automatic,
                                                          caiyunConfigured: true,
                                                          qWeatherConfigured: true),
                       [.caiyun, .qWeather])
        XCTAssertEqual(PrimarySourceRouter.preferredOrder(preference: .automatic,
                                                          caiyunConfigured: false,
                                                          qWeatherConfigured: true),
                       [.qWeather])
        XCTAssertEqual(PrimarySourceRouter.preferredOrder(preference: .automatic,
                                                          caiyunConfigured: false,
                                                          qWeatherConfigured: false),
                       [])
        XCTAssertEqual(PrimarySourceRouter.preferredOrder(preference: .qWeather,
                                                          caiyunConfigured: true,
                                                          qWeatherConfigured: true),
                       [.qWeather, .caiyun])
    }

    // MARK: - 401/403/429 与连续失败自动降级

    func testAuthFailureExcludesDomesticAndFallsBackToOpenMeteo() async throws {
        let (tracker, suite) = try makeTracker()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let router = PrimarySourceRouter(health: tracker)
        let first = await router.route(openMeteo: openSnapshot(),
                                       region: .china,
                                       results: [.failure(sourceID: .caiyun, error: .badStatus(401))],
                                       preferredOrder: [.caiyun, .qWeather],
                                       now: now,
                                       timeZone: timeZone)
        XCTAssertEqual(first.primarySourceID, .openMeteoForecast)
        XCTAssertEqual(first.snapshot.temperature, 20)
        XCTAssertTrue(first.degradedSources.contains(.caiyun))
        let reason = await tracker.exclusionReason(for: .caiyun, now: now.addingTimeInterval(1))
        XCTAssertEqual(reason, .auth)

        // 即使上游下次返回成功，会话摘除仍生效 → 自动回落 Open-Meteo。
        let second = await router.route(openMeteo: openSnapshot(),
                                        region: .china,
                                        results: [.success(caiyunFeed())],
                                        preferredOrder: [.caiyun, .qWeather],
                                        now: now.addingTimeInterval(2),
                                        timeZone: timeZone)
        XCTAssertEqual(second.primarySourceID, .openMeteoForecast)
        XCTAssertEqual(second.snapshot.temperature, 20)
        XCTAssertTrue(second.degradedSources.contains(.caiyun))
    }

    func testRateLimitCooldownFallsBackAndRecoversAfterCooldown() async throws {
        let (tracker, suite) = try makeTracker()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let router = PrimarySourceRouter(health: tracker)
        let failed = await router.route(openMeteo: openSnapshot(),
                                        region: .china,
                                        results: [.failure(sourceID: .caiyun, error: .badStatus(429))],
                                        preferredOrder: [.caiyun],
                                        now: now,
                                        timeZone: timeZone)
        XCTAssertEqual(failed.primarySourceID, .openMeteoForecast)
        let coolingDown = await tracker.isCoolingDown(.caiyun, now: now.addingTimeInterval(10))
        XCTAssertTrue(coolingDown)

        let during = await router.resolve(openMeteo: openSnapshot(),
                                          region: .china,
                                          feeds: [caiyunFeed()],
                                          preference: .automatic,
                                          caiyunConfigured: true,
                                          qWeatherConfigured: false,
                                          now: now.addingTimeInterval(10),
                                          timeZone: timeZone)
        XCTAssertEqual(during.primarySourceID, .openMeteoForecast)

        let after = await router.resolve(openMeteo: openSnapshot(),
                                         region: .china,
                                         feeds: [caiyunFeed()],
                                         preference: .automatic,
                                         caiyunConfigured: true,
                                         qWeatherConfigured: false,
                                         now: now.addingTimeInterval(ExclusionPolicy.default.rateLimitCooldown + 1),
                                         timeZone: timeZone)
        XCTAssertEqual(after.primarySourceID, .caiyun)
        XCTAssertEqual(after.snapshot.temperature, 26.5)
    }

    func testThreeConsecutiveNetworkFailuresTriggerCooldown() async throws {
        let (tracker, suite) = try makeTracker()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        _ = await tracker.recordFetchFailure(.caiyun, at: now)
        _ = await tracker.recordFetchFailure(.caiyun, at: now)
        let third = await tracker.recordFetchFailure(.caiyun, at: now)
        XCTAssertNotNil(third)
        let coolingDown = await tracker.isCoolingDown(.caiyun, now: now.addingTimeInterval(1))
        XCTAssertTrue(coolingDown)
    }

    func testQWeather401ExcludesUntilRuntimeReset() async throws {
        let (tracker, suite) = try makeTracker()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let router = PrimarySourceRouter(health: tracker)
        let failed = await router.route(openMeteo: openSnapshot(),
                                        region: .china,
                                        results: [.failure(sourceID: .qWeather, error: .badStatus(401))],
                                        preferredOrder: [.qWeather],
                                        now: now,
                                        timeZone: timeZone)
        XCTAssertEqual(failed.primarySourceID, .openMeteoForecast)
        let reason = await tracker.exclusionReason(for: .qWeather, now: now.addingTimeInterval(1))
        XCTAssertEqual(reason, .auth)

        let stillExcluded = await router.route(openMeteo: openSnapshot(),
                                               region: .china,
                                               results: [.success(qWeatherFeed())],
                                               preferredOrder: [.qWeather],
                                               now: now.addingTimeInterval(2),
                                               timeZone: timeZone)
        XCTAssertEqual(stillExcluded.primarySourceID, .openMeteoForecast)

        await tracker.resetRuntimeExclusion(.qWeather)
        let recovered = await router.route(openMeteo: openSnapshot(),
                                           region: .china,
                                           results: [.success(qWeatherFeed())],
                                           preferredOrder: [.qWeather],
                                           now: now.addingTimeInterval(3),
                                           timeZone: timeZone)
        XCTAssertEqual(recovered.primarySourceID, .qWeather)
    }

    func testCompleteDomesticForecastAvoidsGlobalRequest() async throws {
        let (tracker, suite) = try makeTracker()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let router = PrimarySourceRouter(health: tracker)
        let fixture = openSnapshot()
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        for id in [SourceID.qWeather, .caiyun] {
            var feed = id == .qWeather ? qWeatherFeed() : caiyunFeed()
            feed.hourly = fixture.hourly
            feed.daily = (0..<10).map { index in
                DailyForecast(date: local.startOfDay(for: now).addingTimeInterval(Double(index) * 86400),
                              weatherCode: 0, tempMax: 31, tempMin: 21)
            }
            let result = await router.primary(location: fixture.location, region: .china,
                                              results: [.success(feed)], preferredOrder: [id],
                                              now: now, timeZone: timeZone) {
                XCTFail("Complete domestic data should bypass the global forecast")
                return fixture
            }
            XCTAssertEqual(result.usedSources, [id])
            XCTAssertEqual(result.snapshot.daily?.count, 10)
            XCTAssertEqual(result.snapshot.temperature, feed.realtime?.temperature)
            XCTAssertEqual(result.fieldSources[.temperature], id)
            XCTAssertTrue(result.segments.allSatisfy { $0.sourceID == id })
        }
    }

    func testPartialWeatherFallsBackAndKeepsDomesticTemperature() async throws {
        let (tracker, suite) = try makeTracker()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let router = PrimarySourceRouter(health: tracker)
        let fixture = openSnapshot()
        let result = await router.primary(location: fixture.location, region: .china,
                                          results: [.success(qWeatherFeed())], preferredOrder: [.qWeather],
                                          now: now, timeZone: timeZone) { fixture }
        XCTAssertEqual(result.snapshot.temperature, 24)
        XCTAssertEqual(result.snapshot.hourly, fixture.hourly)
        XCTAssertTrue(result.usedSources.contains(.openMeteoForecast))
    }

    func testExplicitGlobalSourceExcludesConfiguredDomesticProviders() {
        XCTAssertEqual(PrimarySourceRouter.preferredOrder(preference: .openMeteo,
                                                          caiyunConfigured: true, qWeatherConfigured: true), [])
    }

    func testQWeatherCurrentMeasurementsAndMinutePrecisionUTC() throws {
        let raw = #"{"temperature":{"value":24.3,"unit":"°C"},"feelsLike":{"value":"25.0"},"condition":{"code":"103"},"humidity":0.63,"pressure":{"value":1003}}"#
        let dto = try JSONDecoder().decode(QWeatherCurrentDirectResponse.self, from: Data(raw.utf8))
        let current = try XCTUnwrap(QWeatherMapper.mapCurrent(dto))
        XCTAssertEqual(current.temperature, 24.3)
        XCTAssertEqual(current.apparentTemperature, 25)
        XCTAssertEqual(current.pressureHPa, 1003)
        XCTAssertEqual(current.humidityFraction, 0.63)
        XCTAssertEqual(current.weatherCode, 2)
        let date = try XCTUnwrap(CaiyunMapper.parseISODate("2026-10-08T15:00Z", fallbackOffset: 28800))
        XCTAssertEqual(date, ISO8601DateFormatter().date(from: "2026-10-08T15:00:00Z"))
    }
}
