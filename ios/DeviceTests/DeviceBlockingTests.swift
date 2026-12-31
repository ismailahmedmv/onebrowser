import XCTest

/// Ads, trackers, cookie pop-ups, video ads, HTTPS Only, fingerprints and
/// Shields for one site, on real pages.
final class DeviceBlockingTests: DeviceTestCase {
    func testAdsAndTrackersOnNewsSites() {
        var total = 0
        for site in ["www.theguardian.com/international", "edition.cnn.com", "www.speedtest.net"] {
            let took = open(site)
            sleep(6)
            shot("\(site.prefix(while: { $0 != "/" })) top")
            app.webViews.firstMatch.swipeUp()
            app.webViews.firstMatch.swipeUp()
            sleep(2)
            shot("\(site.prefix(while: { $0 != "/" })) further down")
            let count = blockedCount(picture: "\(site.prefix(while: { $0 != "/" })) Shields")
            total += count
            note("\(site): \(problem ?? "opened"), \(took.map { String(format: "%.1f s", $0) } ?? "still loading after 45 s"), \(count) blocked")
        }
        XCTAssertGreaterThan(total, 0, "Nothing was blocked on three news and ad-heavy sites")
    }

    /// Two public pages made to test ad blockers. The score is for the note.
    func testAdBlockTestPages() {
        for site in ["adblock-tester.com", "canyoublockit.com/extreme-test/"] {
            open(site)
            sleep(12)
            let name = String(site.prefix(while: { $0 != "/" }))
            shot(name)
            let text = pageText
            let score = firstMatch("[0-9]+ points out of [0-9]+", in: text) ?? firstMatch("[0-9]+ ?/ ?100", in: text)
            app.webViews.firstMatch.swipeUp()
            sleep(1)
            shot("\(name) further down")
            note("\(site): \(problem ?? "opened"), score \(score ?? "not shown as text, see the picture"), \(blockedCount()) blocked")
            XCTAssertNil(problem)
        }
    }

    func testShieldsForOneSite() {
        let site = "www.speedtest.net"
        open(site)
        sleep(5)
        shot("Shields on")
        menu("Turn Off Shields for This Site")
        wait(button("Shields are off"), "The crossed-out shield")
        waitForPage()
        sleep(6)
        shot("Shields off")
        open("example.com")
        XCTAssertTrue(button("Shields are on").waitForExistence(timeout: 5), "Shields went off on another site too")
        open(site)
        XCTAssertTrue(button("Shields are off").waitForExistence(timeout: 5), "The choice for this site was forgotten")
        menu("Turn On Shields for This Site")
        wait(button("Shields are on"), "The shield")
    }

    /// The pop-up must show with the setting off, or the site proves nothing.
    func testCookiePopupsAreRejected() throws {
        let accept = "(?i)(^|\\n)(allow all|accept all|accept all cookies|allow all cookies|accept|agree|i agree|accept cookies)(\\n|$)"
        // Some of these sites show pictures of cookie pop-ups, with an "Accept" of
        // their own, so a pop-up here also has to say that it's about cookies.
        let about = "(?i)(we|site|website|partners)[^\\n]{0,80} us(e|es|ing) [^\\n]{0,40}cookies|cookies (and|or) (similar|other)"
        func popUp(_ text: String) -> Bool { firstMatch(accept, in: text) != nil && firstMatch(about, in: text) != nil }
        func nearCookies(_ text: String) -> String {
            text.components(separatedBy: "\n").filter { $0.range(of: "cookie|accept|reject", options: [.regularExpression, .caseInsensitive]) != nil }
                .prefix(8).map { String($0.prefix(120)) }.joined(separator: " | ")
        }
        var tried: [String] = []
        var proven = 0
        for site in ["www.onetrust.com", "www.iubenda.com/en/", "stackoverflow.com", "www.cookiebot.com/en/"] where proven < 2 {
            openSettings()
            turn("Reject Cookie Pop-ups", on: false)
            closeSettings()
            open(site)
            sleep(6)
            let before = pageText
            let shows = popUp(before)
            shot("\(site.prefix(while: { $0 != "/" })) setting off")
            // Starting fresh turns the setting on again, as it is for everyone.
            // Some of these pages are too heavy to tap through the menu.
            app.terminate()
            launch(reset: true)
            if !onStartPage(wait: 8) { clearEverything() }
            guard shows else { tried.append("\(site) showed no cookie pop-up. Its words: \(nearCookies(before))"); continue }
            open(site)
            // The app looks for a pop-up for 10 seconds after the page is there.
            var after = pageText
            let end = Date().addingTimeInterval(20)
            while popUp(after), Date() < end { sleep(2); after = pageText }
            let left = popUp(after)
            shot("\(site.prefix(while: { $0 != "/" })) setting on")
            note("\(site): pop-up with the setting off, \(left ? "still there" : "none") with it on\nOff: \(nearCookies(before))\nOn: \(nearCookies(after))")
            XCTAssertFalse(left, "The cookie pop-up on \(site) is still there")
            app.terminate()
            launch(reset: true)
            if !onStartPage(wait: 8) { clearEverything() }
            proven += 1
        }
        if !tried.isEmpty { note(tried.joined(separator: "\n")) }
        if proven == 0 { throw XCTSkip("No site showed a cookie pop-up here, so nothing was proven") }
    }

