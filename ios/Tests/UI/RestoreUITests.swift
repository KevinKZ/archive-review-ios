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
        let imported = app.staticTexts["Imported restore-fixture.mov into Photos."]
        XCTAssertTrue(imported.waitForExistence(timeout: 90), app.debugDescription)
    }
}
