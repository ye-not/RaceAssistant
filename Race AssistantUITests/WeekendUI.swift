import XCTest

@MainActor
final class WeekendUI: XCTestCase {
    func testWeekendNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["RA_UI_FUTURE_STAGES": "1", "RA_UI_WEEKEND": "1", "RA_UI_NO_PATH": "1"]
        app.launch()
        func photo(_ name: String) {
            let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            item.name = "weekend-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func tap(_ key: String) {
            let button = app.buttons[key].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 12), key)
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }
        func back() {
            app.navigationBars.buttons["BackButton"].firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Кубок · Финал"].waitForExistence(timeout: 5))
        }
        tap("feature.Кубок · Финал")
        XCTAssertTrue(app.buttons["weekend.series"].waitForExistence(timeout: 5))
        photo("schedule")
        let mix = app.switches["Показать личные события"].firstMatch
        XCTAssertTrue(mix.waitForExistence(timeout: 5))
        mix.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        app.swipeUp()
        let personal = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Встреча в паддоке")).firstMatch
        XCTAssertTrue(personal.waitForExistence(timeout: 5))
        photo("mixed")
        app.swipeDown()
        tap("weekend.series")
        XCTAssertTrue(app.buttons["series.next"].waitForExistence(timeout: 5))
        photo("series")
        app.swipeUp()
        tap("Прошедшие сезоны")
        XCTAssertTrue(app.buttons["Скрыть архив"].waitForExistence(timeout: 5))
        back()
        tap("weekend.track")
        XCTAssertTrue(app.buttons["scheme.GP9 (DTM)"].waitForExistence(timeout: 5))
        photo("track")
        tap("scheme.GP9 (DTM)")
        XCTAssertTrue(app.webViews["scheme.loaded"].waitForExistence(timeout: 15))
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let map = app.webViews["scheme.loaded"]
        XCTAssertTrue(map.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(map.frame.width, map.frame.height)
        photo("scheme")
        map.pinch(withScale: 2, velocity: 1)
        map.swipeLeft()
        XCUIDevice.shared.orientation = .portrait
        tap("Готово")
        back()
        tap("weekend.role")
        XCTAssertTrue(app.navigationBars["Моё участие"].waitForExistence(timeout: 5))
        photo("role")
        back()
        tap("Информация")
        photo("info")
        tap("Мой план")
        XCTAssertTrue(app.buttons["День в календаре"].waitForExistence(timeout: 5))
        photo("plan")
        tap("День в календаре")
        XCTAssertTrue(app.navigationBars["Календарь"].waitForExistence(timeout: 5))
        back()
        XCTAssertTrue(app.buttons["День в календаре"].exists)
    }
}

extension WeekendUI {
    func testScheduleChanges() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["RA_UI_FUTURE_STAGES": "1", "RA_UI_WEEKEND": "1",
                                 "RA_UI_NO_PATH": "1", "RA_UI_SYNC": "1"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.buttons["Не разрешать"].firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let stage = app.buttons["feature.Кубок · Финал"].firstMatch
        XCTAssertTrue(stage.waitForExistence(timeout: 15))
        stage.tap()
        let link = app.buttons["schedule.status"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        link.tap()
        let history = app.buttons["schedule.changes"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        history.tap()
        for value in ["09:00:00", "10:00:00"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", value))
                .firstMatch.waitForExistence(timeout: 4))
        }
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "Schedule-35"
        item.lifetime = .keepAlways
        add(item)
    }
}
