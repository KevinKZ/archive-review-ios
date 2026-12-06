import XCTest

final class RestoreUITests: XCTestCase {
    func testRestoreFromWindows() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let toggle = app.switches["enableUSBRestores"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 40), app.debugDescription)
        if toggle.value as? String != "1" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@",
            ["Allow Full Access", "Allow Access to All Photos", "Allow", "OK"])).firstMatch
        if allow.waitForExistence(timeout: 15) { allow.tap() }
        let imported = app.staticTexts["Restored hidden-fixture.mov to Hidden."]
        XCTAssertTrue(imported.waitForExistence(timeout: 90), app.debugDescription)
    }
}
