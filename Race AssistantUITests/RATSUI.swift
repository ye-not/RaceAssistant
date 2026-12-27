import XCTest

@MainActor
final class RATSUI: XCTestCase {
    func testOptInRestartAndExit() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "1"
        app.launch()
        let menu = app.navigationBars.buttons["Добавить"]
        XCTAssertTrue(menu.waitForExistence(timeout: 12))
        menu.tap()
        app.buttons["RATS · Тестовый чемпионат"].tap()
        let start = app.buttons["rats.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let schedule = app.buttons["rats.schedule"]
        XCTAssertTrue(schedule.waitForExistence(timeout: 10))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["RATS · Гоночный день"].waitForExistence(timeout: 5))
        let circuit = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Moscow Raceway", "GP9")).firstMatch
        for _ in 0..<4 {
            if circuit.exists && circuit.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(circuit.isHittable)
        app.navigationBars["RATS · Гоночный день"].buttons["BackButton"].tap()
        let move = app.buttons["Перенести гонку GT на 3 минуты"]
        XCTAssertTrue(move.waitForExistence(timeout: 5))
        if !move.isHittable { app.swipeUp() }
        move.tap()
        let summary = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "RATS · Гонка GT ·")).firstMatch
        if !summary.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        // A partially clipped list cell can report hittable above the sheet.
        app.swipeDown()
        XCTAssertTrue(start.isHittable)
        XCTAssertTrue(start.isEnabled)
        start.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        XCTAssertTrue(summary.waitForNonExistence(timeout: 5))
        XCTAssertTrue(move.waitForExistence(timeout: 5))
        XCTAssertTrue(move.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        if !move.isHittable { app.swipeUp() }
        move.tap()
        if !summary.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        app.buttons["Завершить"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["RATS · Гоночный день"].exists)
    }
}
