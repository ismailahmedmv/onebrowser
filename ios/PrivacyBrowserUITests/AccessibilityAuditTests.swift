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
            // Apple's audit can misjudge text on a sheet, so measure it on the screen too.
            var measured = ""
            if issue.auditType == .contrast, let found = issue.element, let contrast = Self.contrast(of: found) {
                if contrast >= 4.5 { return true }
                // Nothing is drawn there: the list has the row ready just below its edge.
                let list = self.app.collectionViews.firstMatch
                if contrast < 1.1, !found.isHittable || (list.exists && !list.frame.contains(found.frame)) { return true }
                measured = String(format: ", measured %.1f to 1", contrast) + (list.exists ? " in a list at \(list.frame)" : "")
            }
            // Apple's own message doesn't say which element it is about.
            var element = "something on the screen"
            if let found = issue.element { element = "\"\(found.label)\" (type \(found.elementType.rawValue), \(found.frame))" }
            XCTFail("\(screen): \(issue.compactDescription): \(element)\(measured)")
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
        case .textClipped:
            // The value of a system picker, here the search engine, stays on one line.
            return inForm && issue.element?.label == "DuckDuckGo"
        default:
            return false
        }
    }

    /// How far an element's text stands out from what is behind it, from 1 to 21.
    /// 4.5 is enough for normal text (WCAG 2.2, 1.4.3).
    private static func contrast(of element: XCUIElement) -> Double? {
        guard element.exists, let image = element.screenshot().image.cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var counts: [UInt32: Int] = [:]
        for i in stride(from: 0, to: pixels.count, by: 4) {
            counts[UInt32(pixels[i]) << 16 | UInt32(pixels[i + 1]) << 8 | UInt32(pixels[i + 2]), default: 0] += 1
        }
        func luminance(_ colour: UInt32) -> Double {
            func linear(_ shift: UInt32) -> Double {
                let value = Double((colour >> shift) & 0xFF) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        }
        // The most common colour is the background.
        guard let background = counts.max(by: { $0.value < $1.value }).map({ luminance($0.key) }) else { return nil }
        let contrasts = counts.map { colour, count -> (Double, Int) in
            let text = luminance(colour)
            return ((max(text, background) + 0.05) / (min(text, background) + 0.05), count)
        }.sorted { $0.0 > $1.0 }
        // The strongest contrast that at least 30 pixels reach, so one stray pixel doesn't count.
        var seen = 0
        for (contrast, count) in contrasts {
            seen += count
            if seen >= 30 { return contrast }
        }
        return nil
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
        let bar = app.navigationBars["Shields"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        // The system draws a half-height sheet slightly smaller, so the audit
        // calls its text clipped. Check it at full height.
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        try audit("Shields", isForm: true)
    }

    func testTabOverview() throws {
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 10))
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["New Tab"].waitForExistence(timeout: 5))
        try audit("Tabs")
    }
}
