import XCTest

@MainActor
final class GrandstandUI: XCTestCase {
    @MainActor override func setUp() {
        super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

  private func snapshot(_ name: String) {
    let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    photo.name = name
    photo.lifetime = .keepAlways
    add(photo)
  }

  func testFirstRender() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 20))
    XCTAssertTrue(app.tabBars.buttons["Моё"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.discipline"].waitForExistence(timeout: 10))
    snapshot("day-first")
  }

  func testTabsAndDay() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "2"
    app.launch()
    let tabs = app.tabBars.buttons
    XCTAssertTrue(tabs["Главная"].waitForExistence(timeout: 12))
    let today = "day." + String(Calendar.current.component(.weekday, from: .now))
    app.buttons[today].tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture-0-end"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    snapshot("day-selected")
    row.tap()
    XCTAssertTrue(app.navigationBars["Fixture-0-end"].waitForExistence(timeout: 5))
    tabs["Календарь"].tap()
    // Calendar restores the last selected mode across launches.
    let mode = app.buttons["calendar.week"]
    XCTAssertTrue(mode.waitForExistence(timeout: 5))
    if app.buttons["Следующий месяц"].exists { mode.tap() }
    XCTAssertTrue(app.buttons["Следующая неделя"].waitForExistence(timeout: 5))
    // The two future fixtures can be in the next week on Sunday.
    app.buttons["Следующая неделя"].tap()
    app.buttons["Следующая неделя"].tap()
    XCTAssertTrue(app.staticTexts["Этапов с такими условиями нет"].waitForExistence(timeout: 5))
    tabs["Обзор"].tap()
    app.buttons["Все серии · поиск"].tap()
    XCTAssertTrue(app.navigationBars["Гоночные серии"].waitForExistence(timeout: 8))
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("Prev")
    search.typeText("\n")
    tabs["Моё"].tap()
    app.buttons["Резервная копия"].tap()
    XCTAssertTrue(app.buttons["Сохранить в Файлы"].waitForExistence(timeout: 5))
    app.buttons["Готово"].tap()
    app.buttons["RATS · Тестовый чемпионат"].tap()
    XCTAssertTrue(app.buttons["rats.start"].waitForExistence(timeout: 5))
    app.buttons["Закрыть"].tap()
    tabs["Обзор"].tap()
    XCTAssertEqual(search.value as? String, "Prev")
    tabs["Календарь"].tap()
    XCTAssertTrue(app.staticTexts["Этапов с такими условиями нет"].waitForExistence(timeout: 5))
    tabs["Главная"].tap()
    XCTAssertTrue(app.navigationBars["Fixture-0-end"].waitForExistence(timeout: 5))
    app.navigationBars.buttons["BackButton"].firstMatch.tap()
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    app.navigationBars.buttons["BackButton"].firstMatch.tap()
    app.buttons["Следующая неделя"].tap()
    app.buttons[today].tap()
    XCTAssertTrue(app.staticTexts["В этот день соревнований нет"].waitForExistence(timeout: 5))
    snapshot("empty")
  }

  func testStageAndSeriesButtons() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "2"
    app.launch()
    for (prefix, title) in [("round.", "Fixture-1-end"), ("series.", "Preview")] {
      let item = app.buttons[prefix + "Fixture-1-end"]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      if !item.isHittable || item.frame.midY > app.frame.height - 110 { app.swipeUp() }
      item.tap()
      let detail = app.navigationBars[title]
      XCTAssertTrue(detail.waitForExistence(timeout: 6))
      detail.buttons["BackButton"].tap()
      XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 5))
    }
  }

  func testOfflineDayAndFilter() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["RA_UI_FUTURE_STAGES"] = "6"
    app.launchEnvironment["RA_UI_PERSONAL_DAY"] = "1"
    app.launchEnvironment["RA_UI_NO_PATH"] = "1"
    app.launch()
    XCTAssertTrue(app.staticTexts["Без сети · сохранённые данные"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons["feature.Кубок · Финал"].isHittable)
    snapshot("mine-offline")
    let today = "day." + String(Calendar.current.component(.weekday, from: .now))
    app.buttons[today].tap()
    for title in ["Кубок · Финал", "Fixture-0-end"] {
      let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title))
      XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 5))
      XCTAssertEqual(row.count, 1)
    }
    snapshot("day-multiple")
    app.navigationBars.buttons["BackButton"].firstMatch.tap()
    app.buttons["home.discipline"].tap()
    app.buttons["Картинг"].tap()
    let stage = app.buttons["round.Кубок · Этап 2"]
    XCTAssertTrue(stage.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["round.Fixture-1-end"].exists)
    app.swipeUp()
    let position = stage.frame.midY
    app.tabBars.buttons["Моё"].tap()
    XCTAssertTrue(app.buttons["Мой календарь"].waitForExistence(timeout: 5))
    snapshot("mine-subscribed")
    app.tabBars.buttons["Главная"].tap()
    XCTAssertTrue(stage.waitForExistence(timeout: 5))
    XCTAssertEqual(position, stage.frame.midY, accuracy: 10)
    XCTAssertFalse(app.buttons["round.Fixture-1-end"].exists)
    snapshot("filter")
  }

  func testCatalogScreens() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["RA_BUILD23_COPY"] == "1")
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.navigationBars["Race Assistant"].waitForExistence(timeout: 20))
    for (index, label) in ["Главная", "Календарь", "Обзор", "Моё"].enumerated() {
      app.tabBars.buttons[label].tap()
      XCTAssertTrue(app.tabBars.buttons[label].isSelected)
      snapshot("tab-\(index)")
    }
  }
}
