import XCTest

final class RestoreUITests: XCTestCase {
    func testRestoreFromWindows() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // XCTest reinstalls the app. Wait for the macOS test fixture to grant
        // Photos access to that installation before its first authorization query.
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("archive-review-test-permission")
        try Data().write(to: marker)
        let ready = marker.appendingPathExtension("ready")
        let permission = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: ready.path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [permission], timeout: 90), .completed)
        app.launch()
        let toggle = app.switches["enableUSBRestores"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 40), app.debugDescription)
        if toggle.value as? String != "1" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let imported = app.staticTexts["Restored hidden-fixture.mov to Hidden."]
        XCTAssertTrue(imported.waitForExistence(timeout: 90), app.debugDescription)
        let positive = NSPredicate(format: "label BEGINSWITH[c] %@ OR label == %@", "Delete", "Allow")
        let systemButton = springboard.alerts.buttons.matching(positive).firstMatch
        let appButton = app.alerts.buttons.matching(positive).firstMatch
        let confirmation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            systemButton.exists || appButton.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmation], timeout: 60), .completed, springboard.debugDescription)
        (systemButton.exists ? systemButton : appButton).tap()
        // The show command may hand off to Photos or show the exact video here.
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        func checkVideo(_ number: Int) {
            let preview = app.staticTexts["Video \(number) of 2"]
            let presented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                photos.state == .runningForeground || preview.exists
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 60), .completed)
            if photos.wait(for: .runningForeground, timeout: 4) { app.activate() }
            XCTAssertTrue(preview.waitForExistence(timeout: 30), app.debugDescription)
        }
        checkVideo(1)
        app.buttons["Next video"].tap()
        checkVideo(2)
        XCTAssertFalse(app.buttons["Next video"].isEnabled)
    }
}
