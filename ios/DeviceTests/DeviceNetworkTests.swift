import XCTest

/// Tor, private DNS and sites that always use a profile. No server of anyone's
/// is needed. The phone's own address is never kept in a note or picture.
final class DeviceNetworkTests: DeviceTestCase {
    private let torCheck = "check.torproject.org"

    /// Turns Tor on and waits until it has connected. Leaves Settings.
    private func connectTor() {
        openSettings(row: "Tor")
        turn("Tor", on: true)
        let start = Date()
        var status = ""
        while Date().timeIntervalSince(start) < 180 {
            status = value(of: "Status") ?? ""
            if status == "Connected" { break }
            sleep(2)
        }
        shot("Tor settings")
        XCTAssertEqual(status, "Connected", "Tor didn't connect in 3 minutes")
        note(String(format: "Tor connected in about %.0f s", Date().timeIntervalSince(start)))
        closeSettings()
    }

    private func use(profile name: String) {
        wait(button("More"), "More").tap()
        wait(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Profile: '")).firstMatch, "The tab's profile").tap()
        let choice = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@ AND NOT label BEGINSWITH 'Profile: '", " " + name)).firstMatch
        wait(choice, "\(name) in the list of profiles").tap()
        sleep(1)
    }

    /// Opens the Tor Project's check page. When it doesn't see Tor, keeps what
    /// there is to say why: the page, and the app's own check of the tab.
    private func torCheckPasses() -> Bool {
        open(torCheck, timeout: 90)
        if pageSays("Congratulations", within: 30) { return true }
        shot("Tor check failed")
        note("Tor check page: \(problem ?? "no error"), \(pageText.isEmpty ? "nothing on the page" : String(pageText.prefix(300)))")
        wait(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shields are'")).firstMatch, "The shield button").tap()
        let check = app.buttons["Check What Sites See"]
        if check.waitForExistence(timeout: 5) {
            scrollTo(check, "Check What Sites See")
            check.tap()
            sleep(25)
            // Without the addresses: this could be the phone's own.
            note("What sites see: " + words(in: app.collectionViews.firstMatch)
                .replacingOccurrences(of: "[0-9a-fA-F]*[.:][0-9a-fA-F.:]{4,}", with: "(address)", options: .regularExpression))
        }
        return false
    }

    private var addressOnPage: String? {
        firstMatch("([0-9]{1,3}\\.){3}[0-9]{1,3}|([0-9a-f]{1,4}:){3,}[0-9a-f:]+", in: pageText)
    }

    func testTorConnectsAndChangesAddress() throws {
        connectTor()
        use(profile: "Tor")
        XCTAssertTrue(torCheckPasses(), "The Tor Project's check page doesn't see Tor")
        shot("Tor check")
        let first = try XCTUnwrap(addressOnPage, "No address on the Tor check page")

        // What the app itself says about the tab.
        button("Shields are on").tap()
        let check = app.buttons["Check What Sites See"]
        scrollTo(check, "Check What Sites See")
        check.tap()
        XCTAssertNotNil(value(of: "Country sites see"))
        sleep(5)
        shot("What sites see, through Tor")
        XCTAssertEqual(value(of: "WebRTC"), "Off in this tab")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        app.navigationBars["Shields"].buttons["Done"].tap()

        openSettings(row: "Tor")
        let new = app.buttons["New Tor Address"]
        scrollTo(new, "New Tor Address")
        new.tap()
        sleep(3)
        closeSettings()
        // Tor may give the same exit twice, and takes a new way only every 10 seconds.
        var second: String?
        for _ in 0..<4 where second == nil || second == first {
            sleep(10)
            open(torCheck, timeout: 90)
            if pageSays("Congratulations", within: 30) { second = addressOnPage }
        }
        shot("Tor check after New Tor Address")
        note("Tor exits: \(first), then \(second ?? "none")")
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first, second, "New Tor Address didn't change the address")
    }

    func testSiteThatAlwaysUsesTor() {
        connectTor()
        openSettings(row: "Country Profiles")
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS 'Add a site'")).firstMatch
        scrollTo(field, "The field for a site")
        field.tap()
        field.typeText("torproject.org")
        wait(app.buttons["Add"], "Add").tap()
        wait(app.buttons.matching(NSPredicate(format: "label ENDSWITH ' Tor'")).firstMatch, "Tor in the Add menu").tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'torproject.org'")).firstMatch
            .waitForExistence(timeout: 5), "The rule isn't in the list")
        shot("Site rule")
        closeSettings()
        // A normal tab: only this site goes through Tor.
        XCTAssertTrue(torCheckPasses(), "The site didn't go through Tor")
        let tor = addressOnPage
        shot("Site rule at work")
        open("https://api.ipify.org")
        let direct = addressOnPage
        XCTAssertNotNil(direct)
        XCTAssertNotEqual(tor, direct, "Other sites went through Tor too")
        note("The site with the rule used Tor; another site in the same tab used a different address")
    }

    /// Private DNS works, and goes on working after the phone was elsewhere for a while.
    func testPrivateDNS() {
        openSettings(row: "Private DNS")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'A DNS Service'")).firstMatch.tap()
        let cloudflare = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cloudflare' AND NOT label CONTAINS 'Security'")).firstMatch
        scrollTo(cloudflare, "Cloudflare")
        cloudflare.tap()
        shot("Private DNS settings")
        closeSettings()
        open("https://one.one.one.one/help")
        XCTAssertNil(problem)
        sleep(8)
        let lines = pageText.components(separatedBy: "\n")
        let asked = lines.firstIndex { $0.contains("DNS over HTTPS") }
        let answer = asked.map { lines[$0..<min($0 + 4, lines.count)].joined(separator: " / ") }
        note("Cloudflare's help page: \(answer ?? "no answer as text, see the picture")")
        shot("Cloudflare help page")

        XCUIDevice.shared.press(.home)
        sleep(45)
        app.activate()
        open("en.wikipedia.org/wiki/Maldives")
        shot("After 45 s in the background")
        XCTAssertNil(problem, "Pages don't open after the app was in the background")
        XCTAssertTrue(pageSays("Maldives"))
        if let answer { XCTAssertTrue(answer.contains("Yes"), "Cloudflare doesn't see DNS over HTTPS: \(answer)") }
    }
}
