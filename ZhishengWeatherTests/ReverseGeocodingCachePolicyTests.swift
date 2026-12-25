//
//  ReverseGeocodingCachePolicyTests.swift
//  ZhishengWeatherTests
//
//  街道级反地理编码的精度门槛与完整地址缓存边界。
//

import XCTest
@testable import ZhishengWeather

final class ReverseGeocodingCachePolicyTests: XCTestCase {

    func testAccuracyBoundary() {
        XCTAssertTrue(ReverseGeocodingCachePolicy.acceptsAccuracy(0))
        XCTAssertTrue(ReverseGeocodingCachePolicy.acceptsAccuracy(10))
        XCTAssertTrue(ReverseGeocodingCachePolicy.acceptsAccuracy(100))
        XCTAssertFalse(ReverseGeocodingCachePolicy.acceptsAccuracy(100.1))
        XCTAssertFalse(ReverseGeocodingCachePolicy.acceptsAccuracy(-1))
        XCTAssertFalse(ReverseGeocodingCachePolicy.acceptsAccuracy(.nan))
        XCTAssertFalse(ReverseGeocodingCachePolicy.acceptsAccuracy(.infinity))
    }

    func testOnlyCompleteStreetWithinAccuracyBudgetIsCached() {
        XCTAssertTrue(ReverseGeocodingCachePolicy.shouldCache(street: "粤海街道", accuracy: 25))
        XCTAssertFalse(ReverseGeocodingCachePolicy.shouldCache(street: nil, accuracy: 10),
                       "缺街道的部分结果不得长期缓存")
        XCTAssertFalse(ReverseGeocodingCachePolicy.shouldCache(street: "  ", accuracy: 10))
        XCTAssertFalse(ReverseGeocodingCachePolicy.shouldCache(street: "粤海街道", accuracy: 101))
    }

    func testCachedStreetReuseRadiusIsBounded() {
        XCTAssertTrue(ReverseGeocodingCachePolicy.canReuse(distance: 0, cachedStreet: "粤海街道"))
        XCTAssertTrue(ReverseGeocodingCachePolicy.canReuse(distance: 200, cachedStreet: "粤海街道"))
        XCTAssertFalse(ReverseGeocodingCachePolicy.canReuse(distance: 201, cachedStreet: "粤海街道"))
        XCTAssertFalse(ReverseGeocodingCachePolicy.canReuse(distance: 50, cachedStreet: nil))
        XCTAssertFalse(ReverseGeocodingCachePolicy.canReuse(distance: 50, cachedStreet: " "))
    }
}
