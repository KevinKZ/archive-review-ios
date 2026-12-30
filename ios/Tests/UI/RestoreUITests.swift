import XCTest

final class RestoreUITests: XCTestCase {
    func testRestoreFromWindows() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["Photo Shuttle"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Allow Photos access"].waitForExistence(timeout: 30))
        app.buttons["Allow Photos access"].tap()
        let toggle = app.switches["enableUSBRestores"].firstMatch

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let imported = app.staticTexts["Restored hidden-fixture.mov to Hidden."]
        let fullAccess = NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow Access to All Photos", "Allow", "OK"])
        let systemAccess = springboard.buttons.matching(fullAccess).firstMatch
        let appAccess = app.buttons.matching(fullAccess).firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            imported.exists || systemAccess.exists || appAccess.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 100), .completed, springboard.debugDescription)
        // A tap during the system alert's entrance animation can be ignored.
        // Do not open Settings until authorization has actually reached the app:
        // XCTest's default interruption handler would otherwise choose Don't Allow.
        let authorized = app.staticTexts["Full"]
        for _ in 0..<4 {
            if authorized.exists { break }
            if systemAccess.exists && systemAccess.isHittable { systemAccess.tap() }
            else if appAccess.exists && appAccess.isHittable { appAccess.tap() }
            if authorized.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(authorized.waitForExistence(timeout: 20), springboard.debugDescription)
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 20))
        app.buttons["Settings"].tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertEqual(app.switches["cloudDownloads"].firstMatch.value as? String, "1")
        XCTAssertEqual(app.switches["preserveHiddenOnRestore"].firstMatch.value as? String, "1")
        XCTAssertTrue(imported.waitForExistence(timeout: 90), app.debugDescription)
        app.buttons["Done"].tap()
        let positive = NSPredicate(format: "label BEGINSWITH[c] %@ OR label == %@", "Delete", "Allow")
        // The hosted simulator can stall while SpringBoard loads the video thumbnail.
        // Query the system button directly, scoped to the Photos confirmation alert.
        let deletion = NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "delete", "video")
        func confirmationButton(in host: XCUIApplication) -> XCUIElement {
            host.alerts.matching(deletion).firstMatch.descendants(matching: .button).matching(positive).firstMatch
        }
        let systemButton = confirmationButton(in: springboard)
        let appButton = confirmationButton(in: app)
        let confirmation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            systemButton.exists || appButton.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmation], timeout: 150), .completed, springboard.debugDescription)
        (systemButton.exists ? systemButton : appButton).tap()
        // The show command may hand off to Photos or show the exact video here.
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        func checkVideo(_ number: Int) {
            let preview = app.staticTexts["Video \(number) of 2"]
            let presented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                photos.state == .runningForeground || preview.exists
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 60), .completed)
            if photos.wait(for: .runningForeground, timeout: 4) {
                app.activate()
                // The first date search leaves the exact selection on the home screen.
                // Next video returns directly to the already presented preview.
                if number == 1 {
                    let selection = app.buttons["View Windows selection"]
                    XCTAssertTrue(selection.waitForExistence(timeout: 15), app.debugDescription)
                    selection.tap()
                }
            }
            XCTAssertTrue(preview.waitForExistence(timeout: 30), app.debugDescription)
        }
        checkVideo(1)
        app.buttons["Next video"].tap()
        checkVideo(2)
        XCTAssertFalse(app.buttons["Next video"].isEnabled)
    }
}
