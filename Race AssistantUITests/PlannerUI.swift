import XCTest

@MainActor
final class PlannerUI: XCTestCase {
    private func photo(_ name: String) {
        let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        photo.name = name
        photo.lifetime = .keepAlways
        add(photo)
    }

    func testPlan() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "2"
        app.launchEnvironment["RA_UI_PERSONAL_DAY"] = "1"
        app.launchEnvironment["RA_UI_NO_PATH"] = "1"
        app.launch()
        let tabs = app.tabBars.firstMatch.buttons
        XCTAssertTrue(tabs["Календарь"].waitForExistence(timeout: 20))
        tabs["Календарь"].tap()
        // The previous visit can persist a week, including a visit through My Calendar.
        let mode = app.buttons["calendar.week"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        if app.buttons["Следующая неделя"].exists { mode.tap() }
        XCTAssertTrue(app.buttons["Следующий месяц"].waitForExistence(timeout: 10))
        photo("month")
        app.buttons["Следующий месяц"].tap()
        app.buttons["Сегодня"].tap()
        app.buttons["calendar.week"].tap()
        XCTAssertTrue(app.buttons["Следующая неделя"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["Моё"].tap()
        photo("week")
        app.buttons["plan.add"].tap()
        let field = app.textFields["plan.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Trip")
        photo("editor")
        app.buttons["Сохранить"].tap()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Trip")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 8))
        photo("personal")
        trip.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Bus")
        app.buttons["Сохранить"].tap()
        let edited = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Bus")).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 8))
        edited.tap()
        let delete = app.buttons["Удалить событие"]
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        app.buttons["Удалить"].tap()
        XCTAssertTrue(edited.waitForNonExistence(timeout: 6))
        tabs["Моё"].tap()
        app.buttons["Мой календарь"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["Моё"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["Моё"].isSelected)
    }
}
