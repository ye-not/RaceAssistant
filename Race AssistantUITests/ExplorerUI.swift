import XCTest

@MainActor
final class ExplorerUI: XCTestCase {
    private let app = XCUIApplication()
    private func start(_ mode: String = "catalog", large: Bool = false) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment = ["RA_UI_FUTURE_STAGES": "0", "RA_UI_WEEKEND": "1", "RA_UI_EXPLORER": mode, "RA_UI_NO_PATH": "1"]
        if mode == "map", app.launchArguments.last == "light" {
            app.launchEnvironment.removeValue(forKey: "RA_UI_NO_PATH")
        }
        if large {
            app.launchEnvironment["RA_UI_EXPLORER_SCROLL"] = "1"
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        }
        if name.contains("testOfficialLinks") {
            app.launchEnvironment["RA_UI_LINKS"] = """
            {"schemaVersion":1,"complete":true,"count":1,"links":[{"id":"circuit:b6473362-0f02-49e7-a157-6bd861107e9e","revision":1,"timing":"https://example.org/timing","stream":null}]}
            """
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

    func testOfficialLinks() {
        start()
        tap("Все серии · поиск")
        tap("explorer.open.СМП РСКГ")
        for screen in ["series-links", "stage-links"] {
            if screen == "stage-links" { tap("series.next") }
            for id in ["official.timing","official.stream"] {
                let item = app.descendants(matching: .any)[id].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 6))
                if !item.isHittable { app.swipeUp() }
                if screen == "stage-links" { XCTAssertTrue(item.label.contains("От чемпионата"), item.label) }
            }
            photo(screen)
        }
        tap("weekend.track")
        let links = app.descendants(matching: .any)
        XCTAssertTrue(links["official.timing"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(links["official.stream"].firstMatch.exists)
        photo("track-links")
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

extension ExplorerUI {
    func testMotorsportMap() {
        tryMap(theme: "light")
    }

    func testDarkMap() {
        tryMap(theme: "dark")
    }

    private func tryMap(theme: String) {
        app.launchArguments += ["-appearance", theme]
        start("map")
        tap("Все автодромы")
        tap("Карта")
        let cluster = app.descendants(matching: .any)["map.cluster"].firstMatch
        XCTAssertTrue(cluster.waitForExistence(timeout: 12))
        let clusters = app.otherElements.matching(identifier: "map.cluster")
        guard let visible = clusters.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            XCTFail("No visible cluster")
            return
        }
        let fit = app.buttons["map.fit"].firstMatch
        func width() -> Int { Int((fit.value as? String ?? "").filter { $0.isNumber }) ?? 0 }
        let initialValue = fit.value as? String ?? ""
        let world = width()
        photo(theme + "-clusters")
        visible.tap()
        let changed = NSPredicate(format: "value != %@", initialValue)
        let zoomed = XCTNSPredicateExpectation(predicate: changed, object: fit)
        XCTAssertEqual(XCTWaiter.wait(for: [zoomed], timeout: 8), .completed, "width \(world) → \(width())")
        photo(theme + "-zoom")
        XCTAssertGreaterThan(width(), 0)
        XCTAssertLessThan(width(), world)
        let pin = app.descendants(matching: .any)["map.track.Moscow Raceway"].firstMatch
        let zoomWidth = width()
        tap("Список")
        tap("Карта")
        XCTAssertEqual(width(), zoomWidth)
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("gp9\n")
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        pin.tap()
        let star = app.buttons["explorer.follow.Moscow Raceway"].firstMatch
        XCTAssertTrue(star.waitForExistence(timeout: 8))
        star.tap()
        XCTAssertEqual(star.label, "Отписаться")
        XCTAssertTrue(app.buttons["map.event"].firstMatch.waitForExistence(timeout: 5))
        photo(theme + "-card")
        tap("Список")
        XCTAssertEqual(search.value as? String, "gp9")
        XCTAssertEqual(star.label, "Отписаться")
        tap("Карта")
        XCTAssertTrue(app.buttons["map.event"].firstMatch.waitForExistence(timeout: 5))
        star.tap()
        XCTAssertEqual(star.label, "Подписаться")
        tap("explorer.filters")
        XCTAssertTrue(app.segmentedControls["eventFilter"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["СМП РСКГ"].firstMatch.waitForExistence(timeout: 5))
        photo(theme + "-mapfilters")
        tap("СМП РСКГ")
        tap("Тесты")
        tap("Готово")
        XCTAssertTrue(app.staticTexts["Ничего не найдено"].waitForExistence(timeout: 6))
        tap("explorer.filters")
        tap("Сбросить фильтры")
        tap("Готово")
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        pin.tap()
        tap("map.event")
        XCTAssertTrue(app.navigationBars["Кубок · Финал"].waitForExistence(timeout: 6))
        back("Автодромы")
        tap("explorer.open.Moscow Raceway")
        back("Автодромы")
        search.tap()
        search.buttons.firstMatch.tap()
        search.typeText("bez koordinat\n")
        XCTAssertTrue(app.staticTexts["Нет координат"].waitForExistence(timeout: 6))
        tap("К списку")
        XCTAssertTrue(app.buttons["explorer.open.Без координат"].waitForExistence(timeout: 5))
    }
}
