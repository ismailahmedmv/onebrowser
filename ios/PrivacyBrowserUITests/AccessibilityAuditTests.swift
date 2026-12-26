import XCTest

/// Xcode's accessibility audit (the checks behind Accessibility Inspector)
/// on the main screens: labels, contrast, hit regions, Dynamic Type,
/// clipped text. Run for every major release by tools/release/check.sh.
/// A failure names the element and the problem. Web pages aren't audited:
/// their accessibility belongs to the site.
final class AccessibilityAuditTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-resetForUITests"]
        app.launch()
    }

    private func audit(_ screen: String) throws {
        try app.performAccessibilityAudit { issue in
            // Elements inside a web view belong to the page, not the app.
            if let element = issue.element, element.elementType == .webView { return true }
            // Apple's own message doesn't say which element it is about.
            var element = "something on the screen"
            if let found = issue.element { element = "\"\(found.label)\" (type \(found.elementType.rawValue), \(found.frame))" }
            XCTFail("\(screen): \(issue.compactDescription): \(element)")
            return true
        }
    }

    func testStartPage() throws {
        XCTAssertTrue(app.staticTexts["One Browser"].waitForExistence(timeout: 10))
        try audit("Start page")
    }

    func testSettings() throws {
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 10))
        app.buttons["More"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        try audit("Settings")
    }

    func testShields() throws {
        XCTAssertTrue(app.buttons["Shields are on"].waitForExistence(timeout: 10))
        app.buttons["Shields are on"].tap()
        XCTAssertTrue(app.navigationBars["Shields"].waitForExistence(timeout: 5))
        try audit("Shields")
    }

    func testTabOverview() throws {
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 10))
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["New Tab"].waitForExistence(timeout: 5))
        try audit("Tabs")
    }
}
