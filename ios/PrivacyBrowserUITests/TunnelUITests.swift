import XCTest

/// Country profiles, Tor and private DNS in the real app, against the servers
/// in netcore/lab_test.go. tools/tunnels/ios.sh starts those, prepares the
/// simulator and runs this; without them the tests are skipped.
///
/// The proof is what the servers saw, not what the app says: every connection
/// to a lab.test name is written down with the way it came. Keep in step with
/// android/.../TunnelUiTest.kt.
final class TunnelUITests: XCTestCase {
    private struct Seen: Decodable {
        var kind: String
        var exit: String?
        var host: String?
        var path: String?
        var note: String?
    }

    private struct Exit: Decodable {
        var name: String
        var country: String
        var link: String
        var key: String?
    }

    private var app: XCUIApplication!
    private var exits: [Exit] = []

    override func setUpWithError() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["LAB"] == nil, "started by tools/tunnels/ios.sh")
        continueAfterFailure = true
        exits = try JSONDecoder().decode([Exit].self, from: control("/exits"))
        app = XCUIApplication()
        app.launchArguments = ["-resetForUITests"]
        app.launch()
        say("--- \(name)")
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 20))
    }

    // MARK: - The lab

    private func control(_ path: String) throws -> Data {
        let url = URL(string: "https://control.lab.test:8900" + path)!
        var out: Result<Data, Error> = .failure(URLError(.timedOut))
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)) { data, _, error in
            out = data.map { .success($0) } ?? .failure(error ?? URLError(.unknown))
            done.signal()
        }.resume()
        done.wait()
        return try out.get()
    }

    private func events(after: Int = 0) -> [Seen] {
        do {
            return try JSONDecoder().decode([Seen].self, from: control("/events?after=\(after)"))
        } catch {
            XCTFail("The test servers don't answer: \(error)")
            return []
        }
    }

    private func now() -> Int { events().count }
    private func exit(_ name: String) -> Exit { exits.first { $0.name == name }! }

    private func say(_ line: String) {
        _ = try? control("/say?line=" + line.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
    }

    private func check(_ ok: Bool, _ what: String) {
        say((ok ? "OK    " : "WRONG ") + what)
        if !ok { XCTFail(what) }
    }

    /// Everything that reached the lab for these names came through `through`,
    /// and nobody asked the network's DNS.
    private func checkOnlyThrough(_ through: String?, after: Int, _ mark: String, _ what: String) {
        let seen = events(after: after)
        var around: [String] = []
        for one in seen where (one.host ?? "").contains(mark) && one.exit != through && one.kind != "doh" {
            let line = "\n        \(one.kind) \(one.exit ?? "") \(one.host ?? "") \(one.note ?? "")"
            if !around.contains(line) { around.append(line) }
        }
        check(around.isEmpty, "\(what): nothing goes around the profile" + around.joined())
        let udp = seen.filter { $0.kind == "udp" }.map { "\($0.host ?? "") \($0.note ?? "")" }
        check(udp.isEmpty, "\(what): no WebRTC or QUIC packets \(udp)")
    }

    private func waitFor(_ seconds: Double, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if ok() { return true }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return false
    }

    // MARK: - The app

    private func anything(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func button(_ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @discardableResult
    private func tap(_ element: XCUIElement, _ name: String) -> Bool {
        guard element.waitForExistence(timeout: 10) else {
            let there = app.buttons.allElementsBoundByIndex.prefix(40).map(\.label)
            check(false, "\(name) isn't there. Buttons: \(there.joined(separator: " | "))")
            return false
        }
        element.tap()
        return true
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
    }

    /// Moves an open menu's list by a bit, without a fling.
    private func scrollMenu(down: Bool) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: down ? 0.7 : 0.5))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: down ? 0.5 : 0.7))
        from.press(forDuration: 0.01, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// Opens the More menu and chooses from it. On a page the menu is longer
    /// than the screen has room for, so the item may need scrolling to.
    private func tapInMenu(_ item: XCUIElement, _ name: String) {
        tap(app.buttons["More"], "More")
        if !item.waitForExistence(timeout: 3) {
            for down in [false, false, false, true, true, true, true, true] where !(item.exists && item.isHittable) {
                scrollMenu(down: down)
            }
        }
        tap(item, name)
    }

    private func openSettings(_ row: String) {
        tapInMenu(app.buttons["Settings"], "Settings")
        _ = app.navigationBars["Settings"].waitForExistence(timeout: 10)
        let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", row)).firstMatch
        scrollTo(entry)
        tap(entry, row)
        _ = app.navigationBars[row].waitForExistence(timeout: 10)
    }

    private func closeSettings(from title: String) {
        app.navigationBars[title].buttons.firstMatch.tap()
        tap(app.navigationBars["Settings"].buttons["Done"], "Done")
        _ = app.buttons["More"].waitForExistence(timeout: 10)
    }

    private func addProfile(_ exit: Exit, test: Bool) {
        scrollTo(app.buttons["Add Profile"])
        tap(app.buttons["Add Profile"], "Add Profile")
        if !app.buttons["Paste a Link"].waitForExistence(timeout: 5) {
            // With a long list the button can lie at the very edge of the
            // screen, where a tap doesn't open its menu.
            app.swipeUp(velocity: .slow)
            tap(app.buttons["Add Profile"], "Add Profile")
        }
        tap(app.buttons["Paste a Link"], "Paste a Link")
        let editor = app.textViews["Links"]
        guard tap(editor, "The field for links") else { return }
        editor.typeText(exit.link)
        app.navigationBars["Paste Links"].buttons["Add"].tap()
        check(app.navigationBars["Paste Links"].waitForNonExistence(timeout: 10), "\(exit.name): the link is accepted")
        let row = button(exit.name)
        if let key = exit.key {
            scrollTo(row)
            tap(row, exit.name)
            tap(app.buttons["Edit"], "Edit")
            // As a person would: long press, Paste. Typing would turn -- into a dash.
            let field = app.textViews.firstMatch
            scrollTo(field)
            UIPasteboard.general.string = key
            field.tap()
            field.press(forDuration: 1.2)
            tap(app.menuItems["Paste"], "Paste")
            app.navigationBars["Edit Profile"].buttons["Save"].tap()
            _ = app.navigationBars["Edit Profile"].waitForNonExistence(timeout: 10)
            goBack(exit)
        }
        guard test else { return }
        scrollTo(row)
        tap(row, exit.name)
        let run = app.buttons["Test Connection"], country = anything("from ")
        tap(run, "Test Connection")
        let trust = app.buttons["Trust This Key"]
        _ = waitFor(25) { country.exists || trust.exists || self.anything("couldn't").exists }
        if trust.exists {
            trust.tap()
            tap(run, "Test Connection")
            _ = waitFor(25) { country.exists }
        }
        let name = Locale(identifier: "en_US").localizedString(forRegionCode: exit.country)!
        check(anything("Sites see 203.0.113.7").exists && country.exists && country.label.contains(name),
              "\(exit.name): Test Connection says it works and is in \(name) (\(country.exists ? country.label : "no answer"))")
        goBack(exit)
    }

    /// From a profile's own screen to the list.
    private func goBack(_ exit: Exit) {
        app.navigationBars.matching(NSPredicate(format: "identifier CONTAINS %@", exit.name)).firstMatch.buttons.firstMatch.tap()
        _ = app.navigationBars["Country Profiles"].waitForExistence(timeout: 10)
    }

    private func addProfiles(_ names: String...) {
        openSettings("Country Profiles")
        for name in names { addProfile(exit(name), test: exit(name).link.hasPrefix("ssh")) }
        closeSettings(from: "Country Profiles")
    }

    private func chooseProfile(_ name: String) {
        tapInMenu(button("Profile: "), "Profile")
        tap(app.buttons.matching(NSPredicate(format: "label ENDSWITH %@ AND NOT label BEGINSWITH 'Profile'", " " + name)).firstMatch, name)
        Thread.sleep(forTimeInterval: 1)
    }

    private func newTab(isPrivate: Bool = false) {
        tapInMenu(app.buttons[isPrivate ? "New Private Tab" : "New Tab"], "New Tab")
        Thread.sleep(forTimeInterval: 1)
    }

    /// Types an address, as a person would.
    private func type(_ url: String) {
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS 'website'")).firstMatch
        guard tap(field, "The address field") else { return }
        if app.buttons["Clear"].waitForExistence(timeout: 1) { app.buttons["Clear"].tap() }
        field.typeText(url + "\n")
    }

    private func page(_ host: String, after: Int) -> Seen? {
        events(after: after).first { $0.kind == "http" && $0.host == host }
    }

    private var failed: Bool { app.buttons["Try Again"].exists }

    private func checkVisit(_ through: String, _ host: String, _ what: String, path: String = "/") {
        let start = now()
        type("https://\(host)\(path)")
        _ = waitFor(25) { self.page(host, after: start) != nil || self.failed }
        let seen = page(host, after: start)
        check(seen?.exit == through, "\(what): the site is visited through \(through)" + (seen?.exit == through ? "" : ", not \(seen?.exit ?? "at all")"))
        if through != "direct" { checkOnlyThrough(through, after: start, host, what) }
    }

    private func checkRefused(_ host: String, _ what: String) {
        let start = now()
        type("https://\(host)/")
        check(waitFor(45) { self.failed }, "\(what): the tab says the page can't be opened")
        let seen = events(after: start).filter { ($0.host ?? "").contains(host) }
        check(seen.isEmpty, "\(what): nothing reaches the site" + seen.map { "\n        \($0.kind) \($0.exit ?? "") \($0.host ?? "")" }.joined())
    }

    // MARK: - Tests

    /// Each kind of server, added from its link, tested with the app's button
    /// and used by a tab.
    func test01EveryKindOfServer() {
        for exit in exits {
            openSettings("Country Profiles")
            addProfile(exit, test: true)
            closeSettings(from: "Country Profiles")
            chooseProfile(exit.name)
            checkVisit(exit.name, "shop-\(exit.name).lab.test", exit.name)
        }
    }

    /// Two tabs, two countries; switching; a site rule; then a restart.
    func test03TabsSitesSwitchingAndRestart() {
        addProfiles("lab-socks5", "lab-tcp-reality", "lab-http")
        checkVisit("direct", "first.lab.test", "A tab without a profile")
        newTab()
        chooseProfile("lab-socks5")
        checkVisit("lab-socks5", "tabone.lab.test", "Tab one")
        newTab()
        chooseProfile("lab-tcp-reality")
        checkVisit("lab-tcp-reality", "tabtwo.lab.test", "Tab two")

        var start = now()
        chooseProfile("lab-http")
        _ = waitFor(20) { self.page("tabtwo.lab.test", after: start) != nil }
        check(page("tabtwo.lab.test", after: start)?.exit == "lab-http", "Switching reopens the page through the new profile")
        checkOnlyThrough("lab-http", after: start, "tabtwo", "Switching")

        openSettings("Country Profiles")
        let site = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Add a site'")).firstMatch
        scrollTo(site)
        tap(site, "Add a site")
        site.typeText("ruled.lab.test")
        tap(app.buttons["Add"], "Add")
        tap(app.buttons.matching(NSPredicate(format: "label ENDSWITH ' lab-tcp-reality'")).firstMatch, "lab-tcp-reality")
        closeSettings(from: "Country Profiles")
        checkVisit("lab-tcp-reality", "ruled.lab.test", "A site with its own profile, in a tab with another")
        checkVisit("lab-http", "unruled.lab.test", "Another site in the same tab")
        newTab()
        checkVisit("lab-tcp-reality", "ruled.lab.test", "A site with its own profile, in a tab without one", path: "/again")
        start = now()
        checkVisit("lab-tcp-reality", "ruled.lab.test", "WebRTC on a site with its own profile", path: "/probe?id=ruleprobe")
        _ = waitFor(20) { self.events(after: start).contains { $0.note == "finished" } }
        check(events(after: start).contains { $0.note == "rtc page is off" }, "WebRTC is off on a site with its own profile")

        // The app is put away, stopped and started again.
        #if !targetEnvironment(macCatalyst)
        XCUIDevice.shared.press(.home)
        #endif
        Thread.sleep(forTimeInterval: 3)
        app.terminate()
        start = now()
        app.launchArguments = []
        app.launch()
        _ = waitFor(25) { self.page("ruled.lab.test", after: start) != nil }
        check(page("ruled.lab.test", after: start)?.exit == "lab-tcp-reality", "After a restart, the open tab's page goes through its site's profile again")
        tap(app.buttons["Tabs"], "Tabs")
        let first = button("lab-socks5")
        check(first.waitForExistence(timeout: 5), "After a restart, the first tab still has its profile")
        if first.exists {
            let before = now()
            first.tap()
            _ = waitFor(25) { self.page("tabone.lab.test", after: before) != nil }
            check(page("tabone.lab.test", after: before)?.exit == "lab-socks5", "Its page opens through its profile again")
        } else {
            app.buttons["Done"].tap()
        }
        // What the page loads from other addresses isn't under the site's rule.
        let early = events(after: start).filter { $0.exit == "direct" && !($0.host ?? "").contains("-ruleprobe.") && $0.kind != "udp" && !($0.host ?? "").hasPrefix("first") && !($0.host ?? "").isEmpty }
        check(early.isEmpty, "No restored tab opened its page directly \(early.compactMap(\.host))")
        newTab()
        chooseProfile("lab-http")
        checkVisit("lab-http", "restarted.lab.test", "A new tab after the restart")
    }

    /// Deleting a profile a tab is using.
    func test05DeletingAProfile() {
        addProfiles("lab-socks5")
        chooseProfile("lab-socks5")
        checkVisit("lab-socks5", "deleted.lab.test", "Before deleting")
        let start = now()
        openSettings("Country Profiles")
        let row = button("lab-socks5")
        scrollTo(row)
        // The first one is "New Tabs Use" only if it's the default, which it isn't.
        row.swipeLeft()
        tap(app.buttons["Delete"], "Delete")
        Thread.sleep(forTimeInterval: 1)
        closeSettings(from: "Country Profiles")
        Thread.sleep(forTimeInterval: 5)
        check(!events(after: start).contains { ($0.host ?? "").contains("deleted") }, "The open page doesn't load again with the real address by itself")
        check(anything("gone or turned off").exists, "The tab says why")
    }

    private func openProbe(_ id: String, _ through: String) -> Int {
        let start = now()
        type("https://probe-\(id).lab.test/probe?id=\(id)")
        check(waitFor(45) { self.events(after: start).contains { $0.note == "finished" } }, "The page with every kind of request ran through \(through)")
        Thread.sleep(forTimeInterval: 8)
        let seen = events(after: start)
        let arrived = Set(seen.filter { $0.kind == "http" && $0.exit == through && ($0.host ?? "").contains("-\(id).") }.compactMap { $0.host?.split(separator: "-").first })
        say("Arrived through \(through): \(arrived.sorted().joined(separator: " "))")
        for note in Set(seen.compactMap(\.note).filter { $0.hasPrefix("rtc") || $0.contains("threw") }).sorted() { say("      " + note) }
        return start
    }

    /// First without a profile, to show that the lab notices a leak; then with one.
    func test06Leaks() {
        let open = openProbe("open", "direct")
        let seen = events(after: open)
        check(seen.contains { $0.kind == "dns" && $0.host == "fetch-open.lab.test" }, "Without a profile, the lab sees DNS questions")
        check(seen.contains { $0.kind == "udp" && $0.host == "stun" }, "Without a profile, the lab sees WebRTC")
        say("Seen directly: " + Set(seen.filter { $0.kind != "http" }.map { "\($0.kind) \($0.host?.split(separator: "-").first ?? "")" }).sorted().joined(separator: ", "))

        // Its WebRTC would go on asking while the next tabs are tested.
        type("https://quiet.lab.test/")
        Thread.sleep(forTimeInterval: 5)
        addProfiles("lab-socks5", "lab-tcp-reality")
        for name in ["lab-socks5", "lab-tcp-reality"] {
            newTab()
            chooseProfile(name)
            let id = name.dropFirst(4).replacingOccurrences(of: "-", with: "")
            let start = openProbe(id, name)
            checkOnlyThrough(name, after: start, "-\(id).lab.test", "Every kind of request in a \(name) tab")
            let notes = events(after: start).compactMap(\.note)
            check(notes.contains("rtc page is off") && notes.contains("rtc frame is off"), "\(name): WebRTC is off in the page and in a new frame")
        }
        newTab(isPrivate: true)
        chooseProfile("lab-socks5")
        let start = openProbe("private", "lab-socks5")
        checkOnlyThrough("lab-socks5", after: start, "-private.lab.test", "Every kind of request in a private tab")
    }

    /// With the server off, nothing loads, and nothing goes out another way.
    func test07ServerStops() throws {
        let names = ["lab-socks5", "lab-ws-tls", "lab-https"]
        addProfiles(names[0], names[1], names[2])
        for name in names {
            newTab()
            chooseProfile(name)
            let id = "stop" + name.dropFirst(4).replacingOccurrences(of: "-", with: "")
            _ = openProbe(id, name)
            _ = try control("/stop?exit=\(name)")
            checkRefused("off-\(id).lab.test", "\(name) is off")
            let start = now()
            type("https://probe-\(id).lab.test/probe?id=\(id)")
            Thread.sleep(forTimeInterval: 12)
            checkOnlyThrough(name, after: start, "-\(id).lab.test", "\(name) is off, and its open page is reloaded")
            _ = try control("/start?exit=\(name)")
            checkVisit(name, "on-\(id).lab.test", "\(name) is on again")
        }
    }

    /// Downloads and redirects take the tab's way.
    func test08DownloadsAndRedirects() {
        addProfiles("lab-http", "lab-grpc-tls")
        for name in ["lab-http", "lab-grpc-tls"] {
            newTab()
            chooseProfile(name)
            let id = name.dropFirst(4).replacingOccurrences(of: "-", with: "")
            checkVisit(name, "files-\(id).lab.test", name)
            var start = now()
            type("https://files-\(id).lab.test/file.bin")
            check(waitFor(30) { self.events(after: start).contains { $0.path == "/file.bin" } }, "\(name): a file is asked for")
            Thread.sleep(forTimeInterval: 3)
            checkOnlyThrough(name, after: start, "-\(id).lab.test", "\(name): a download")
            tapInMenu(app.buttons["Bookmarks, History and Downloads"], "Library")
            let tab = button("Downloads")
            if tab.waitForExistence(timeout: 5) { tab.tap() }
            check(anything("file").waitForExistence(timeout: 5), "\(name): the file is in Downloads")
            tap(app.buttons["Done"], "Done")

            start = now()
            type("https://files-\(id).lab.test/redirect?to=https%3A%2F%2Ftarget-\(id).lab.test%2F")
            _ = waitFor(20) { self.page("target-\(id).lab.test", after: start) != nil }
            check(page("target-\(id).lab.test", after: start)?.exit == name, "\(name): a redirect to another site is followed")
            checkOnlyThrough(name, after: start, "-\(id).lab.test", "\(name): a redirect")
        }
    }

    private func checkRealVisit(_ host: String, _ text: String, _ what: String, plainQuestion: Bool) {
        let start = now()
        type("https://\(host)/")
        let shown = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        let opened = waitFor(30) { shown.exists || self.failed } && shown.exists
        check(opened, "\(what): \(host) opens")
        let asked = events(after: start).contains { $0.kind == "dns" && $0.host == host }
        check(asked == plainQuestion, "\(what): the network's DNS is \(plainQuestion ? "" : "not ")asked for \(host)")
    }

    /// Every private DNS service opens a page without a question to the
    /// network's DNS. Needs the internet.
    func test09PrivateDNS() {
        let presets = ["Cloudflare", "Cloudflare Security", "Quad9", "AdGuard", "Google"]
        let sites = [("example.com", "Example"), ("example.org", "Example"), ("example.net", "Example"), ("www.iana.org", "Domain"),
                     ("www.rfc-editor.org", "RFC"), ("www.ietf.org", "IETF"), ("www.w3.org", "Web")]
        checkRealVisit("www.icann.org", "ICANN", "Without private DNS", plainQuestion: true)
        openSettings("Private DNS")
        tap(button("A DNS Service"), "A DNS Service")
        closeSettings(from: "Private DNS")
        for (preset, site) in zip(presets, sites) {
            openSettings("Private DNS")
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", preset + ",")).firstMatch
            scrollTo(row)
            tap(row, preset)
            closeSettings(from: "Private DNS")
            checkRealVisit(site.0, site.1, preset, plainQuestion: false)
        }
        openSettings("Private DNS")
        tap(button("Custom Address"), "Custom Address")
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'https://'")).firstMatch
        scrollTo(field)
        tap(field, "The address")
        field.typeText("https://dns.lab.test/dns-query\n")
        closeSettings(from: "Private DNS")
        let start = now()
        type("https://owndns.lab.test/")
        _ = waitFor(20) { self.page("owndns.lab.test", after: start) != nil }
        let kinds = Set(events(after: start).filter { $0.host == "owndns.lab.test" }.map(\.kind))
        check(kinds.contains("http") && kinds.contains("doh") && !kinds.contains("dns"), "A custom address: only that server is asked \(kinds.sorted())")
    }

    // MARK: - Tor

    private func waitForTor(_ seconds: Double) -> Bool {
        let from = Date()
        let ok = waitFor(seconds) { self.anything("Connected").exists }
        let status = app.staticTexts.allElementsBoundByIndex.prefix(8).map(\.label).joined(separator: " | ")
        say("      Tor \(ok ? "connected" : "didn't connect: \(status)") after \(Int(Date().timeIntervalSince(from))) s")
        return ok
    }

    /// A small page's text, once it has `word`.
    private func answer(_ url: String, _ word: String) -> String? {
        type(url)
        let shown = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", word)).firstMatch
        return waitFor(60) { shown.exists || self.failed } && shown.exists ? shown.label : nil
    }

    private func torAddress(_ what: String) -> (ip: String, country: String)? {
        let text = answer("https://check.torproject.org/api/ip", "IsTor")
        if text == nil { say("      On screen: " + app.staticTexts.allElementsBoundByIndex.prefix(6).map(\.label).joined(separator: " | ")) }
        guard let text,
              let reply = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            check(false, "\(what): check.torproject.org didn't answer")
            return nil
        }
        check(reply["IsTor"] as? Bool == true, "\(what): the Tor Project says this is Tor")
        let place = answer("https://api.country.is/", "country").flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        // It says T1 for every Tor address, so RIPE is asked where that is.
        let ip = place?["ip"] as? String ?? ""
        let ripe = countryOf(ip), country = torCountry(ip) ?? ripe
        say("      \(what): \(reply["IP"] as? String ?? ""), then \(ip) in \(country), \(ripe) says RIPE")
        return (ip, country)
    }

    /// Where Tor's own country file puts an address, nil if it isn't there.
    /// Exits are chosen by that file, and RIPE's differs for some addresses.
    private func torCountry(_ ip: String) -> String? {
        let parts = ip.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, let text = try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                  .appendingPathComponent("../PrivacyBrowser/Resources/Tor/geoip"), encoding: .utf8) else { return nil }
        let number = parts.reduce(0) { $0 << 8 | $1 }
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: ",")
            if f.count == 3, let from = UInt32(f[0]), let to = UInt32(f[1]), from <= number, number <= to { return String(f[2]) }
        }
        return nil
    }

    private func countryOf(_ ip: String) -> String {
        var text = ""
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URL(string: "https://stat.ripe.net/data/maxmind-geo-lite/data.json?resource=\(ip)")!) { data, _, error in
            text = data.map { String(decoding: $0, as: UTF8.self) } ?? "\(error as Any)"
            done.signal()
        }.resume()
        done.wait()
        guard let found = text.firstMatch(of: /"country": *"([A-Z]{2})"/) else { return String(text.prefix(300)) }
        return String(found.1)
    }

    /// The real Tor network, lightly: a handful of small pages.
    func test10TorAndCountries() {
        let start = now()
        openSettings("Tor")
        app.switches["Tor"].switches.firstMatch.tap()
        // GitHub's Intel Macs are slow: Tor can need minutes there.
        check(waitForTor(600), "Tor connects")
        closeSettings(from: "Tor")
        chooseProfile("Tor")
        _ = torAddress("Tor")
        for (name, code) in [("Germany", "DE"), ("Netherlands", "NL")] {
            openSettings("Tor")
            tap(button("Exit Country"), "Exit Country")
            // Not "Caribbean Netherlands".
            let choice = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "[^A-Za-z]+" + name)).firstMatch
            for step in 0..<50 where !(choice.exists && choice.isHittable) {
                if step < 25 { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) }
            }
            tap(choice, name)
            _ = waitForTor(120)
            closeSettings(from: "Tor")
            if let place = torAddress("Exit country \(code)") {
                check(place.country == code, "Exit country \(code): a site sees \(place.country)")
            }
        }
        let before = torAddress("Before a new address")
        openSettings("Tor")
        tap(app.buttons["New Tor Address"], "New Tor Address")
        closeSettings(from: "Tor")
        Thread.sleep(forTimeInterval: 12)
        let after = torAddress("After a new address")
        check(before != nil && after != nil && before?.ip != after?.ip, "New Tor address: \(before?.ip ?? "") becomes \(after?.ip ?? "")")
        check(after?.country == "NL", "The exit country stays NL after a new address: \(after?.country ?? "no answer")")
        let asked = events(after: start).filter { $0.kind == "dns" && (($0.host ?? "").contains("torproject") || ($0.host ?? "").contains("country.is")) }
        check(asked.isEmpty, "The network's DNS isn't asked for sites opened with Tor \(asked.compactMap(\.host))")
    }

    func test11Snowflake() { bridge("Snowflake (built-in)") }
    func test12WebTunnel() { bridge("WebTunnel (built-in)") }

    private func bridge(_ name: String) {
        openSettings("Tor")
        app.switches["Tor"].switches.firstMatch.tap()
        let picker = button("Bridges")
        scrollTo(picker)
        tap(picker, "Bridges")
        tap(button(name), name)
        app.swipeDown()
        // The Tor Project's list has had no WebTunnel bridges: a known gap in docs/plan.md.
        let none = anything("no built-in bridges")
        let ok = none.waitForExistence(timeout: 20) ? false : waitForTor(300)
        if none.exists { say("KNOWN \(name): \(none.label)") } else { check(ok, "\(name): Tor connects") }
        closeSettings(from: "Tor")
        guard ok else { return }
        chooseProfile("Tor")
        _ = torAddress(name)
    }
}
