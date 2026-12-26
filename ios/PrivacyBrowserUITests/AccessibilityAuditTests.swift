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

    private func audit(_ screen: String, isForm: Bool = false) throws {
        // Text that is still fading or sliding in fails the contrast check.
        Thread.sleep(forTimeInterval: 1.5)
        try app.performAccessibilityAudit { issue in
            // Elements inside a web view belong to the page, not the app.
            if let element = issue.element, element.elementType == .webView { return true }
            if self.isApples(issue, inForm: isForm) { return true }
            // Apple's own message doesn't say which element it is about.
            var element = "something on the screen"
            if let found = issue.element { element = "\"\(found.label)\" (type \(found.elementType.rawValue), \(found.frame))" }
            XCTFail("\(screen): \(issue.compactDescription): \(element)")
            return true
        }
    }

    /// Some of Apple's own controls and colours don't pass Apple's audit. The app
    /// keeps them, because they follow the person's settings, such as Increase
    /// Contrast.
    private func isApples(_ issue: XCUIAccessibilityAuditIssue, inForm: Bool) -> Bool {
        switch issue.auditType {
        case .dynamicType:
            // Buttons in bars and values in lists grow, but not to the largest sizes.
            return issue.compactDescription.contains("partially")
        case .contrast:
            // No element: the status bar, or the glass behind a bar.
            guard let element = issue.element else { return true }
            // The grey of explanations and values in a form, and the red of a button in a bar.
            return (inForm && issue.compactDescription.contains("nearly")) || element.label == "Close All"
        default:
            return false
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
        try audit("Settings", isForm: true)
    }

    func testShields() throws {
        XCTAssertTrue(app.buttons["Shields are on"].waitForExistence(timeout: 10))
        app.buttons["Shields are on"].tap()
        XCTAssertTrue(app.navigationBars["Shields"].waitForExistence(timeout: 5))
        try audit("Shields", isForm: true)
    }

    func testTabOverview() throws {
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 10))
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["New Tab"].waitForExistence(timeout: 5))
        try audit("Tabs")
    }
}