    /// Looks for ads by the words a player shows with them. Ads aren't on every
    /// video, so the pictures matter more than a pass.
    func testVideoAds() {
        let adWords = "(?i)(skip ads?\\b|sponsored\\b.*[0-9]:[0-9]|visit advertiser|ad [0-9] of [0-9]|video will play after ad)"
        for (name, page) in [
            ("ad test player", "googleads.github.io/googleads-ima-html5/vsi/"),
            ("large video site 1", "m.youtube.com/watch?v=aqz-KE-bpKQ"),
            ("large video site 2", "m.youtube.com/watch?v=jNQXAC9IVRw"),
            ("news video", "www.dailymotion.com/video/x8jpqrm"),
        ] {
            open(page)
            var seen: String?
            for second in [3, 10, 20] {
                sleep(second == 3 ? 3 : second == 10 ? 7 : 10)
                shot("\(name) after \(second) s")
                seen = seen ?? firstMatch(adWords, in: pageText)
            }
            note("\(name): \(problem ?? "opened"), \(seen.map { "ad words seen: \($0)" } ?? "no ad words seen")")
            XCTAssertNil(seen, "An ad showed in \(name)")
        }
        // Playing videos can keep the app from closing in time for the next test.
        clearEverything()
    }

    func testHTTPSOnly() throws {
        open("http://example.com")
        XCTAssertTrue(app.images["Secure connection"].exists || app.buttons["Secure connection"].exists, "http wasn't changed to https")
        shot("http address opened over https")

        var stopped: String?
        for site in ["http://neverssl.com", "http://http.badssl.com", "http://httpforever.com"] where stopped == nil {
            open(site)
            if problem == "Not a Secure Site" { stopped = site } else { note("\(site) has a secure version now") }
        }
        guard let stopped else { throw XCTSkip("Every test site offers https now") }
        shot("site without https")
        wait(app.buttons["Continue to Site"], "Continue to Site").tap()
        waitForPage()
        XCTAssertNil(problem)
        XCTAssertTrue(app.images["Not secure"].exists || app.buttons["Not secure"].exists, "The page isn't marked as not secure")
        shot("opened after Continue to Site")
        note("\(stopped): stopped first, opened after Continue to Site, marked not secure")
    }

    /// Canvas fingerprint: the same within a session, another after a restart.
    func testFingerprintChangesBetweenSessions() throws {
        func signature() -> String? {
            open("browserleaks.com/canvas")
            for _ in 0..<10 {
                if let found = firstMatch("\\b[0-9a-fA-F]{32}\\b", in: pageText) { return found }
                sleep(1)
            }
            return nil
        }
        guard let first = signature() else { throw XCTSkip("The fingerprint test page showed no signature") }
        shot("first session")
        let again = signature()
        app.terminate()
        launch(reset: true)
        if !onStartPage(wait: 8) { clearEverything() }
        let next = signature()
        shot("second session")
        note("canvas signature: \(first), same session \(again ?? "none"), after a restart \(next ?? "none")")
        XCTAssertEqual(first, again, "The answer changed within a session")
        XCTAssertNotNil(next)
        XCTAssertNotEqual(first, next, "The same fingerprint after a restart")
    }

    func testTrackingPartsOfLinksAreRemoved() {
        open("https://example.com/?keep=1&utm_source=test&gclid=abc123")
        let field = addressField
        field.tap()
        let whole = field.value as? String ?? ""
        note("The address became \(whole)")
        XCTAssertTrue(whole.contains("keep=1"), whole)
        XCTAssertFalse(whole.contains("utm_source") || whole.contains("gclid"), whole)
    }
}
