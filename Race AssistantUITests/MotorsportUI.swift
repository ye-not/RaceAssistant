import XCTest

@MainActor final class MotorsportUI: XCTestCase {
    func testEventFilters() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "1"
        app.launchEnvironment["RA_UI_TESTING"] = "1"
        app.launchEnvironment["RA_UI_NO_PATH"] = "1"
        app.launchArguments = ["-calendar.filters", "reset"]
        app.launch()
        func photo(_ name: String) {
            let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            item.name = "ra15-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 12))
            element.tap()
        }
        func choose(_ title: String) {
            tap(app.segmentedControls["eventFilter"].buttons[title].firstMatch)
        }
        let feature = app.buttons["feature.Предсезонные тесты"].firstMatch
        choose("Соревнования")
        XCTAssertTrue(app.buttons["feature.Fixture-0-end"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(feature.exists)
        choose("Тесты")
        XCTAssertTrue(feature.waitForExistence(timeout: 6))
        photo("home")
        feature.tap()
        XCTAssertTrue(app.staticTexts["Даты подтверждены. Время сессий пока не указано."].waitForExistence(timeout: 6))
        photo("detail")
        tap(app.tabBars.buttons["Календарь"].firstMatch)
        choose("Тесты")
        XCTAssertTrue(app.staticTexts["Предсезонные тесты"].firstMatch.waitForExistence(timeout: 8))
        photo("calendar")
        tap(app.buttons["calendar.week"].firstMatch)
        photo("alternate")
        tap(app.buttons["calendar.week"].firstMatch)
        choose("Все события")
        app.terminate()
        app.launch()
        XCTAssertTrue(feature.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["feature.Fixture-0-end"].firstMatch.exists)
        choose("Все события")
    }
}
