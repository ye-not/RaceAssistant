import XCTest

@MainActor final class UpdatesUI: XCTestCase {
    func testUpdatesAndPreferences() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "2"
        app.launchEnvironment["RA_UI_PERSONAL_DAY"] = "1"
        app.launchEnvironment["RA_UI_UPDATES"] = "1"
        app.launchEnvironment["RA_UI_NO_PATH"] = "1"
        app.launchEnvironment["RA_UI_FRESH_UPDATES"] = "1"
        app.launchArguments = ["-calendar.filters", "reset"]
        app.launch()
        func photo(_ name: String) {
            let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            item.name = "ra14-" + name
            item.lifetime = .keepAlways
            add(item)
        }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 12))
            element.tap()
        }
        let first = app.buttons["updates.open.demo-calendar"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 18))
        photo("home")
        first.tap()
        XCTAssertTrue(app.navigationBars["Race Updates"].waitForExistence(timeout: 8))
        photo("detail")
        tap(app.buttons["Готово"].firstMatch)
        XCTAssertTrue(app.buttons["updates.open.demo-info"].firstMatch.waitForExistence(timeout: 8))
        tap(app.buttons["Скрыть сообщение"].firstMatch)
        tap(app.buttons["updates.center"].firstMatch)
        XCTAssertTrue(app.navigationBars["Сообщения"].waitForExistence(timeout: 8))
        photo("center")
        tap(app.buttons["Прочитать все"].firstMatch)
        app.navigationBars.buttons.firstMatch.tap()
        tap(app.tabBars.buttons["Календарь"].firstMatch)
        if app.buttons["Следующая неделя"].exists { tap(app.buttons["calendar.week"].firstMatch) }
        XCTAssertTrue(app.buttons["Следующий месяц"].waitForExistence(timeout: 10))
        photo("month")
        tap(app.buttons["calendar.week"].firstMatch)
        XCTAssertTrue(app.buttons["Следующая неделя"].waitForExistence(timeout: 6))
        photo("week")
        tap(app.tabBars.buttons["Моё"].firstMatch)
        tap(app.buttons["settings.open"].firstMatch)
        XCTAssertTrue(app.navigationBars["Настройки"].waitForExistence(timeout: 5))
        photo("settings")
        app.swipeUp()
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 6))
        photo("privacy")
        app.terminate()
        app.launchEnvironment["RA_UI_FRESH_UPDATES"] = "0"
        app.launch()
        XCTAssertTrue(app.buttons["updates.center"].firstMatch.waitForExistence(timeout: 18))
        XCTAssertFalse(first.exists)
        XCTAssertFalse(app.buttons["updates.open.demo-info"].firstMatch.exists)
        tap(app.tabBars.buttons["Календарь"].firstMatch)
        XCTAssertTrue(app.buttons["Следующая неделя"].waitForExistence(timeout: 10))
        tap(app.buttons["calendar.week"].firstMatch)
        XCTAssertTrue(app.buttons["Следующий месяц"].waitForExistence(timeout: 8))
    }
}
