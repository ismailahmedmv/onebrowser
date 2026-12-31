import XCTest

/// Tabs, groups, bookmarks, history, downloads, reading and speed.
final class DeviceEverydayTests: DeviceTestCase {
    private func openTabs() {
        wait(button("Tabs"), "Tabs").tap()
        wait(app.buttons["New Tab Group"], "The tab overview")
    }

    private func openLibrary(_ section: String) {
        menu("Bookmarks, History and Downloads")
        let choice = app.segmentedControls.buttons[section]
        wait(choice, section).tap()
    }

    private func row(_ text: String) -> XCUIElement {
        app.collectionViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func testTabGroupKeepsItsOwnCookies() throws {
        let site = try saveCookie("maintab7")
        openTabs()
        app.buttons["New Tab Group"].tap()
        let name = wait(app.textFields["groupName"], "The group's name")
        name.tap()
        name.typeText("Work")
        app.buttons["Create"].tap()
        XCTAssertTrue(onStartPage())
        XCTAssertFalse(hasCookie("maintab7", at: site), "The group sees the main tabs' cookies")
        open("\(site)/cookies/set?onebrowser=worktab8")
        XCTAssertTrue(pageSays("worktab8"))
        openTabs()
        shot("Tabs with a group")
        XCTAssertTrue(app.buttons["Work options"].exists)
        // Another tab in the group shares its cookies.
        app.buttons["Work options"].tap()
        wait(app.buttons["New Tab in Group"], "New Tab in Group").tap()
        XCTAssertTrue(onStartPage())
        XCTAssertTrue(hasCookie("worktab8", at: site), "Tabs in a group don't share cookies")
        menu("New Tab")
        XCTAssertTrue(onStartPage())
        XCTAssertTrue(hasCookie("maintab7", at: site), "A new main tab lost the cookie")
        XCTAssertFalse(pageText.contains("worktab8"), "The main tabs see the group's cookies")
    }

    func testPrivateTabKeepsNothing() throws {
        // The history of earlier tests has the same pages.
        clearEverything()
        let site = try saveCookie("normaltab5")
        menu("New Private Tab")
        XCTAssertTrue(app.staticTexts["Private Browsing"].waitForExistence(timeout: 10))
        shot("Private start page")
        XCTAssertFalse(hasCookie("normaltab5", at: site), "A private tab sees normal tabs' cookies")
        open("example.com")
        openLibrary("History")
        XCTAssertTrue(row("/cookies").exists || row("cookies").exists, "Normal tabs' history is missing")
        XCTAssertFalse(row("Example Domain").exists, "A private page is in the history")
    }

    func testTabsComeBackAfterRestart() {
        open("example.com")
        menu("New Tab")
        XCTAssertTrue(onStartPage())
        open("en.wikipedia.org/wiki/Maldives")
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.terminate()
        launch(reset: false)
        wait(addressField, "The address field")
        waitForPage()
        XCTAssertEqual(addressShown, "en.wikipedia.org")
        XCTAssertTrue(pageSays("Maldives"), "The page didn't load again")
        shot("After a restart")
        openTabs()
        let other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Domain'")).firstMatch
        wait(other, "The other tab")
        shot("Tabs after a restart")
        other.tap()
        waitForPage()
        XCTAssertTrue(pageSays("Example Domain"))
        clearEverything()
    }

    func testBookmarksAndHistory() {
        open("example.com")
        // One left by a run that stopped halfway.
        if menuHas("Remove Bookmark") { menu("Remove Bookmark") }
        menu("Add Bookmark")
        open("en.wikipedia.org/wiki/Maldives")
        openLibrary("Bookmarks")
        shot("Bookmarks")
        wait(row("Example Domain"), "The bookmark").tap()
        waitForPage()
        XCTAssertEqual(addressShown, "example.com", "The bookmark didn't open")
        menu("Remove Bookmark")

        openLibrary("History")
        wait(row("Maldives"), "The visited page in the history")
        shot("History")
        app.buttons["Clear History"].firstMatch.tap()
        sleep(1)
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Clear History'"))
        confirm.element(boundBy: confirm.count - 1).tap()
        wait(app.staticTexts["No History"], "The empty history")
    }

    func testDownload() {
        open("https://github.com/octocat/Hello-World/archive/refs/heads/master.zip")
        sleep(3)
        openLibrary("Downloads")
        wait(row("Hello-World-master"), "The download", 30)
        wait(app.staticTexts["Downloaded"].firstMatch, "The finished download", 60)
        shot("Downloads")
        row("Hello-World-master").swipeLeft()
        let delete = app.buttons["Delete"]
        if delete.waitForExistence(timeout: 3) { delete.tap() }
    }

    /// With a page before the article, so that leaving must go to the article.
    func testReaderView() {
        open("example.com")
        open("en.wikipedia.org/wiki/Maldives")
        menu("Reader View")
        sleep(3)
        shot("Reader View")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Reader View found no article")
        XCTAssertTrue(pageSays("Maldives"))
        menu("Leave Reader View")
        sleep(3)
        waitForPage()
        shot("After leaving Reader View")
        let normal = menuHas("Reader View")
        note("After leaving Reader View: \(addressShown), \(normal ? "the normal page" : "still Reader View")")
        XCTAssertEqual(addressShown, "en.wikipedia.org", "Leaving Reader View didn't go to the article")
        XCTAssertTrue(normal, "Leaving Reader View did nothing")
    }

    func testFindOnPage() {
        open("en.wikipedia.org/wiki/Maldives")
        menu("Find on Page")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The Find bar didn't open")
        app.typeText("island")
        sleep(3)
        shot("Find on Page")
        note("Find on Page: \(firstMatch("[0-9,]+ (of|/) [0-9,]+", in: words(in: app)) ?? "count not read, see the picture")")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testDesktopMode() {
        let page = "https://httpbin.org/user-agent"
        open(page)
        XCTAssertTrue(pageSays("iPhone"), "The site isn't told it's an iPhone")
        menu("Request Desktop Website")
        waitForPage()
        XCTAssertTrue(pageSays("Macintosh"), "The site isn't told it's a computer")
        shot("Desktop mode")
        menu("Request Mobile Website")
        waitForPage()
        XCTAssertTrue(pageSays("iPhone"))
    }

    func testFireClearsEverything() throws {
        let site = try saveCookie("burnme3")
        menu("New Tab")
        open("example.com")
        clearEverything()
        shot("After Fire")
        openTabs()
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Close ' AND label != 'Close All'")).count
        XCTAssertEqual(cards, 1, "More than the one fresh tab is open")
        app.buttons["Done"].tap()
        openLibrary("History")
        wait(app.staticTexts["No History"], "The empty history")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(hasCookie("burnme3", at: site), "The cookie is still there")
    }

    func testSearchFromTheAddressBar() {
        open("maldives weather")
        XCTAssertNil(problem)
        shot("Search")
        note("The search opened \(addressShown)")
        XCTAssertTrue(addressShown.contains("duckduckgo"))
    }

    // MARK: - Speed

    func testPageSpeed() {
        var results: [String] = []
        var failed: [String] = []
        for site in ["example.com", "en.wikipedia.org/wiki/Maldives", "www.bbc.com", "github.com/apple/swift",
                     "www.apple.com", "www.reddit.com", "edition.mv"] {
            let took = open(site)
            shot("\(site.prefix(while: { $0 != "/" }))")
            if problem != nil { failed.append(site) }
            results.append("\(site): " + (problem ?? took.map { String(format: "%.1f s", $0) } ?? "still loading after 45 s"))
        }
        note("Load times, to about half a second:\n" + results.joined(separator: "\n"))
        XCTAssertLessThan(failed.count, 2, "Didn't open: \(failed.joined(separator: ", "))")
    }

    func testStartSpeed() {
        app.terminate()
        measure(metrics: [XCTApplicationLaunchMetric()]) { app.launch() }
    }

    func testScrollingIsSmooth() {
        open("en.wikipedia.org/wiki/Maldives")
        let page = app.webViews.firstMatch
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            page.swipeUp(velocity: .fast)
            stopMeasuring()
            page.swipeDown(velocity: .fast)
        }
        for _ in 0..<8 { page.swipeUp(velocity: .fast) }
        shot("After fast scrolling")
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(page.exists)
    }
}
