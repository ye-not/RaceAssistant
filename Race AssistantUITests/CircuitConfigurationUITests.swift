import XCTest

final class CircuitConfigurationUITests: XCTestCase {
    @MainActor override func setUp() {
        super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testZeroOneAndTwoConfigurations() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let circuit = "000-" + String(UUID().uuidString.prefix(8))
        app.launch()

        app.tabBars.buttons["Обзор"].tap()
        let catalog = app.buttons["Все автодромы"]
        for _ in 0..<8 {
            if catalog.exists && catalog.isHittable { break }
            app.swipeUp()
        }
        catalog.tap()
        let bar = app.navigationBars["Автодромы"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.buttons["plus"].tap()

        let name = app.textFields["Название"]
        let save = app.buttons["Сохранить"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(circuit)
        save.tap()
        let track = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", circuit)).firstMatch
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(circuit + "\n")
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.tap()

        let add = app.buttons["Добавить конфигурацию"]
        func row(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        }
        func addConfiguration(_ title: String) {
            add.tap()
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.tap()
            name.typeText(title)
            let length = app.textFields["Длина, метры"]
            length.tap()
            length.typeText("1500")
            save.tap()
            XCTAssertTrue(add.waitForExistence(timeout: 5))
        }

        // No configurations: adding must be available.
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(row("RouteOne").exists)
        addConfiguration("RouteOne")

        // One configuration: open the saved row and change its name.
        let first = row("RouteOne")
        XCTAssertTrue(first.waitForExistence(timeout: 5), "Single configuration must be accessible")
        first.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "RouteOne")
        name.doubleTap()
        name.typeText("RouteEdited")
        XCTAssertEqual(name.value as? String, "RouteEdited")
        save.tap()
        let edited = row("RouteEdited")
        XCTAssertTrue(edited.waitForExistence(timeout: 5))

        // Multiple configurations: both rows remain independently editable.
        addConfiguration("RouteTwo")
        for title in ["RouteEdited", "RouteTwo"] {
            let item = row(title)
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.tap()
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.value as? String, title)
            app.buttons["Отмена"].tap()
        }
    }
}
