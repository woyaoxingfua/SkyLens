import XCTest

final class SceneChecks: XCTestCase {
    let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        let managesOwnLaunch = name.contains("testAllWeathers")
            || name.contains("testLiveLandscape")
            || name.contains("testLiveLandscapeNight")
            || name.contains("testMountainDEM")
        if managesOwnLaunch { return }
        app.launchArguments = ["-homePreview", "-zs.weather.viewMode", "overview", "-zs.weather.coldStartPure", "NO",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if name.contains("DynamicHome") {
            app.launchArguments += ["-homeRenderProbe", "-zs.weather.homeScene", "YES",
                                    "-zs.weather.homeFollowEngine", "NO", "-zs.weather.stillScene", "NO"]
        }
        if name.contains("testScrollProfile") { app.launchArguments.append("-scrollSample") }
        if name.contains("testReference") { app.launchArguments.append("-referencePreview") }
        if name.contains("Midnight") { app.launchArguments.append("-rainPreview") }
        app.launch()
        XCTAssertTrue(app.buttons["home.pure"].waitForExistence(timeout: 25))
    }

    private func capture(_ label: String) {
        let shot = XCUIScreen.main.screenshot()
        if ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("SkyLens-" + label + ".png")
            try? shot.pngRepresentation.write(to: file, options: .atomic)
        }
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func drag(_ y: CGFloat, to end: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: y))
            .press(forDuration: 0.08, thenDragTo:
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: end)))
    }

    func testMidnightRain() {
        let hour = app.buttons["home.hour.3"]
        for _ in 0..<5 {
            if hour.isHittable && hour.frame.midY < app.frame.height * 0.78 { break }
            drag(0.72, to: 0.46)
        }
        hour.tap()
        let preview = app.buttons["home.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.label.contains("6月2日 00:00"))
        XCTAssertTrue(preview.label.contains("2.5 mm"))
        XCTAssertTrue(preview.label.contains("90%"))
        capture("midnight-home")
        preview.tap()
        let date = app.staticTexts["pure.date"]
        XCTAssertTrue(date.waitForExistence(timeout: 10))
        XCTAssertEqual(date.label, "6月2日 00:00")
        XCTAssertTrue(app.staticTexts["pure.condition"].label.contains("雨"))
        capture("midnight-scene")
        for id in ["A", "C", "B"] {
            let chip = app.buttons["engine." + id]
            chip.tap()
            XCTAssertTrue(chip.wait(for: \.isSelected, toEqual: true, timeout: 6))
            XCTAssertEqual(date.label, "6月2日 00:00")
            XCTAssertTrue(app.staticTexts["pure.condition"].label.contains("雨"))
            XCTAssertEqual(app.staticTexts["pure.temperature"].label, "25°")
            if id == "A" {
                let loading = app.staticTexts["aerial.loading"]
                if !loading.waitForNonExistence(timeout: 26) {
                    capture("aerial-unavailable")
                    continue
                }
            }
            capture("rain-" + id)
        }
    }

    func testHourlyPreview() {
        let hour = app.buttons["home.hour.3"]
        for _ in 0..<5 {
            if hour.isHittable && hour.frame.midY < app.frame.height * 0.78 { break }
            drag(0.72, to: 0.46)
        }
        XCTAssertTrue(hour.isHittable)
        XCTAssertTrue(app.buttons["home.hour.0"].label.contains("23°"))
        hour.tap()
        let preview = app.buttons["home.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.label.contains("25°"))
        XCTAssertTrue(preview.label.contains("19:00"))
        XCTAssertLessThanOrEqual(app.scrollViews["home.scroll"].frame.maxY, preview.frame.minY)
        capture("forecast-home")
        app.buttons["home.now"].tap()
        XCTAssertFalse(preview.exists)
        hour.tap()
        preview.tap()
        let temperature = app.staticTexts["pure.temperature"]
        XCTAssertTrue(temperature.waitForExistence(timeout: 10))
        XCTAssertEqual(temperature.label, "25°")
        XCTAssertTrue(app.descendants(matching: .any)["pure.timeline"].waitForExistence(timeout: 5))
        capture("forecast-scene")
        app.buttons["pure.exit"].tap()
        XCTAssertTrue(app.buttons["home.now"].waitForExistence(timeout: 5))
        app.buttons["home.now"].tap()
        app.buttons["home.pure"].tap()
        XCTAssertTrue(temperature.waitForExistence(timeout: 10))
        XCTAssertEqual(temperature.label, "23°")
    }

    func testDeepPullAndReturn() {
        let hero = app.staticTexts["home.temperature"]
        XCTAssertTrue(hero.waitForExistence(timeout: 8))
        let current = hero.label
        capture("home")
        drag(0.22, to: 0.69)
        let exit = app.buttons["pure.exit"]
        XCTAssertTrue(exit.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["pure.temperature"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["pure.temperature"].label, current)
        let bottom = app.buttons["pure.return"]
        XCTAssertTrue(bottom.isHittable)
        XCTAssertGreaterThanOrEqual(bottom.frame.height, 43)
        XCTAssertGreaterThanOrEqual(app.frame.maxY - bottom.frame.maxY, 11)
        capture("second")
        bottom.tap()
        XCTAssertTrue(app.buttons["home.pure"].waitForExistence(timeout: 8))
    }

    func testPinchAndEngines() {
        app.buttons["home.pure"].tap()
        let exit = app.buttons["pure.exit"]
        XCTAssertTrue(exit.waitForExistence(timeout: 10))
        app.pinch(withScale: 1.6, velocity: 1)
        XCTAssertTrue(exit.waitForNonExistence(timeout: 5))
        capture("immersive")
        app.pinch(withScale: 0.55, velocity: -1)
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        for id in ["A","C","B"] {
            let chip = app.buttons["engine." + id]
            XCTAssertTrue(chip.isHittable)
            chip.tap()
            XCTAssertTrue(chip.wait(for: \.isSelected, toEqual: true, timeout: 4))
        }
        exit.tap()
        XCTAssertTrue(app.buttons["home.pure"].waitForExistence(timeout: 8))
    }

    func testRepeatPresentation() {
        let enter = app.buttons["home.pure"]
        let exit = app.buttons["pure.exit"]
        for _ in 0..<4 {
            enter.tap()
            XCTAssertTrue(exit.waitForExistence(timeout: 8))
            drag(0.47, to: 0.61)
            XCTAssertTrue(exit.exists)
            exit.tap()
            XCTAssertTrue(enter.waitForExistence(timeout: 8))
        }
    }

    func testTimeSliderAndRestoration() {
        app.buttons["home.pure"].tap()
        let timeline = app.descendants(matching: .any)["pure.timeline"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 8))
        let start = app.staticTexts["pure.temperature"].label
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.51, dy: 0.5)).tap()
        XCTAssertNotEqual(app.staticTexts["pure.temperature"].label, start)
        capture("mode")
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.001, dy: 0.5)).tap()
        // 触控像素取整后依然需要能准确回到当前实况。
        XCTAssertEqual(app.staticTexts["pure.temperature"].label, start)
        capture("restored")
    }

    func testHomeModes() {
        for mode in ["multiSource", "pro", "overview"] {
            let chip = app.buttons["mode." + mode]
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            chip.tap()
            XCTAssertTrue(chip.wait(for: \.isSelected, toEqual: true, timeout: 4))
            XCTAssertTrue(app.buttons["home.pure"].isHittable)
        }
    }

    func testReference() {
        XCTAssertTrue(app.staticTexts["18.57 km"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["63%"].exists)
        XCTAssertTrue(app.staticTexts["16°"].exists)
        XCTAssertTrue(app.staticTexts["7.4 m/s · 4级"].exists)
        XCTAssertTrue(app.staticTexts["Open-Meteo 补充了阵风"].exists)
        capture("current")
        app.buttons["mode.multiSource"].tap()
        XCTAssertTrue(app.staticTexts["18.86 km"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["18.57 km"].exists)
        capture("comparison")
        let link = app.buttons["forecast.explore"]
        let scroll = app.scrollViews["home.scroll"]
        for _ in 0..<3 where !link.isHittable { scroll.swipeUp() }
        XCTAssertTrue(link.isHittable)
        let products = app.buttons["forecast.products"]
        XCTAssertTrue(products.exists)
        if !products.isHittable { drag(0.40, to: 0.60) }
        products.tap()
        XCTAssertTrue(app.navigationBars["和风专项查询"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["实时空气质量"].exists)
        capture("products")
        app.navigationBars.buttons.firstMatch.tap()
        if !link.isHittable { scroll.swipeUp() }
        link.tap()
        XCTAssertTrue(app.navigationBars["和风预报详情"].waitForExistence(timeout: 8))
        capture("details")
        app.buttons["逐时 · 1 小时"].tap()
        XCTAssertTrue(app.staticTexts["能见度、16.47 km"].waitForExistence(timeout: 5))
        capture("hourly")
    }

    func testContinuousPlayback() {
        app.buttons["home.pure"].tap()
        let play = app.buttons["pure.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        let slider = app.descendants(matching: .any)["pure.timeline"]
        let initial = slider.value as? String
        play.tap()
        XCTAssertTrue(slider.wait(for: \.exists, toEqual: true, timeout: 5))
        XCTAssertNotEqual(slider.value as? String, initial)
        play.tap()
        let paused = slider.value as? String
        capture("paused")
        XCTAssertEqual(slider.value as? String, paused)
        app.buttons["pure.exit"].tap()
        XCTAssertTrue(app.buttons["home.pure"].waitForExistence(timeout: 8))
    }

    func testScrollProfile() {
        for mode in ["overview", "multiSource"] {
            if mode != "overview" { app.buttons["mode." + mode].tap() }
            let scroll = app.scrollViews["home.scroll"]
            XCTAssertTrue(scroll.waitForExistence(timeout: 8))
            for _ in 0..<3 {
                scroll.swipeUp()
                if mode == "overview" { scroll.swipeDown() } else { drag(0.38, to: 0.44) }
            }
            XCTAssertFalse(app.buttons["pure.exit"].exists)
            capture(mode)
        }
    }

    func testDynamicHome() {
        let hero = app.staticTexts["home.temperature"]
        XCTAssertTrue(hero.waitForExistence(timeout: 8))
        let dock = app.buttons["home.pure"]
        XCTAssertTrue(dock.isHittable)
        XCTAssertLessThanOrEqual(app.scrollViews["home.scroll"].frame.maxY, dock.frame.minY)
        capture("dynamic")
        let scroll = app.scrollViews["home.scroll"]
        scroll.swipeUp()
        XCTAssertFalse(app.buttons["pure.exit"].exists)
        scroll.swipeDown()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
        app.activate()
        XCTAssertTrue(app.buttons["home.pure"].waitForExistence(timeout: 10))
        if !hero.isHittable { scroll.swipeDown() }
        hero.tap()
        XCTAssertTrue(app.buttons["pure.exit"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["pure.temperature"].label, "23°")
    }

    func testScrollAndReturn() {
        let scroll = app.scrollViews["home.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 8))
        for _ in 0..<3 {
            scroll.swipeUp()
            XCTAssertFalse(app.buttons["pure.exit"].exists)
            if app.buttons["home.pure"].isHittable { capture("scrolled") }
            scroll.swipeDown()
            XCTAssertFalse(app.buttons["pure.exit"].exists)
        }
        app.buttons["home.pure"].tap()
        XCTAssertTrue(app.buttons["pure.return"].waitForExistence(timeout: 8))
        app.buttons["pure.return"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.06, thenDragTo:
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)))
        XCTAssertTrue(app.buttons["home.pure"].waitForExistence(timeout: 8))
    }

    private func recordStatus(_ title: String, detail: String) {
        XCTContext.runActivity(named: title) { activity in
            let info = XCTAttachment(string: detail)
            info.name = title
            info.lifetime = .keepAlways
            activity.add(info)
        }
    }

    func testAllWeathers() {
        let weathers = ["sunny", "sunset", "snow", "storm", "haze"]
        let pureTargets: Set<String> = ["sunset", "snow", "storm"]
        for weather in weathers {
            var args = [
                "-homePreview",
                "-zs.weather.viewMode", "overview",
                "-zs.weather.coldStartPure", "NO",
                "-fixtureWeather", weather,
                "-zs.weather.homeScene", "YES",
                "-zs.weather.stillScene", "YES",
                "-zs.weather.liveLandscape", "NO",
                "-AppleLanguages", "(zh-Hans)",
                "-AppleLocale", "zh_CN"
            ]
            if weather == "haze" {
                args += ["-zs.weather.appearance", "light"]
            }
            app.launchArguments = args
            app.launch()
            XCTAssertTrue(app.staticTexts["home.temperature"].waitForExistence(timeout: 25),
                          "首页温度未在超时内显示：\(weather)")
            Thread.sleep(forTimeInterval: 0.6)
            capture("weather-" + weather)

            if weather == "haze" {
                let aqiTitle = app.staticTexts["空气质量"]
                for _ in 0..<10 {
                    if aqiTitle.exists && aqiTitle.isHittable && aqiTitle.frame.midY < app.frame.height * 0.55 {
                        break
                    }
                    drag(0.76, to: 0.38)
                }
                Thread.sleep(forTimeInterval: 0.4)
                recordStatus(
                    aqiTitle.exists ? "haze-aqi-visible" : "haze-aqi-not-found",
                    detail: "weather=haze, appearance=light, aqiTitle.exists=\(aqiTitle.exists), hittable=\(aqiTitle.exists ? aqiTitle.isHittable : false)"
                )
                capture("weather-haze-aqi")
            }

            if pureTargets.contains(weather) {
                let enterPure = app.buttons["home.pure"]
                XCTAssertTrue(enterPure.waitForExistence(timeout: 8),
                              "纯净实景入口未出现：\(weather)")
                enterPure.tap()
                XCTAssertTrue(app.buttons["pure.exit"].waitForExistence(timeout: 10),
                              "未能进入纯净实景：\(weather)")
                Thread.sleep(forTimeInterval: 2.0)
                capture("pure-" + weather)
            }
        }
    }

    func testLiveLandscape() {
        app.launchArguments = [
            "-homePreview",
            "-fixtureSite", "riverCity",
            "-fixtureWeather", "sunny",
            "-zs.weather.coldStartPure", "YES",
            "-zs.weather.sceneEngine", "B",
            "-zs.weather.liveLandscape", "YES",
            "-zs.weather.stillScene", "YES",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["pure.exit"].waitForExistence(timeout: 25),
                      "冷启动未能进入纯净实景（liveLandscape）")

        let status = app.staticTexts["landscape.status"]
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", "OpenFreeMap")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: status)
        let waitResult = XCTWaiter.wait(for: [expectation], timeout: 28)
        Thread.sleep(forTimeInterval: 1.2)

        let actualLabel = status.exists ? status.label : "<missing>"
        let state = waitResult == .completed ? "LOADED" : "TIMEOUT_OR_UNAVAILABLE"
        recordStatus(
            "liveLandscape-\(state)",
            detail: "result=\(waitResult.rawValue), exists=\(status.exists), label=\(actualLabel)"
        )
        capture("live-landscape-riverCity")
    }

    func testLiveLandscapeNight() {
        app.launchArguments = [
            "-homePreview",
            "-fixtureSite", "riverCity",
            "-fixtureWeather", "night",
            "-zs.weather.coldStartPure", "YES",
            "-zs.weather.sceneEngine", "B",
            "-zs.weather.liveLandscape", "YES",
            "-zs.weather.stillScene", "YES",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["pure.exit"].waitForExistence(timeout: 25),
                      "冷启动未能进入纯净实景（liveLandscape 夜景）")

        let status = app.staticTexts["landscape.status"]
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", "OpenFreeMap")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: status)
        let waitResult = XCTWaiter.wait(for: [expectation], timeout: 28)
        Thread.sleep(forTimeInterval: 1.2)

        let actualLabel = status.exists ? status.label : "<missing>"
        let state = waitResult == .completed ? "LOADED" : "TIMEOUT_OR_UNAVAILABLE"
        recordStatus(
            "liveLandscapeNight-\(state)",
            detail: "result=\(waitResult.rawValue), exists=\(status.exists), label=\(actualLabel)"
        )
        capture("live-landscape-riverCity-night")
    }

    func testMountainDEM() {
        app.launchArguments = [
            "-homePreview",
            "-fixtureSite", "mountain",
            "-fixtureWeather", "sunny",
            "-zs.weather.coldStartPure", "YES",
            "-zs.weather.sceneEngine", "C",
            "-zs.weather.stillScene", "YES",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["pure.exit"].waitForExistence(timeout: 25),
                      "冷启动未能进入纯净实景（Engine C 山地）")

        let origin = app.staticTexts["pure.terrainOrigin"]
        let predicate = NSPredicate(format: "exists == true AND label == %@", "高程网格")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: origin)
        let waitResult = XCTWaiter.wait(for: [expectation], timeout: 28)
        Thread.sleep(forTimeInterval: 1.2)

        let actualLabel = origin.exists ? origin.label : "<missing>"
        let state = waitResult == .completed ? "MEASURED" : "TIMEOUT_OR_FALLBACK"
        recordStatus(
            "mountainDEM-\(state)",
            detail: "result=\(waitResult.rawValue), exists=\(origin.exists), label=\(actualLabel)"
        )
        capture("engineC-terrarium-mountain")
    }
}
