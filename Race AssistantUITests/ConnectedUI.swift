import XCTest

@MainActor final class ConnectedUI: XCTestCase {
    private func revealLegend(_ app: XCUIApplication) {
        let label = app.staticTexts["Картинг"].firstMatch
        for _ in 0..<4 {
            if label.exists && label.frame.minY > 80 && label.frame.maxY < app.frame.maxY - 140 { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.46))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(label.isHittable)
        XCTAssertLessThanOrEqual(label.frame.maxX, app.frame.maxX)
    }

    func testCompactCalendar() {
        let app = XCUIApplication()
        app.launchEnvironment = ["RA_UI_FUTURE_STAGES": "3", "RA_UI_PERSONAL_DAY": "1", "RA_UI_TESTING": "1"]
        app.launchArguments = ["-appearance", "light", "-calendar.month", "YES", "-calendar.filters", "reset",
                               "-calendar.eventScope", "all", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        app.launch()
        defer { app.terminate() }
        let calendar = app.tabBars.buttons["Календарь"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 20))
        calendar.tap()
        revealLegend(app)
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "RA025-compact-calendar"
        item.lifetime = .keepAlways
        add(item)
    }

    func testLight() { capture(theme: "light") }
    func testDark() { capture(theme: "dark") }

    private func capture(theme: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment = ["RA_UI_FUTURE_STAGES": "5", "RA_UI_PERSONAL_DAY": "1", "RA_UI_NO_PATH": "1", "RA_UI_TESTING": "1"]
        app.launchArguments = ["-appearance", theme, "-calendar.month", "YES", "-calendar.filters", "reset",
                               "-calendar.eventScope", "all", "-home.eventScope", "all"]
        if theme == "dark" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        }
        app.launch()
        defer { app.terminate() }
        func shot(_ screen: String) {
            let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            item.name = "RA025-" + theme + "-" + screen
            item.lifetime = .keepAlways
            add(item)
        }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 10))
            for _ in 0..<4 where !element.isHittable { app.swipeUp() }
            element.tap()
        }
        let feature = app.buttons["feature.Кубок · Финал"].firstMatch
        XCTAssertTrue(feature.waitForExistence(timeout: 15))
        shot("home")
        tap(feature)
        tap(app.buttons["weekend.role"].firstMatch)
        XCTAssertTrue(app.navigationBars["Моё участие"].waitForExistence(timeout: 8))
        shot("participation")
        let pin = app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Закрепить")).firstMatch
        let follow = app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Подписка на этап")).firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertTrue(follow.exists)
        let before = follow.value as? String
        let originalPin = pin.value as? String
        let control = CGVector(dx: 0.9, dy: 0.5)
        pin.coordinate(withNormalizedOffset: control).tap()
        XCTAssertNotEqual(originalPin, pin.value as? String)
        XCTAssertEqual(before, follow.value as? String)
        follow.coordinate(withNormalizedOffset: control).tap()
        XCTAssertNotEqual(before, follow.value as? String)
        tap(app.tabBars.buttons["Календарь"].firstMatch)
        XCTAssertTrue(app.buttons["Следующий месяц"].waitForExistence(timeout: 10))
        revealLegend(app)
        shot("calendar")
        tap(app.tabBars.buttons["Моё"].firstMatch)
        tap(app.buttons["settings.open"].firstMatch)
        XCTAssertTrue(app.staticTexts["sync.state"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Проверить обновления"].isEnabled)
        shot("sync")
    }
}

extension ConnectedUI {
    // Requires an isolated simulator and a loopback index with ETag support.
    func testConnectedSettings() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RA025_PROBE"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_LOCAL_CONTENT"] = "http://127.0.0.1:18542"
        app.launchArguments = ["-appearance", "light"]
        app.launch()
        defer { app.terminate() }
        let mine = app.tabBars.buttons["Моё"].firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 45))
        mine.tap()
        let settings = app.buttons["settings.open"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let state = app.staticTexts["sync.state"].firstMatch
        XCTAssertTrue(state.waitForExistence(timeout: 8))
        let check = app.buttons["Проверить обновления"].firstMatch
        XCTAssertTrue(check.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        check.tap()
        XCTAssertTrue(check.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        XCTAssertEqual(state.label, "Последняя проверка успешна")
        app.buttons["Проверить HTTPS · 30 запросов"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Успешно: 30 из 30"].waitForExistence(timeout: 100))
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "RA025-connected"
        item.lifetime = .keepAlways
        add(item)
    }
}

extension ConnectedUI {
    func testSeriesLight() { series(theme: "light") }
    func testSeriesDark() { series(theme: "dark") }

    private func series(theme: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let title = "Уик-энд 2 · Гонка на выносливость · Спортивные прототипы и автомобили GT"
        app.launchEnvironment = ["RA_UI_FUTURE_STAGES": "0", "RA_UI_SERIES_ROWS": "1"]
        app.launchArguments = ["-appearance", theme, "-series.eventScope", "all", "-home.eventScope", "all"]
        if theme == "dark" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        }
        app.launch()
        defer { app.terminate() }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<8 {
                if element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 90 { return }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.46))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertTrue(element.isHittable)
        }
        XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 20))
        let series = app.buttons["series." + title].firstMatch
        reveal(series)
        series.tap()
        XCTAssertTrue(app.navigationBars["Кубок · Эндуранс"].waitForExistence(timeout: 10))
        let stage = app.buttons["series.stage." + title]
        let other = app.buttons["series.stage.Уик-энд 3"]
        reveal(other)
        XCTAssertTrue(stage.isHittable)
        XCTAssertTrue(stage.label.contains(title) && stage.label.contains("Крепость Грозная"))
        XCTAssertFalse(other.label.contains("Крепость Грозная"))
        XCTAssertFalse(app.buttons["Крепость Грозная"].exists)
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "RA025-" + theme + "-series"
        item.lifetime = .keepAlways
        add(item)
        stage.tap()
        let track = app.buttons["weekend.track"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        track.tap()
        XCTAssertTrue(app.navigationBars["Крепость Грозная"].waitForExistence(timeout: 10))
    }
}
