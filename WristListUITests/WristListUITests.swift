import XCTest

final class WristListUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAttendanceComparisonReviewAndRelaunch() {
        let app = makeApp()
        launch(app)

        openEdition("EDC Las Vegas 2026", in: app)
        app.buttons["Log attendance"].tap()
        XCTAssertTrue(app.staticTexts["No. 1 in your personal rankings"].waitForExistence(timeout: 5))

        app.buttons["Write a review"].tap()
        let notes = app.descendants(matching: .any).matching(identifier: "review-notes").firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.tap()
        notes.typeText("Underworld at cosmicMEADOW")
        app.buttons["Save review"].tap()
        XCTAssertTrue(app.staticTexts["Underworld at cosmicMEADOW"].waitForExistence(timeout: 5))

        app.buttons["Edit review"].tap()
        let sets = app.descendants(matching: .any).matching(identifier: "review-favorite-sets").firstMatch
        XCTAssertTrue(sets.waitForExistence(timeout: 5))
        sets.tap()
        sets.typeText("Underworld")
        app.buttons["Save review"].tap()
        XCTAssertTrue(app.staticTexts["Favorite sets · Underworld"].waitForExistence(timeout: 5))

        app.terminate()
        launch(app)
        openEdition("Beyond Wonderland SoCal 2026", in: app)
        app.buttons["Log attendance"].tap()
        let skip = app.buttons["Skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        XCTAssertTrue(app.staticTexts["No. 2 in your personal rankings"].waitForExistence(timeout: 5))
        app.buttons["Compare editions"].tap()
        let choice = app.buttons["comparison-current"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        app.buttons["Save placement"].tap()
        XCTAssertTrue(app.staticTexts["No. 1 in your personal rankings"].waitForExistence(timeout: 5))

        app.terminate()
        launch(app)
        openEdition("EDC Las Vegas 2026", in: app)
        XCTAssertTrue(app.staticTexts["No. 2 in your personal rankings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Underworld at cosmicMEADOW"].exists)
        app.buttons["Delete review"].tap()
        let confirm = app.buttons["Delete review permanently"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["Write a review"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No. 2 in your personal rankings"].exists)
    }

    @MainActor
    func testSavedStatusPersistsForTheSelectedWeekend() {
        let app = makeApp()
        launch(app)
        openEdition("Coachella 2027", in: app, detail: "Weekend 1")
        let status = app.descendants(matching: .any).matching(identifier: "edition-status").firstMatch
        if app.buttons["Save edition"].exists {
            XCTAssertFalse(app.buttons["Log attendance"].exists)
            app.buttons["Save edition"].tap()
        } else {
            status.tap()
            app.buttons["Saved"].tap()
        }
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        app.terminate()
        launch(app)
        openEdition("Coachella 2027", in: app, detail: "Weekend 1")
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        #if os(macOS)
        // SwiftUI exposes the menu button's caption as its title on Mac.
        XCTAssertTrue(status.debugDescription.contains("title: 'Saved'"))
        #else
        XCTAssertEqual(status.label, "Saved")
        #endif
    }

    @MainActor
    func testCommunityAccountSyncAcrossStores() async throws {
        let address = "http://127.0.0.1:18765"
        let endpoint = try XCTUnwrap(URL(string: address + "/v1/action"))
        var probe = URLRequest(url: endpoint, timeoutInterval: 2)
        probe.httpMethod = "POST"
        probe.setValue("application/json", forHTTPHeaderField: "Content-Type")
        probe.httpBody = Data(#"{"action":"catalog"}"#.utf8)
        guard let (_, response) = try? await URLSession.shared.data(for: probe),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw XCTSkip("Start the isolated loopback backend on port 18765 to run community integration tests.")
        }

        let app = makeApp()
        app.launchEnvironment["WRISTLIST_API_URL"] = address
        let handle = "qa_" + UUID().uuidString.prefix(12).replacingOccurrences(of: "-", with: "").lowercased()
        let password = "wristlist-test-password"
        launch(app)
        openEdition("EDC Las Vegas 2026", in: app)
        app.buttons["Log attendance"].tap()
        XCTAssertTrue(app.staticTexts["No. 1 in your personal rankings"].waitForExistence(timeout: 8))
        openCommunity(app, handle: handle, password: password, registering: true)
        let sync = app.buttons["community-sync-journal"]
        XCTAssertTrue(sync.waitForExistence(timeout: 8), app.debugDescription)
        sync.tap()
        app.buttons["Start sync"].tap()
        XCTAssertTrue(app.staticTexts["Journal synced to your account."].waitForExistence(timeout: 12))
        app.buttons["Sign out"].tap()
        let signIn = app.buttons["community-open-authentication"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 12), String(app.debugDescription.prefix(6500)))

        app.terminate()
        app.launchEnvironment["WRISTLIST_UI_TEST_STORE"] = UUID().uuidString
        launch(app)
        openCommunity(app, handle: handle, password: password, registering: false)
        XCTAssertTrue(sync.waitForExistence(timeout: 8), app.debugDescription)
        sync.tap()
        app.buttons["Start sync"].tap()
        XCTAssertTrue(app.staticTexts["Account journal restored to this device."].waitForExistence(timeout: 12))
        app.buttons["Sign out"].tap()
        XCTAssertTrue(signIn.waitForExistence(timeout: 12), String(app.debugDescription.prefix(6500)))
        openTab("My Festivals", in: app)
        let edition = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "Rank 1", "EDC Las Vegas 2026"
        )).firstMatch
        XCTAssertTrue(edition.waitForExistence(timeout: 8), "Restored edition missing from personal rankings")
    }

