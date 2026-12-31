import XCTest

/// Start-up, the main screens and back navigation. Only the address test
/// opens a page, and it checks the address, not the page, so it passes offline.
final class BrowserUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-resetForUITests"]
        app.launch()
    }

    private var addressField: XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS 'enter website'")).firstMatch
    }

    /// A row in Settings. Its label ends with its value, such as "Tor, Off".
    private func row(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    /// Rows further down don't exist until the list gets there.
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<10 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable, "\(element) isn't on the screen")
    }

    func testStartsOnTheStartPage() {
        XCTAssertTrue(app.staticTexts["One Browser"].waitForExistence(timeout: 10))
        XCTAssertTrue(addressField.exists)
        XCTAssertTrue(app.buttons["Shields are on"].exists)
        XCTAssertFalse(app.buttons["Back"].isEnabled)
        XCTAssertFalse(app.buttons["Forward"].isEnabled)
    }

    func testTypedAddressOpensOverHTTPS() {
        let field = addressField
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("example.com\n")
        let shown = NSPredicate(format: "value == 'example.com'")
        expectation(for: shown, evaluatedWith: field)
        waitForExpectations(timeout: 15)
        XCTAssertTrue(app.buttons["Secure connection"].exists || app.images["Secure connection"].exists)
    }

    func testSettingsOpensAndCloses() {
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 10))
        app.buttons["More"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Blocking"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["One Browser"].waitForExistence(timeout: 5))
    }

    func testShieldsSheetOpensAndCloses() {
        XCTAssertTrue(app.buttons["Shields are on"].waitForExistence(timeout: 10))
        app.buttons["Shields are on"].tap()
        XCTAssertTrue(app.navigationBars["Shields"].waitForExistence(timeout: 5))
        let counter = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "since you installed One Browser")).firstMatch
        XCTAssertTrue(counter.exists, "The blocked counter should use the app's name")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["One Browser"].waitForExistence(timeout: 5))
    }

    func testTabOverviewNewAndPrivateTabs() {
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 10))
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["New Tab"].waitForExistence(timeout: 5))
        app.buttons["New Tab"].tap()
        XCTAssertTrue(app.buttons["newTabRow"].waitForExistence(timeout: 5))
        app.buttons["newTabRow"].tap()
        XCTAssertTrue(app.staticTexts["One Browser"].waitForExistence(timeout: 5))

        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["privateChip"].waitForExistence(timeout: 5))
        app.buttons["privateChip"].tap()
        app.buttons["New Tab"].tap()
        XCTAssertTrue(app.buttons["newPrivateTab-direct"].waitForExistence(timeout: 5))
        app.buttons["newPrivateTab-direct"].tap()
        let privateField = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS 'privately'")).firstMatch
        XCTAssertTrue(privateField.waitForExistence(timeout: 5))
    }

    func testCreateTabGroup() {
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 10))
        app.buttons["Tabs"].tap()
        let found = app.buttons["New Tab Group"].waitForExistence(timeout: 5)
        sleep(20)
        let seen = app.buttons.allElementsBoundByIndex.map { "[\($0.label)|\($0.identifier)|\($0.frame)|\($0.isHittable)]" }.joined(separator: " ")
        let bars = app.navigationBars.allElementsBoundByIndex.map(\.debugDescription).joined(separator: "\n")
        XCTFail("LOOK found=\(found) later=\(app.buttons["New Tab Group"].exists) window=\(app.windows.firstMatch.frame) \(seen) BARS \(bars)")
        app.buttons["New Tab Group"].tap()
        let name = app.textFields["groupName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Work")
        app.buttons["Create"].tap()
        // The group's first tab opens.
        XCTAssertTrue(app.staticTexts["One Browser"].waitForExistence(timeout: 5))
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.staticTexts["Work"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Work options"].exists)
    }

    func testRelaunchDoesNotFreeze() {
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["One Browser"].waitForExistence(timeout: 10))
    }
    /// TestFlight build 1 crashed when scrolling a web page. Scroll a long page
    /// up and down, flick it, and turn the phone mid-scroll; the app must stay up.
    /// Needs the network.
    func testScrollingALongPageDoesNotCrash() {
        let field = addressField
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("en.wikipedia.org/wiki/Web_browser\n")
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 20))
        sleep(3)
        for _ in 0..<6 { page.swipeUp(velocity: .fast) }
        for _ in 0..<3 { page.swipeDown() }
        page.press(forDuration: 0.1, thenDragTo: app.buttons["Tabs"])
        XCUIDevice.shared.orientation = .landscapeLeft
        page.swipeUp(velocity: .fast)
        page.swipeUp()
        XCUIDevice.shared.orientation = .portrait
        page.swipeDown(velocity: .fast)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(page.exists)
    }

    /// Desktop mode switches both ways from the menu. Needs the network.
    func testDesktopModeToggles() {
        let field = addressField
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("example.com\n")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20))
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let first = isPad ? "Request Mobile Website" : "Request Desktop Website"
        let second = isPad ? "Request Desktop Website" : "Request Mobile Website"
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons[first].waitForExistence(timeout: 5))
        app.buttons[first].tap()
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons[second].waitForExistence(timeout: 5))
        app.buttons[second].tap()
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Waits for something. When it doesn't come, names it and says what is there.
    @discardableResult
    private func wait(_ element: XCUIElement, _ name: String) -> XCUIElement {
        if !element.waitForExistence(timeout: 10) {
            let there = app.buttons.allElementsBoundByIndex.prefix(40).map { "\($0.label) \($0.frame)" }
            XCTFail("\(name) didn't appear. Buttons on the screen: \(there.joined(separator: " | "))")
        }
        return element
    }

    /// Anything on the screen whose label contains the text. A row can be a
    /// button that reads out all of its texts.
    private func anything(saying text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Settings shows the network section, and a pasted link becomes a profile
    /// a tab can switch to. Works offline.
    func testAddProfileFromLinkAndUseIt() {
        app.buttons["More"].tap()
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"], "Settings")
        scrollTo(row("Tor"))
        XCTAssertTrue(row("Private DNS").exists, "Private DNS isn't in Settings")
        row("Country Profiles").tap()
        wait(app.navigationBars["Country Profiles"], "Country Profiles")
        wait(app.buttons["Add Profile"], "Add Profile").tap()
        wait(app.buttons["Paste a Link"], "The Add Profile menu").tap()
        let editor = wait(app.textViews["Links"], "The field for links")
        editor.tap()
        editor.typeText("socks5://user:pass@192.0.2.1:1080#Test Germany")
        app.navigationBars["Paste Links"].buttons["Add"].tap()
        XCTAssertTrue(app.navigationBars["Paste Links"].waitForNonExistence(timeout: 10), "The link wasn't accepted")
        wait(anything(saying: "Test Germany"), "The new profile")
        app.navigationBars["Country Profiles"].buttons.firstMatch.tap()
        wait(app.navigationBars["Settings"], "Settings, after going back,")
        app.navigationBars["Settings"].buttons["Done"].tap()

        wait(app.buttons["More"], "More").tap()
        wait(app.buttons["Profile: Direct"], "The tab's profile in the More menu").tap()
        let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Test Germany'")).firstMatch
        wait(choice, "The new profile in the More menu").tap()
        wait(app.staticTexts["One Browser"], "The start page")
        app.buttons["More"].tap()
        wait(app.buttons["Profile: Test Germany"], "The tab's new profile in the More menu")
    }
}
