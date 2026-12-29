import XCTest

@MainActor
final class CockpitUI: XCTestCase {
    func testLandscape() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "0"
        app.launchEnvironment["RA_UI_NO_PATH"] = "1"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        func tap(_ id: String) {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), id)
            if !item.isHittable { app.swipeUp() }
            item.tap()
        }
        func photo(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = "cockpit-" + name
            image.lifetime = .keepAlways
            add(image)
        }
        let mine = app.buttons["Моё"].firstMatch
        if mine.waitForExistence(timeout: 12) { mine.tap() }
        else { app.tabBars.buttons["Моё"].tap() }
        let entry = app.buttons["cockpit.enter"].firstMatch
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        for _ in 0..<4 {
            if entry.exists && entry.isHittable { break }
            // Keep the entire gesture above the floating tab bar in landscape.
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.76))
                .press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.26)))
        }
        tap("cockpit.enter")
        XCTAssertTrue(app.buttons["cockpit.panel"].waitForExistence(timeout: 10))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        for (index, role) in ["SC","LC","MC"].enumerated() {
            if index > 0 { tap(["16:9","4:3","21:9"][index]) }
            tap("cockpit.panel")
            XCTAssertTrue(app.segmentedControls.buttons["Сценарии"].firstMatch.waitForExistence(timeout: 6))
            if index == 0 { photo("panel") }
            tap("Сценарии")
            if index > 0 {
                tap("cockpit.script")
                let prefix = role + "-01"
                let selection = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", prefix)).firstMatch
                XCTAssertTrue(selection.waitForExistence(timeout: 6))
                selection.tap()
            }
            tap("cockpit.step")
            XCTAssertTrue(app.buttons["cockpit.finish"].waitForExistence(timeout: 6))
            tap("Дальше")
            XCTAssertTrue(app.staticTexts[role].waitForExistence(timeout: 5))
            if role != "MC" { tap("cockpit.lap") }
            else { XCTAssertFalse(app.buttons["cockpit.lap"].exists) }
            photo(role)
            if index == 0 {
                tap("cockpit.schedule")
                XCTAssertTrue(app.navigationBars["ТЕСТ · Расписание"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.staticTexts["GP9 (DTM)"].waitForExistence(timeout: 5))
                photo("schedule")
                tap("Готово")
                tap("cockpit.panel")
                tap("Датчики")
                XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 5))
                photo("gps")
                tap("cockpit.done")
            }
            if index < 2 { tap("cockpit.finish") }
        }
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["cockpit.finish"].waitForExistence(timeout: 6))
        tap("cockpit.close")
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        tap("cockpit.enter")
        XCTAssertTrue(app.buttons["cockpit.start"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["cockpit.finish"].exists)
        tap("cockpit.close")
    }
}
