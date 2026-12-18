import XCTest

final class FloodlightUITests: XCTestCase {
    @MainActor
    func testTorrentsOpensServerAndAllTabsAreReachable() {
        continueAfterFailure = false
        let app = launchServerFixture("--server-ui-empty")

        XCTAssertTrue(app.staticTexts["torrents-title"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["brand-wordmark"].value as? String, "No server")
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
        let app = launchServerFixture("--server-ui-empty")
        app.tabBars.buttons["Server"].tap()
        app.buttons["server-add"].tap()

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
        XCTAssertEqual(app.staticTexts["server-title"].label, "Add Server")
        XCTAssertEqual(app.staticTexts["server-result"].label, "Unencrypted connection canceled.")

        let cancelEditor = app.buttons["server-cancel"]
        reveal(cancelEditor, in: app)
        cancelEditor.tap()
        XCTAssertTrue(app.buttons["server-add"].exists)
        XCTAssertFalse(url.exists)
    }

    @MainActor
    func testEmptyServerCanOpenAndCancelAdd() {
        continueAfterFailure = false
        let app = launchServerFixture("--server-ui-empty")
        app.tabBars.buttons["Server"].tap()

        let add = app.buttons["server-add"]
        XCTAssertEqual(app.staticTexts["server-title"].label, "Server")
        XCTAssertGreaterThanOrEqual(add.frame.height, 44)
        XCTAssertFalse(app.textFields["server-url"].exists)

        add.tap()
        XCTAssertEqual(app.staticTexts["server-title"].label, "Add Server")
        XCTAssertTrue(app.textFields["server-url"].exists)
        XCTAssertTrue(app.textFields["server-name"].exists)
        XCTAssertFalse(app.buttons["server-forget"].exists)
        let cancel = app.buttons["server-cancel"]
        reveal(cancel, in: app)
        cancel.tap()
        XCTAssertTrue(add.exists)
        XCTAssertFalse(app.textFields["server-url"].exists)
    }

    @MainActor
    func testSavedServerOpensReadOnlyAndCancelRestoresCommittedDraft() {
        continueAfterFailure = false
        let app = launchServerFixture("--server-ui-saved")
        app.tabBars.buttons["Server"].tap()

        let url = app.textFields["server-url"]
        let name = app.textFields["server-name"]
        let password = app.secureTextFields["server-password"]
        let edit = app.buttons["server-edit"]
        let savedURL = "https://studio.example.test:8112/deluge"
        let header = app.descendants(matching: .any)["brand-server-status"]

        XCTAssertTrue(app.descendants(matching: .any)["server-card"].exists)
        XCTAssertEqual(app.staticTexts["server-profile-name"].label, "Studio Deluge")
        XCTAssertEqual(app.staticTexts["server-profile-url"].label, savedURL)
        XCTAssertEqual(header.label, "Studio Deluge")
        XCTAssertTrue(["Connection saved", "Connection needs attention"].contains(header.value as? String ?? ""))
        XCTAssertFalse(url.exists)
        XCTAssertFalse(password.exists)
        XCTAssertGreaterThanOrEqual(edit.frame.height, 44)
        XCTAssertEqual(edit.frame.width, app.scrollViews.firstMatch.frame.width - 64, accuracy: 2)

        edit.tap()
        XCTAssertEqual(app.staticTexts["server-title"].label, "Edit Server")
        XCTAssertEqual(url.value as? String, savedURL)
        XCTAssertEqual(name.value as? String, "Studio Deluge")
        XCTAssertEqual(password.value as? String, "Deluge Web password")
        XCTAssertTrue(app.staticTexts["Leave blank to keep the saved password."].exists)
        XCTAssertEqual(app.buttons["server-forget"].label, "Forget Server")

        password.tap()
        password.typeText("unsaved")
        let cancel = app.buttons["server-cancel"]
        reveal(cancel, in: app)
        cancel.tap()

        XCTAssertTrue(edit.exists)
        XCTAssertEqual(app.staticTexts["server-profile-url"].label, savedURL)
        edit.tap()
        XCTAssertEqual(password.value as? String, "Deluge Web password")
        XCTAssertEqual(name.value as? String, "Studio Deluge")
    }

    @MainActor
    func testSaveNameUpdatesServerCardAndSharedHeader() {
        continueAfterFailure = false
        let app = launchServerFixture("--server-ui-saved")
        app.tabBars.buttons["Server"].tap()
        app.buttons["server-edit"].tap()

        let name = app.textFields["server-name"]
        reveal(name, in: app)
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Studio Deluge".count))
        name.typeText("Home Media")

        let header = app.descendants(matching: .any)["brand-server-status"]
        XCTAssertEqual(header.label, "Studio Deluge")
        let save = app.buttons["server-save-name"]
        reveal(save, in: app)
        save.tap()

        let cardName = app.staticTexts["server-profile-name"]
        XCTAssertTrue(cardName.waitForExistence(timeout: 5))
        XCTAssertEqual(cardName.label, "Home Media")
        XCTAssertEqual(header.label, "Home Media")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertEqual(header.label, "Home Media")
    }

    @MainActor
    func testServerTransitionsReturnToTopAtMaximumDynamicType() {
        continueAfterFailure = false
        let app = launchServerFixture(
            "--server-ui-saved", failFirstRead: true,
            additionalArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        )
        app.tabBars.buttons["Server"].tap()

        let title = app.staticTexts["server-title"]
        let scrollView = app.scrollViews.firstMatch
        let top = title.frame.minY
        let retry = app.buttons["server-retry"]
        XCTAssertFalse(retry.isHittable)
        reveal(retry, in: app)
        retry.tap()
        XCTAssertTrue(app.staticTexts["server-profile-name"].isHittable)
        XCTAssertEqual(title.frame.minY, top, accuracy: 2)

        let edit = app.buttons["server-edit"]
        XCTAssertFalse(edit.isHittable)
        reveal(edit, in: app)
        edit.tap()
        XCTAssertEqual(title.label, "Edit Server")
        XCTAssertEqual(title.frame.minY, top, accuracy: 2)
        XCTAssertTrue(app.textFields["server-url"].isHittable)

        let cancel = app.buttons["server-cancel"]
        reveal(cancel, in: app)
        cancel.tap()
        XCTAssertEqual(title.label, "Server")
        XCTAssertEqual(title.frame.minY, top, accuracy: 2)
        XCTAssertTrue(scrollView.frame.intersects(app.staticTexts["server-profile-name"].frame))
    }

    @MainActor
    func testRetryReadsSavedProfile() {
        checkRetry(seed: "--server-ui-saved", expectedButton: "server-edit")
    }

    @MainActor
    func testRetryWithMissingProfileOpensEmptyState() {
        checkRetry(seed: "--server-ui-empty", expectedButton: "server-add")
    }

    @MainActor
    private func checkRetry(seed: String, expectedButton: String) {
        continueAfterFailure = false
        let app = launchServerFixture(seed, failFirstRead: true)
        app.tabBars.buttons["Server"].tap()
        let retry = app.buttons["server-retry"]
        let header = app.descendants(matching: .any)["brand-server-status"]

        XCTAssertEqual(header.value as? String, "Saved connection unavailable")
        XCTAssertTrue(app.staticTexts["Saved connection unavailable"].exists)
        XCTAssertTrue(app.staticTexts["server-result"].label.contains("Keychain"))
        XCTAssertFalse(app.buttons["server-edit"].exists)
        XCTAssertFalse(app.buttons["server-add"].exists)
        XCTAssertFalse(app.buttons["server-forget"].exists)
        XCTAssertGreaterThanOrEqual(retry.frame.height, 44)
        retry.tap()

        XCTAssertTrue(app.buttons[expectedButton].waitForExistence(timeout: 5))
        XCTAssertFalse(retry.exists)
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
    private func launchServerFixture(
        _ seed: String, failFirstRead: Bool = false, additionalArguments: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [seed] + additionalArguments
        if failFirstRead { app.launchArguments.append("--server-ui-fail-first-read") }
        app.launch()
        return app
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
