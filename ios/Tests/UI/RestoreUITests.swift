import XCTest

final class RestoreUITests: XCTestCase {
    func testRestoreFromWindows() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["Photo Shuttle"].waitForExistence(timeout: 30))
        // Check preferences before granting access starts the simulated sender.
        // check-restore.sh verifies both receipts and the actual Hidden and Favorite
        // flags in Photos. A later export can replace the transient restore banner.
        let toggle = app.switches["enableUSBRestores"].firstMatch
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 20))
        app.buttons["Settings"].tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertEqual(app.switches["cloudDownloads"].firstMatch.value as? String, "1")
        XCTAssertEqual(app.switches["preserveHiddenOnRestore"].firstMatch.value as? String, "1")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Allow Photos access"].waitForExistence(timeout: 30))
        app.buttons["Allow Photos access"].tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let fullAccess = NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow Access to All Photos", "Allow", "OK"])
        let systemAccess = springboard.buttons.matching(fullAccess).firstMatch
        let appAccess = app.buttons.matching(fullAccess).firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            systemAccess.exists || appAccess.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 100), .completed, springboard.debugDescription)
        // A tap during the system alert's entrance animation can be ignored.
        // Wait for authorization before continuing with the simulated commands.
        // XCTest's default interruption handler can otherwise choose Don't Allow.
        let authorized = app.staticTexts["Full"]
        for _ in 0..<4 {
            if authorized.exists { break }
            if systemAccess.exists && systemAccess.isHittable { systemAccess.tap() }
            else if appAccess.exists && appAccess.isHittable { appAccess.tap() }
            if authorized.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(authorized.waitForExistence(timeout: 20), springboard.debugDescription)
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
        let approve = systemButton.exists ? systemButton : appButton
        // The alert can appear in the accessibility tree before it accepts taps.
        // Keep this confined to the one simulator fixture's video deletion alert.
        for _ in 0..<3 {
            if !approve.exists { break }
            if approve.isHittable { approve.tap() }
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: approve)
            if XCTWaiter.wait(for: [dismissed], timeout: 8) == .completed { break }
        }
        XCTAssertFalse(approve.exists, springboard.debugDescription)
        // The show command may hand off to Photos or show the exact video here.
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        func checkVideo(_ number: Int) {
            let preview = app.staticTexts["Video \(number) of 2"]
            let selection = app.buttons["View Windows selection"]
            let presented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                photos.state == .runningForeground || preview.exists || (number == 1 && selection.exists)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 130), .completed, app.debugDescription)
            if photos.wait(for: .runningForeground, timeout: 6) { app.activate() }
            // The first date search leaves the exact selection on the home screen.
            // Next video returns directly to the already presented preview.
            if number == 1 && !preview.exists {
                XCTAssertTrue(selection.waitForExistence(timeout: 15), app.debugDescription)
                selection.tap()
            }
            XCTAssertTrue(preview.waitForExistence(timeout: 30), app.debugDescription)
        }
        checkVideo(1)
        app.buttons["Next video"].tap()
        checkVideo(2)
        XCTAssertFalse(app.buttons["Next video"].isEnabled)
    }
}