    @MainActor
    private func openCommunity(_ app: XCUIApplication, handle: String, password: String, registering: Bool,
                               file: StaticString = #filePath, line: UInt = #line) {
        openTab("Friends", in: app, file: file, line: line)
        let authentication = app.buttons["community-open-authentication"]
        XCTAssertTrue(authentication.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
        authentication.tap()
        if registering {
            let mode = app.descendants(matching: .any).matching(identifier: "Create account").firstMatch
            XCTAssertTrue(mode.waitForExistence(timeout: 8), file: file, line: line)
            #if os(macOS)
            mode.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            #else
            mode.tap()
            #endif
            let name = app.textFields["community-display-name"]
            XCTAssertTrue(name.waitForExistence(timeout: 8), "Create account form did not open", file: file, line: line)
            name.tap()
            name.typeText("WristList QA")
        }
        let username = app.textFields["community-username"]
        XCTAssertTrue(username.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
        username.tap()
        username.typeText(handle)
        let passwordField = app.secureTextFields["community-password"]
        passwordField.tap()
        if !registering {
            let incorrectPassword = "intentionally-wrong-password"
            passwordField.typeText(incorrectPassword)
            submitAuthentication(in: app, from: passwordField)
            let message = app.staticTexts["Username or password is incorrect."]
            XCTAssertTrue(message.waitForExistence(timeout: 12), file: file, line: line)
            app.buttons["OK"].tap()
            passwordField.tap()
            #if os(macOS)
            app.typeKey("a", modifierFlags: .command)
            #else
            passwordField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: incorrectPassword.count))
            #endif
        }
        passwordField.typeText(password)
        submitAuthentication(in: app, from: passwordField)
        let settings = app.descendants(matching: .any).matching(identifier: "community-account-settings").firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
        settings.tap()
    }

    @MainActor
    private func submitAuthentication(in app: XCUIApplication, from passwordField: XCUIElement) {
        #if os(iOS)
        passwordField.typeText(XCUIKeyboardKey.return.rawValue)
        #else
        app.buttons["community-submit-authentication"].tap()
        #endif
    }

    @MainActor
    private func openTab(_ title: String, in app: XCUIApplication,
                         file: StaticString = #filePath, line: UInt = #line) {
        #if os(macOS)
        let tab = app.outlineRows.containing(.staticText, identifier: title).firstMatch
        #else
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        #endif
        XCTAssertTrue(tab.waitForExistence(timeout: 8), "Missing tab: \(title)", file: file, line: line)
        #if os(macOS)
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        #else
        tab.tap()
        #endif
    }

    @MainActor
    private func launch(_ app: XCUIApplication) {
        app.launch()
        #if os(macOS)
        if !app.windows.firstMatch.waitForExistence(timeout: 5) {
            app.activate()
            app.typeKey("n", modifierFlags: .command)
        }
        #endif
    }

    @MainActor
    private func makeApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["WRISTLIST_UI_TEST_STORE"] = UUID().uuidString
        return app
    }

    @MainActor
    private func openEdition(_ search: String, in app: XCUIApplication, detail: String? = nil,
                             file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields["edition-search"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), file: file, line: line)
        field.tap()
        field.typeText(search + "\n")
        let title = detail.map { "\(search) · \($0)" } ?? search
        let name = NSPredicate(format: "label CONTAINS %@", title)
        let row = app.buttons.matching(name).firstMatch
        let text = app.staticTexts.matching(name).firstMatch
        if row.waitForExistence(timeout: 3) {
            row.tap()
        } else {
            XCTAssertTrue(text.waitForExistence(timeout: 5), file: file, line: line)
            text.tap()
        }
        XCTAssertTrue(app.staticTexts["edition-title"].waitForExistence(timeout: 5), file: file, line: line)
    }
}
