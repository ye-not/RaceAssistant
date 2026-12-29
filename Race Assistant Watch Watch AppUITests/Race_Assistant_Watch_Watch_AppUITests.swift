//
//  Race_Assistant_Watch_Watch_AppUITests.swift
//  Race Assistant Watch Watch AppUITests
//
//  Created by Petr on 22.08.2026.
//

import XCTest

final class Race_Assistant_Watch_Watch_AppUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}

extension Race_Assistant_Watch_Watch_AppUITests {
    @MainActor
    func testForegroundPhoneRefresh() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RA_WATCH_PAIR"] == "1")
        let app = XCUIApplication()
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.Carousel")
        for label in ["Не разрешать", "Don’t Allow", "Don't Allow"] {
            let deny = springboard.buttons[label].firstMatch
            if deny.exists { deny.tap(); break }
        }
        let stage = app.staticTexts["Кубок · Финал"].firstMatch
        XCTAssertTrue(stage.waitForExistence(timeout: 30), app.debugDescription)
        let button = app.buttons["Обновить"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        for _ in 0..<5 where !button.isHittable { app.swipeUp() }
        let stamp = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Снимок:")).firstMatch
        let previous = stamp.exists ? stamp.label : ""
        button.tap()
        let result = app.staticTexts["Расписание получено"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(stamp.waitForExistence(timeout: 5))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", previous), object: stamp)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 8), .completed)
    }
}
