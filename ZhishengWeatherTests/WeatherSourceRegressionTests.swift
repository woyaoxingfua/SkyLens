import XCTest
@testable import ZhishengWeather

@MainActor
final class WeatherSourceRegressionTests: XCTestCase {
    func testRealTimeValuesSurvivePrimaryRoute() throws {
        let raw = #"{"temperature":24,"feelsLike":25,"condition":{"code":103},"humidity":{"value":"63","unit":"%"},"wind":{"speed":{"value":18,"unit":"km/h"}},"windGust":{"value":36,"unit":"km/h"},"dewPoint":{"value":14.2,"unit":"°C"},"pressure":{"value":101325,"unit":"Pa"},"visibility":{"value":18570,"unit":"m"}}"#
        let dto = try JSONDecoder().decode(QWeatherCurrentDirectResponse.self, from: Data(raw.utf8))
        let current = try XCTUnwrap(QWeatherMapper.mapCurrent(dto))
        let fixture = WeatherFixture.snapshot
        let data = DomesticWeatherData(sourceID: .qWeather,
            realtime: DomesticSourceCoordinator.realtime(from: current),
            hourly: fixture.hourly, daily: fixture.daily, fetchedAt: fixture.fetchedAt)
        let bundle = try XCTUnwrap(PrimarySourceRouter.standalone(data, location: fixture.location,
                                      now: fixture.fetchedAt, timeZone: WeatherFixture.zone))
        let snapshot = bundle.snapshot
        XCTAssertEqual(snapshot.visibility, 18570)
        XCTAssertEqual(WeatherDetailFeedView.visibilityText(snapshot.visibility), "18.57 km")
        XCTAssertEqual(snapshot.humidity, 63)
        XCTAssertEqual(snapshot.windSpeed, 5)
        XCTAssertEqual(snapshot.windGusts, 10)
        XCTAssertEqual(snapshot.dewPoint, 14.2)
        XCTAssertEqual(snapshot.pressureMSL, 1013.25)
        for field in [WeatherFieldKey.dewPoint, .windGust, .humidity, .visibility] {
            XCTAssertEqual(bundle.fieldSources[field], .qWeather)
        }
    }

