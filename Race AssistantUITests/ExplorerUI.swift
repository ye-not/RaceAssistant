import XCTest

@MainActor
final class ExplorerUI: XCTestCase {
    private let app = XCUIApplication()
    private func start(_ mode: String = "catalog", large: Bool = false) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment = ["RA_UI_FUTURE_STAGES": "0", "RA_UI_WEEKEND": "1", "RA_UI_EXPLORER": mode, "RA_UI_NO_PATH": "1"]
        if large {
            app.launchEnvironment["RA_UI_EXPLORER_SCROLL"] = "1"
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Обзор"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Обзор"].tap()
    }

    private func tap(_ id: String) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 6), id)
        if !button.isHittable { app.swipeUp() }
        button.tap()
    }

    private func back(_ title: String) {
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 6))
    }

    private func photo(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "explorer-" + name
        image.lifetime = .keepAlways
        add(image)
    }

    func testBrowse() {
        start()
        photo("overview")
        tap("Все серии · поиск")
        let follow = app.buttons["explorer.follow.СМП РСКГ"]
        XCTAssertTrue(follow.waitForExistence(timeout: 6))
        photo("series")
        follow.tap()
        XCTAssertEqual(follow.label, "Отписаться")
        XCTAssertTrue(app.navigationBars["Гоночные серии"].exists)
        tap("explorer.order")
        tap("Подписки сначала")
        tap("explorer.filters")
        let only = app.switches["explorer.onlyFollowed"].firstMatch
        XCTAssertTrue(only.waitForExistence(timeout: 5))
        only.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        photo("filters")
        tap("Готово")
        XCTAssertFalse(app.buttons["explorer.open.REC"].exists)
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("rskg\n")
        tap("explorer.open.СМП РСКГ")
        tap("series.next")
        tap("weekend.track")
        XCTAssertTrue(app.navigationBars["MRW"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Moscow Raceway"].exists)
        back("Кубок · Финал")
        back("СМП РСКГ")
        back("Гоночные серии")
        app.tabBars.buttons["Главная"].tap()
        app.tabBars.buttons["Обзор"].tap()
        XCTAssertEqual(field.value as? String, "rskg")
        XCTAssertTrue(app.buttons["Сбросить фильтры"].exists)
        XCTAssertTrue(app.buttons["explorer.order"].label.contains("Подписки"))
        follow.tap()
        XCTAssertTrue(app.staticTexts["Ничего не найдено"].waitForExistence(timeout: 5))
        photo("none")
        tap("Показать все")
        XCTAssertTrue(app.buttons["explorer.open.REC"].waitForExistence(timeout: 5))
    }

    func testTracks() {
        start()
        tap("Все автодромы")
        let star = app.buttons["explorer.follow.Moscow Raceway"]
        XCTAssertTrue(star.waitForExistence(timeout: 6))
        tap("explorer.order")
        tap("Ближайшие сначала")
        star.tap()
        XCTAssertEqual(star.label, "Отписаться")
        photo("tracks")
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("gp9\n")
        tap("explorer.open.Moscow Raceway")
        back("Автодромы")
        XCTAssertEqual(field.value as? String, "gp9")
        star.tap()
        XCTAssertEqual(star.label, "Подписаться")
    }

    func testEmpty() {
        start("empty")
        tap("Все серии · поиск")
        XCTAssertTrue(app.staticTexts["Нет чемпионатов"].waitForExistence(timeout: 6))
        back("Обзор")
        tap("Все автодромы")
        XCTAssertTrue(app.staticTexts["Нет автодромов"].waitForExistence(timeout: 6))
    }

    func testLargeText() {
        start(large: true)
        tap("Все серии · поиск")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "открытыми колёсами")).firstMatch
        for _ in 0..<4 {
            if row.exists && row.isHittable && row.frame.midY < app.frame.height - 150 { break }
            app.swipeUp()
        }
        XCTAssertTrue(row.isHittable)
        let toolbar = app.buttons["explorer.filters"]
        XCTAssertFalse(toolbar.exists && toolbar.isHittable)
        photo("large")
        let position = row.frame.midY
        row.tap()
        back("Гоночные серии")
        XCTAssertEqual(position, row.frame.midY, accuracy: 10)
        app.tabBars.buttons["Главная"].tap()
        app.tabBars.buttons["Обзор"].tap()
        XCTAssertEqual(position, row.frame.midY, accuracy: 10)
    }
}
