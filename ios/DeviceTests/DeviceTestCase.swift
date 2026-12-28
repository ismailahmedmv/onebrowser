import XCTest

/// What the tests on a real iPhone share. They use the app as a person would,
/// on public pages, and keep a screenshot and a note of what they saw.
/// They need the network. Notes never hold the phone's own address.
class DeviceTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        launch(reset: true)
        // The settings are fresh, but tabs an earlier test left come back.
        if !onStartPage(wait: 8) { clearEverything() }
    }

    func launch(reset: Bool) {
        app.launchArguments = reset ? ["-resetForUITests"] : []
        app.launch()
    }

    // MARK: - Evidence

    func note(_ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = "note"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - The app's own controls

    /// The app's own button, not one with the same name on the web page: the
    /// app's bar is below the page.
    func button(_ name: String) -> XCUIElement {
        let all = app.buttons.matching(NSPredicate(format: "label == %@", name))
        guard all.count > 1 else { return all.firstMatch }
        return all.allElementsBoundByIndex.max { $0.frame.maxY < $1.frame.maxY } ?? all.firstMatch
    }

    @discardableResult
    func wait(_ element: XCUIElement, _ name: String, _ seconds: TimeInterval = 10,
              file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !element.waitForExistence(timeout: seconds) {
            shot("missing: \(name)")
            let there = app.buttons.allElementsBoundByIndex.prefix(40).map(\.label).joined(separator: " | ")
            XCTFail("\(name) didn't appear. Buttons: \(there)", file: file, line: line)
        }
        return element
    }

    var addressField: XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS 'enter website'")).firstMatch
    }

    var addressShown: String { addressField.value as? String ?? "" }

    func onStartPage(wait seconds: TimeInterval = 10) -> Bool {
        app.staticTexts["Ads and trackers are blocked on every site."].waitForExistence(timeout: seconds)
    }

    /// Picks something from the More menu.
    func menu(_ item: String) {
        wait(button("More"), "More").tap()
        let choice = wait(app.buttons.matching(NSPredicate(format: "label == %@", item)).firstMatch, "\(item) in the More menu")
        // On a web page the menu is longer than its space. A swipe outside it would close it.
        for _ in 0..<3 where !choice.isHittable {
            let from = app.buttons["Bookmarks, History and Downloads"].firstMatch
            guard from.isHittable else { break }
            let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)))
            sleep(1)
        }
        choice.tap()
    }

    /// Whether the More menu has an item. Closes the menu again.
    func menuHas(_ item: String) -> Bool {
        wait(button("More"), "More").tap()
        let there = app.buttons.matching(NSPredicate(format: "label == %@", item)).firstMatch.waitForExistence(timeout: 5)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.12)).tap()
        sleep(1)
        return there
    }

    /// The Fire button.
    func clearEverything() {
        menu("Close Tabs and Clear Data")
        sleep(1)
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Close Tabs and Clear Data'")).firstMatch
        wait(confirm, "The question before clearing").tap()
        XCTAssertTrue(onStartPage(wait: 20), "No start page after clearing everything")
    }

    // MARK: - Settings

    func scrollTo(_ element: XCUIElement, _ name: String) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        if !element.exists { shot("missing: \(name)") }
        XCTAssertTrue(element.exists && element.isHittable, "\(name) isn't on the screen")
    }

    func openSettings() {
        menu("Settings")
        wait(app.navigationBars["Settings"], "Settings")
    }

    func openSettings(row name: String) {
        openSettings()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        scrollTo(row, name)
        row.tap()
        wait(app.navigationBars[name], name)
    }

    /// From Settings or a page in it.
    func closeSettings() {
        if !app.navigationBars["Settings"].exists { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        wait(app.navigationBars["Settings"], "Settings").buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForNonExistence(timeout: 5))
    }

    func turn(_ name: String, on: Bool) {
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        scrollTo(toggle, name)
        let wanted = on ? "1" : "0"
        // The switch is at the end of its row; a tap on the words does nothing.
        // Slow machines show the change late, or lose a tap while the list still moves.
        for _ in 0..<3 where toggle.value as? String != wanted {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            let end = Date().addingTimeInterval(5)
            while toggle.value as? String != wanted, Date() < end { usleep(300_000) }
        }
        XCTAssertEqual(toggle.value as? String, wanted, "\(name) didn't change")
    }

    /// The value beside a name in a list, such as 12 in "Trackers and ads blocked  12".
    func value(of name: String) -> String? {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        guard element.waitForExistence(timeout: 5) else { return nil }
        if let value = element.value as? String, !value.isEmpty { return value }
        let rest = element.label.dropFirst(name.count).trimmingCharacters(in: CharacterSet(charactersIn: ", "))
        if !rest.isEmpty { return rest }
        let row = element.frame
        return app.staticTexts.allElementsBoundByIndex
            .first { $0.label != name && $0.frame.minX > row.minX && abs($0.frame.midY - row.midY) < 12 }?.label
    }

    // MARK: - Pages

    /// Opens an address in this tab and waits until it has loaded. Gives the
    /// seconds it took, to about half a second, or nil if it was still loading.
    @discardableResult
    func open(_ address: String, timeout: TimeInterval = 45) -> TimeInterval? {
        let field = wait(addressField, "The address field")
        field.tap()
        let clear = button("Clear")
        if clear.waitForExistence(timeout: 1) { clear.tap() }
        field.typeText(address + "\n")
        return waitForPage(timeout: timeout)
    }

    @discardableResult
    func waitForPage(timeout: TimeInterval = 45) -> TimeInterval? {
        let start = Date()
        _ = button("Stop Loading").waitForExistence(timeout: 2)
        while Date().timeIntervalSince(start) < timeout {
            if problem != nil { return Date().timeIntervalSince(start) }
            if !app.buttons["Stop Loading"].exists, app.buttons["Reload"].exists { return Date().timeIntervalSince(start) }
            usleep(200_000)
        }
        return nil
    }

    /// The app's own page in place of one that didn't open.
    var problem: String? {
        ["Not a Secure Site", "Can't Open This Page"].first { app.staticTexts[$0].exists }
    }

    /// The words on the web page.
    var pageText: String { words(in: app.webViews.firstMatch) }

    /// Read in one go: a page can change between asking for one text and the next.
    func words(in element: XCUIElement) -> String {
        guard element.exists, let top = try? element.snapshot() else { return "" }
        var words: [String] = []
        func walk(_ element: XCUIElementSnapshot) {
            if !element.label.isEmpty, element.label != words.last { words.append(element.label) }
            if let value = element.value as? String, !value.isEmpty, value != words.last { words.append(value) }
            element.children.forEach(walk)
        }
        walk(top)
        return words.joined(separator: "\n")
    }

    func pageSays(_ text: String, within seconds: TimeInterval = 20) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if pageText.localizedCaseInsensitiveContains(text) { return true }
            usleep(500_000)
        } while Date() < end
        return false
    }

    func firstMatch(_ pattern: String, in text: String) -> String? {
        text.range(of: pattern, options: .regularExpression).map { String(text[$0]) }
    }

    /// What Shields blocked on the open page, from its sheet.
    func blockedCount(picture: String? = nil) -> Int {
        wait(button("Shields are on"), "The shield button").tap()
        wait(app.navigationBars["Shields"], "Shields")
        let value = value(of: "Trackers and ads blocked")
        if let picture { shot(picture) }
        app.navigationBars["Shields"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Shields"].waitForNonExistence(timeout: 5))
        guard let value, let count = Int(value.filter(\.isNumber)) else {
            XCTFail("No blocked count in Shields, found \(value ?? "nothing")")
            return 0
        }
        return count
    }

    /// Sites that set a cookie when asked and show the cookies they get.
    static let cookieSites = ["https://httpbin.org", "https://postman-echo.com", "https://httpbingo.org"]

    /// Saves a cookie in this tab and gives the site that has it.
    func saveCookie(_ value: String) throws -> String {
        for site in Self.cookieSites {
            open("\(site)/cookies/set?onebrowser=\(value)")
            if problem == nil, pageSays(value, within: 6) { return site }
        }
        throw XCTSkip("None of the cookie test sites answered")
    }

    /// Whether this tab still has the cookie.
    func hasCookie(_ value: String, at site: String) -> Bool {
        open("\(site)/cookies")
        XCTAssertNil(problem)
        XCTAssertTrue(pageSays("{", within: 10), "The cookie page is empty")
        return pageText.contains(value)
    }
}
