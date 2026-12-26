import XCTest

final class SceneChecks: XCTestCase {
    let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchArguments = ["-homePreview", "-zs.weather.viewMode", "overview", "-zs.weather.coldStartPure", "NO",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if name.contains("testScrollProfile") { app.launchArguments.append("-scrollSample") }
        if name.contains("testReference") { app.launchArguments.append("-referencePreview") }
        app.launch()
        XCTAssertTrue(app.buttons["home.pure"].waitForExistence(timeout: 25))
    }

    private func capture(_ label: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func drag(_ y: CGFloat, to end: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: y))
            .press(forDuration: 0.08, thenDragTo:
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: end)))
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
}
