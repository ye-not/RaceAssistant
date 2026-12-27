import XCTest

@MainActor
final class UpcomingStagesUITests: XCTestCase {
    @MainActor override func setUp() {
        super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    private func reveal(_ item: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<18 {
            if item.exists && item.isHittable {
                // A partially visible row can report hittable while its center
                // is behind the bottom search bar, where tap() would land.
                let search = app.searchFields.element(boundBy: 0)
                if !search.exists || !search.frame.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)) {
                    return true
                }
            }
            if !item.exists && app.buttons["Все предстоящие этапы"].exists && app.buttons["Все предстоящие этапы"].isHittable { return false }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        return false
    }

    private func check(_ count: Int, landscape: Bool = false) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = String(count)
        if landscape {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        }
        app.launch()
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        let full = app.buttons[count == 0 ? "Текущие и предстоящие этапы" : "Все предстоящие этапы"]
        let counter = app.staticTexts["upcoming.hiddenCount"]
        func row(_ number: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture-\(number)-end")).element
        }
        XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 10))
        if count == 0 {
            XCTAssertTrue(reveal(app.staticTexts["Предстоящих этапов нет"], in: app))
        } else {
            for number in 1...min(5, count) {
                XCTAssertTrue(reveal(app.buttons["round.Fixture-\(number)-end"], in: app), "Missing stage \(number)")
            }
        }
        if count > 5 {
            XCTAssertTrue(reveal(counter, in: app))
            XCTAssertEqual(counter.label, "Скрыто этапов — \(count - 5)")
            XCTAssertFalse(app.buttons["round.Fixture-6-end"].exists)
        } else {
            XCTAssertFalse(counter.exists)
        }
        XCTAssertTrue(reveal(full, in: app))
        full.tap()
        let bar = app.navigationBars["Текущие и предстоящие этапы"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(reveal(row(count), in: app))
        if count == 6 {
            // Keep the tap clear of the floating search controls and safe area.
            if row(6).frame.midY > app.frame.maxY - 140 {
                app.swipeUp()
            }
            XCTAssertTrue(row(6).isHittable)
            row(6).tap()
            XCTAssertTrue(app.navigationBars["Fixture-6-end"].waitForExistence(timeout: 5))
            app.navigationBars["Fixture-6-end"].buttons["BackButton"].tap()
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
        }
        bar.buttons["BackButton"].tap()
        XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 5))
    }

    func testSixStages() { check(6) }
    func testOverviewTilesOpenExactlyOneCard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "0"
        app.launchEnvironment["RA_UI_TILES"] = "1"
        app.launch()
        app.tabBars.buttons["Обзор"].tap()
        let home = app.navigationBars["Обзор"]
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        for title in ["Track A", "Track B", "Preview", "Series B"] {
            let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (label CONTAINS 'Fixture-')", title)).firstMatch
            for _ in 0..<6 {
                if tile.exists && tile.isHittable && tile.frame.midY > 190 && tile.frame.midY < app.frame.height - 65 { break }
                if tile.exists && tile.frame.midY < 190 { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTAssertTrue(tile.isHittable, title)
            tile.tap()
            let card = app.navigationBars[title]
            XCTAssertTrue(card.waitForExistence(timeout: 5), title)
            card.buttons["BackButton"].tap()
            XCTAssertTrue(home.waitForExistence(timeout: 5), "One back action must return from \(title) to the grid")
        }
    }
    func testEmptyAndUntruncatedLists() {
        for count in [0, 1, 5] { check(count) }
    }
    func testTwelveStagesLandscapeLargeText() { check(12, landscape: true) }
}

extension UpcomingStagesUITests {
    func testCalendarRoundTrip() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "1"
        app.launch()
        XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 12))
        let all = app.buttons["Все предстоящие этапы"]
        XCTAssertTrue(reveal(all, in: app))
        all.tap()
        let week = app.buttons["calendar.week"]
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        week.tap()
        let bar = app.navigationBars["Календарь недели"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        app.buttons["Следующая неделя"].tap()
        app.buttons["Текущая неделя"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture-0-end")).element
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let stage = app.navigationBars["Fixture-0-end"]
        XCTAssertTrue(stage.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture Track")).element.tap()
        let track = app.navigationBars["Fixture Track"]
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.buttons["BackButton"].tap()
        XCTAssertTrue(stage.waitForExistence(timeout: 5))
        stage.buttons["BackButton"].tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(row.exists)
    }
}

extension UpcomingStagesUITests {
    func testDakarCalendarOnly() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RA_BUILD23_COPY"] == "1",
                          "Run on the dedicated simulator before January 24, 2027")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 20))
        let all = app.buttons["Все предстоящие этапы"]
        XCTAssertTrue(reveal(all, in: app))
        all.tap()
        let title = "Dakar Rally 2027"
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(reveal(row, in: app))
        row.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Автодром не указан"].exists)
        XCTAssertTrue(reveal(app.staticTexts["Расписание пустое"], in: app))
    }

    func testJanuaryContent() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RA_BUILD23_COPY"] == "1",
                          "Run on the dedicated 2027 content simulator before the event")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 20))
        let all = app.buttons["Все предстоящие этапы"]
        XCTAssertTrue(reveal(all, in: app))
        all.tap()
        let stage = "Michelin 24H KYALAMI 2027"
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", stage)).firstMatch
        XCTAssertTrue(reveal(row, in: app))
        row.tap()
        XCTAssertTrue(app.navigationBars[stage].waitForExistence(timeout: 8))
        let practice = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Free Practice")).firstMatch
        XCTAssertTrue(reveal(practice, in: app))
    }
}

extension UpcomingStagesUITests {
    func testContentCatalogSearch() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RA_BUILD23_COPY"] == "1",
                          "Run on the dedicated 2027 content simulator")
        continueAfterFailure = false
        let app = XCUIApplication()
        for (link, title, query, result) in [
            ("Все серии · поиск", "Гоночные серии", "Formula E", "ABB FIA Formula E World Championship"),
            ("Все автодромы", "Автодромы", "Kyalami", "Kyalami Grand Prix Circuit")
        ] {
            app.launch()
            XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 20))
            app.tabBars.buttons["Обзор"].tap()
            let button = app.buttons[link]
            for _ in 0..<12 {
                if button.exists && button.isHittable { break }
                app.swipeUp()
            }
            button.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.tap()
            search.typeText(query)
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", result)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            app.terminate()
        }
    }
}