    func testWrappedAndPercentUnits() throws {
        let data = Data(#"{"now":{"temperature":10,"visibility":{"value":18.57,"unit":"km"},"relativeHumidity":{"value":1,"unit":"%"},"dewPoint":-3,"wind":{"gust":{"value":7.4,"unit":"m/s"}}}}"#.utf8)
        let dto = try JSONDecoder().decode(QWeatherCurrentEnvelopeResponse.self, from: data)
        let value = try XCTUnwrap(QWeatherMapper.mapCurrent(dto))
        XCTAssertEqual(value.humidityFraction, 0.01)
        XCTAssertEqual(value.visibilityMeters, 18570)
        XCTAssertEqual(value.windGusts, 7.4)
        XCTAssertEqual(value.dewPoint, -3)
    }

    func testVisibilityWithoutUnitAndMalformedValues() {
        XCTAssertEqual(QWeatherUnits.visibility(18570, nil), 18570)
        XCTAssertEqual(QWeatherUnits.visibility(200, "m"), 200)
        XCTAssertNil(QWeatherUnits.visibility(18570, "km"))
        XCTAssertNil(QWeatherUnits.visibility(-2, "m"))
        XCTAssertNil(QWeatherUnits.visibility(72, "unknown"))
        XCTAssertEqual(WeatherDetailFeedView.visibilityText(18_570_000), "--")
    }

    func testHourlyValuesAndUnits() throws {
        let data = Data(#"{"hours":[{"forecastTime":"2026-10-08T15:00Z","temperature":{"value":21},"windGust":{"value":18,"unit":"km/h"},"visibility":{"value":18570,"unit":"m"},"dewPoint":{"value":13},"humidity":0.66,"cloudCover":0.85}]}"#.utf8)
        let dto = try JSONDecoder().decode(QWeatherHourlyResponse.self, from: data)
        let points = DomesticSourceCoordinator.hourly(from: QWeatherMapper.mapHourly(dto),
            now: WeatherFixture.snapshot.fetchedAt, timeZone: WeatherFixture.zone)
        let hour = try XCTUnwrap(points?.first)
        XCTAssertEqual(hour.visibility, 18570)
        XCTAssertEqual(hour.humidity, 66)
        XCTAssertEqual(hour.dewPoint, 13)
        XCTAssertEqual(hour.cloudCover, 85)
        XCTAssertEqual(hour.windGusts, 5)
    }

    func testReferenceSupplementsOnlyMissingFields() throws {
        var primary = WeatherFixture.snapshot
        primary.visibility = 18570
        primary.humidity = 63
        let data = Data(#"{"current":{"temperature_2m":-2.7,"relative_humidity_2m":18,"dew_point_2m":-23.9,"wind_gusts_10m":7.40,"visibility":18860,"pressure_msl":null}}"#.utf8)
        let patch = try XCTUnwrap(ReferenceReadings.decode(data, now: primary.fetchedAt))
        let (result, labels) = ReferenceReadings.supplement(primary, from: patch)
        XCTAssertEqual(result.temperature, primary.temperature)
        XCTAssertEqual(result.humidity, 63)
        XCTAssertEqual(result.visibility, 18570)
        XCTAssertEqual(result.dewPoint, -23.9)
        XCTAssertEqual(result.windGusts, 7.4)
        XCTAssertEqual(labels, ["露点", "阵风"])
        XCTAssertNil(primary.windGusts)
        XCTAssertEqual(ReferenceReadings.supplement(primary, from: nil).0, primary)
    }

    func testReferenceHandlesZeroStaleAndPartialResponses() throws {
        let now = WeatherFixture.snapshot.fetchedAt
        let old = Data(#"{"current":{"time":1,"relative_humidity_2m":44}}"#.utf8)
        XCTAssertNil(try ReferenceReadings.decode(old, now: now))
        let bad = Data(#"{"current":{"visibility":-1,"relative_humidity_2m":150}}"#.utf8)
        XCTAssertNil(try ReferenceReadings.decode(bad, now: now))
        let valid = Data(#"{"current":{"wind_gusts_10m":0,"relative_humidity_2m":0}}"#.utf8)
        let patch = try XCTUnwrap(ReferenceReadings.decode(valid, now: now))
        XCTAssertEqual(patch.number(.humidity), 0)
        XCTAssertEqual(patch.number(.windGust), 0)
    }

    func testReferenceURLIsCurrentOnlyAndMetersPerSecond() throws {
        let request = ReferenceRequest(latitude: 39.9, longitude: 116.4, primary: .qWeather,
                                       fetchedAt: WeatherFixture.snapshot.fetchedAt, cityID: "fixture")
        let query = try XCTUnwrap(request.url?.query)
        XCTAssertTrue(query.contains("wind_speed_unit=ms"))
        XCTAssertTrue(query.contains("wind_gusts_10m"))
        XCTAssertFalse(query.contains("hourly"))
        XCTAssertFalse(query.contains("daily"))
    }

    func testForecastCardReuseIsScopedToCoordinateRevisionAndAge() {
        let snapshot = WeatherFixture.snapshot
        let cache = DomesticSourceCoordinator.CardForecast(latitude: 31, longitude: 121, revision: 4,
            fetchedAt: snapshot.fetchedAt, daily: QWeatherDailyForecast(attributions: [], tag: nil, days: []),
            hourly: QWeatherHourlyForecast(attributions: [], tag: nil, hours: []))
        XCTAssertTrue(cache.matches(latitude: 31, longitude: 121, revision: 4, now: snapshot.fetchedAt))
        XCTAssertFalse(cache.matches(latitude: 32, longitude: 121, revision: 4, now: snapshot.fetchedAt))
        XCTAssertFalse(cache.matches(latitude: 31, longitude: 121, revision: 5, now: snapshot.fetchedAt))
        XCTAssertFalse(cache.matches(latitude: 31, longitude: 121, revision: 4, now: snapshot.fetchedAt.addingTimeInterval(300)))
        let card = QWeatherCardModel()
        card.use(cache)
        XCTAssertEqual(card.state, .noData)
        XCTAssertEqual(card.hourlyState, .noData)
    }

    func testNightPrecipitationAndMaxGustAreIncluded() throws {
        let raw = try XCTUnwrap(WeatherFixture.forecastCard())
        let day = try XCTUnwrap(DomesticSourceCoordinator.daily(from: raw.daily, now: raw.fetchedAt,
                                                                 timeZone: WeatherFixture.zone)?.first)
        XCTAssertEqual(day.precipitationSum, 3.2)
        XCTAssertEqual(day.precipitationProbability, 74)
        XCTAssertEqual(day.windGustsMax, 12)
        XCTAssertEqual(raw.daily.days.first?.astro?.moonPhaseText, "满月")
        XCTAssertEqual(raw.hourly.hours.first?.precipitation?.intensity?.value, 0.5)
    }

    func testObservationRetainsTimeAndRates() throws {
        let bundle = try XCTUnwrap(WeatherFixture.sourceBundle())
        let observation = try XCTUnwrap(bundle.snapshot.qWeatherObservation)
        XCTAssertEqual(observation.validTime, "2026-06-01T08:00Z")
        XCTAssertEqual(observation.windScale, 2)
        XCTAssertEqual(observation.condition, "少云")
        XCTAssertEqual(observation.intensity?.value, 0)
        XCTAssertEqual(observation.precipitationType, "none")
        XCTAssertNil(bundle.snapshot.windGusts)
    }

    func testWeatherConditionAndLongRangeBounds() {
        XCTAssertEqual(QWeatherMapper.wmoCode(fromQWeatherCode: "302"), 95)
        XCTAssertEqual(QWeatherMapper.wmoCode(fromQWeatherCode: "304"), 99)
        XCTAssertEqual(QWeatherMapper.wmoCode(fromQWeatherCode: "402"), 75)
        XCTAssertTrue(QWeatherEndpoint.daysRange.contains(30))
        XCTAssertFalse(QWeatherEndpoint.daysRange.contains(31))
    }

    func testOpenMeteoExtraHourlyReadingsAndMissingRows() throws {
        let raw = #"{"timezone":"Asia/Shanghai","utc_offset_seconds":28800,"current":{"time":1798268400,"temperature_2m":-2.6,"relative_humidity_2m":18,"apparent_temperature":-8.1,"weather_code":0,"wind_speed_10m":3,"wind_direction_10m":298,"is_day":1},"hourly":{"time":[1798268400,1798272000],"temperature_2m":[-2.6,-3],"weather_code":[0,1],"relative_humidity_2m":[18,null],"dew_point_2m":[-23.6],"cloud_cover":[0,10],"pressure_msl":[1032.3,null]}}"#
        let dto = try JSONDecoder().decode(OpenMeteoResponse.self, from: Data(raw.utf8))
        let snapshot = OpenMeteoMapper.map(dto, location: .beijing, now: Date(timeIntervalSince1970: 1798268400))
        let first = try XCTUnwrap(snapshot.hourly.first)
        let last = try XCTUnwrap(snapshot.hourly.last)
        XCTAssertEqual(first.dewPoint, -23.6)
        XCTAssertEqual(first.humidity, 18)
        XCTAssertEqual(first.cloudCover, 0)
        XCTAssertEqual(first.pressureMSL, 1032.3)
        XCTAssertNil(last.pressureMSL)
        XCTAssertNil(last.humidity)
        XCTAssertNil(last.dewPoint)
    }

    func testOldSnapshotCannotUseNewCityReference() {
        let snapshot = WeatherFixture.snapshot
        let city = City(name: snapshot.location.name, latitude: snapshot.location.latitude,
                        longitude: snapshot.location.longitude, isCurrentLocation: false)
        XCTAssertTrue(ReferenceRequest.matches(snapshot, city: city))
        XCTAssertFalse(ReferenceRequest.matches(snapshot, city: .beijingDefault))
    }

    func testGustScaleBoundaries() {
        XCTAssertEqual(WeatherDetailFeedView.gustLevel(0), "0")
        XCTAssertEqual(WeatherDetailFeedView.gustLevel(7.4), "4")
        XCTAssertEqual(WeatherDetailFeedView.gustLevel(8), "5")
        XCTAssertEqual(WeatherDetailFeedView.gustLevel(32.7), "12")
        XCTAssertEqual(WeatherDetailFeedView.gustLevel(70), "17+")
    }

    func testTimelineBlendsCloudAndWindAcrossNorth() {
        var snapshot = WeatherFixture.snapshot
        let start = snapshot.fetchedAt
        snapshot.hourly = [
            HourlyPoint(time: start, temperature: 24, weatherCode: 0, windSpeed: 2, windDirection: 350, cloudCover: 10),
            HourlyPoint(time: start.addingTimeInterval(3600), temperature: 20, weatherCode: 61, windSpeed: 8, windDirection: 10, humidity: 85, cloudCover: 90)
        ]
        let sample = PureWeatherSceneView.sample(snapshot: snapshot, at: start.addingTimeInterval(1800), isDay: true)
        XCTAssertEqual(sample.cloud, 0.5)
        XCTAssertEqual(sample.windDirection, 0)
        XCTAssertEqual(sample.rain, 0.225)
        XCTAssertEqual(sample.windSpeed, 5)
        XCTAssertEqual(sample.humidity, 85)
    }

    func testTimelineBridgesObservationToFirstForecastButNotDataGaps() {
        var snapshot = WeatherFixture.snapshot
        let start = snapshot.fetchedAt
        snapshot.hourly = [HourlyPoint(time: start.addingTimeInterval(3600), temperature: 17, weatherCode: 2)]
        let date = start.addingTimeInterval(1800)
        XCTAssertEqual(PureWeatherSceneView.sample(snapshot: snapshot, at: date, isDay: true).temperature, 20)
        snapshot.hourly[0].time = start.addingTimeInterval(7200)
        XCTAssertNil(PureWeatherSceneView.sample(snapshot: snapshot, at: date, isDay: true).temperature)
    }
}
