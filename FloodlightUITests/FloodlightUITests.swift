import XCTest

final class FloodlightUITests: XCTestCase {
    @MainActor
    func testTorrentsOpensServerAndAllTabsAreReachable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["torrents-title"].exists)
        XCTAssertTrue(app.staticTexts["No server configured"].exists)
        let shortcut = app.buttons["server-status-shortcut"]
        reveal(shortcut, in: app)
        XCTAssertEqual(shortcut.label, "Set Up Server")
        XCTAssertGreaterThanOrEqual(shortcut.frame.height, 44)
        shortcut.tap()
        XCTAssertTrue(app.staticTexts["server-title"].exists)

        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["settings-title"].exists)
        XCTAssertTrue(app.staticTexts["About"].exists)
        XCTAssertTrue(app.staticTexts["Version"].exists)
        let version = app.staticTexts["about-version"]
        XCTAssertTrue(version.exists)
        XCTAssertNotNil(version.label.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression))
        let github = app.descendants(matching: .any)["about-github"]
        reveal(github, in: app)
        XCTAssertEqual(github.label, "GitHub")
        XCTAssertGreaterThanOrEqual(github.frame.height, 44)
        app.tabBars.buttons["Torrents"].tap()
        XCTAssertTrue(app.staticTexts["torrents-title"].exists)
        app.tabBars.buttons["Server"].tap()
        XCTAssertTrue(app.staticTexts["server-title"].exists)
    }

    @MainActor
    func testHTTPConfirmationCanBeCancelled() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Server"].tap()

        let url = app.textFields["server-url"]
        reveal(url, in: app)
        url.tap()
        url.typeText("http://example.local:8112/deluge")
        let password = app.secureTextFields["server-password"]
        reveal(password, in: app)
        password.tap()
        password.typeText("test-password")

        let save = app.buttons["server-save-test"]
        reveal(save, in: app)
        save.tap()
        let cancel = app.buttons["server-http-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["server-http-continue"].exists)
        reveal(cancel, in: app)
        cancel.tap()

        XCTAssertFalse(cancel.exists)
        XCTAssertEqual(url.value as? String, "http://example.local:8112/deluge")
        XCTAssertFalse(app.buttons["server-forget"].exists)
    }

    @MainActor
    func testAppearanceSelectionSurvivesRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Settings"].tap()

        let system = app.buttons["appearance-system"]
        let light = app.buttons["appearance-light"]
        let dark = app.buttons["appearance-dark"]
        reveal(system, in: app)
        system.tap()
        defer {
            if !system.isHittable, app.scrollViews.firstMatch.exists {
                app.scrollViews.firstMatch.swipeDown()
            }
            if system.isHittable {
                system.tap()
            }
        }
        XCTAssertTrue(system.isSelected)

        reveal(light, in: app)
        XCTAssertEqual(light.label, "Light")
        XCTAssertGreaterThanOrEqual(light.frame.height, 44)
        light.tap()
        XCTAssertTrue(light.isSelected)

        reveal(dark, in: app)
        XCTAssertEqual(dark.label, "Dark")
        XCTAssertGreaterThanOrEqual(dark.frame.height, 44)
        dark.tap()
        XCTAssertTrue(dark.isSelected)

        app.terminate()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        reveal(dark, in: app)
        XCTAssertTrue(dark.isSelected)
        XCTAssertFalse(system.isSelected)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews.firstMatch
        for _ in 0..<3 {
            if element.isHittable || !scrollView.exists {
                break
            }
            scrollView.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }
}
