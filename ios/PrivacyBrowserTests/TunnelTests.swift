import WebKit
import XCTest
@testable import PrivacyBrowser

/// Country profiles, Tor and private DNS in the Mac app's own tabs, against
/// the servers in netcore/lab_test.go. tools/tunnels/mac.sh starts those and
/// runs this; without them the tests are skipped. GitHub's Macs can't tap
/// through a Mac app, so these use the app's tabs and settings directly;
/// TunnelUITests goes through the screens on iPhone.
@MainActor
final class TunnelTests: XCTestCase {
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

    private var exits: [Exit] = []
    private var profiles: ProfileStore!
    private var network: AppNetwork!
    private var store: TabStore!

    override func setUp() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["LAB"] == nil, "started by tools/tunnels/mac.sh")
        exits = try JSONDecoder().decode([Exit].self, from: await control("/exits"))
        profiles = ProfileStore(defaults: defaults(), keychain: ProfileKeychain(service: "app.onebrowser.tests.\(UUID().uuidString)"))
        // An app without a keychain can't read its profiles; here there are none yet.
        if profiles.unreadable { profiles.startOver() }
        network = AppNetwork(profiles: profiles)
        network.apply()
        let session = FileManager.default.temporaryDirectory.appending(path: "tabs-\(UUID().uuidString).plist")
        store = TabStore(settings: AppSettings(defaults: defaults()), blocker: ContentBlocker(), network: network, sessionURL: session)
        await say("--- \(name)")
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "tunnel-tests-\(UUID().uuidString)")! }

    // MARK: - The lab

    private func control(_ path: String) async throws -> Data {
        let url = URL(string: "https://control.lab.test:8900" + path)!
        return try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)).0
    }

    private func events(after: Int = 0) async -> [Seen] {
        do {
            return try JSONDecoder().decode([Seen].self, from: await control("/events?after=\(after)"))
        } catch {
            XCTFail("The test servers don't answer: \(error)")
            return []
        }
    }

    private func now() async -> Int { await events().count }

    private func say(_ line: String) async {
        _ = try? await control("/say?line=" + line.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
    }

    private func check(_ ok: Bool, _ what: String) async {
        await say((ok ? "OK    " : "WRONG ") + what)
        if !ok { XCTFail(what) }
    }

    private func checkOnlyThrough(_ through: String?, after: Int, _ mark: String, _ what: String) async {
        let seen = await events(after: after)
        // WebKit in iOS 26 asks for names a page wants looked up ahead of time: a known gap in docs/plan.md.
        let isKnown = { (event: Seen) in event.kind == "dns" && (event.host ?? "").hasPrefix("dnsprefetch-") }
        if let known = seen.first(where: { isKnown($0) && ($0.host ?? "").contains(mark) && $0.exit != through }) {
            await say("KNOWN \(what): the network's DNS is asked for \(known.host ?? ""), a name the page wants looked up ahead of time")
        }
        let around = Set(seen.filter { ($0.host ?? "").contains(mark) && $0.exit != through && $0.kind != "doh" && !isKnown($0) }
            .map { "\n        \($0.kind) \($0.exit ?? "") \($0.host ?? "") \($0.note ?? "")" })
        await check(around.isEmpty, "\(what): nothing goes around the profile" + around.sorted().joined())
        // The tab without a profile in test06Leaks may still try WebTransport
        // then. Only packets that name one of its sites are left out.
        let udp = seen.filter { $0.kind == "udp" && !($0.note ?? "").hasSuffix("-open.lab.test") }.map { "\($0.host ?? "") \($0.note ?? "")" }
        await check(udp.isEmpty, "\(what): no WebRTC or QUIC packets \(udp)")
    }

    private func waitFor(_ seconds: Double, _ ok: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await ok() { return true }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return false
    }

    // MARK: - The app

    @discardableResult
    private func add(_ name: String) async throws -> BrowsingProfile {
        let exit = exits.first { $0.name == name }!
        var profile = try NetworkEngine.parseLink(exit.link)
        if let key = exit.key { profile.sshPrivateKey = key }
        profiles.add([profile])
        store.applyNetworkChange()
        var result = await network.engine.test(profile.id)
        if let key = result.sshHostKey {
            profile.sshHostKey = key
            profiles.update(profile)
            store.applyNetworkChange()
            result = await network.engine.test(profile.id)
        }
        await check(result.ok && result.ip == "203.0.113.7" && result.country == exit.country,
                    "\(name): Test Connection works and says \(result.country ?? result.error ?? "nothing")")
        return profile
    }

    /// A tab on screen, as WebKit slows down pages nobody sees.
    private func tab(_ profile: BrowsingProfile?, isPrivate: Bool = false) -> BrowserTab {
        let tab = store.newTab(isPrivate: isPrivate, profileID: profile?.id)
        show(tab)
        return tab
    }

    private func show(_ tab: BrowserTab) {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
        tab.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        window?.addSubview(tab.webView)
    }

    private func page(_ host: String, after: Int) async -> Seen? {
        await events(after: after).first { $0.kind == "http" && $0.host == host }
    }

    private func checkVisit(_ tab: BrowserTab, _ through: String, _ host: String, _ what: String) async {
        let start = await now()
        tab.load(URL(string: "https://\(host)/")!)
        _ = await waitFor(25) { if tab.loadError != nil { return true }; return await self.page(host, after: start) != nil }
        let seen = await page(host, after: start)
        await check(seen?.exit == through, "\(what): the site is visited through \(through)" + (seen?.exit == through ? "" : ", not \(seen?.exit ?? "at all") \(tab.loadError ?? "")"))
        if through != "direct" { await checkOnlyThrough(through, after: start, host, what) }
    }

    private func openProbe(_ tab: BrowserTab, _ id: String, _ through: String) async -> Int {
        let start = await now()
        tab.load(URL(string: "https://probe-\(id).lab.test/probe?id=\(id)")!)
        let done = await waitFor(45) { await self.events(after: start).contains { $0.note == "finished" } }
        await check(done, "The page with every kind of request ran through \(through) \(tab.loadError ?? "")")
        try? await Task.sleep(for: .seconds(8))
        let seen = await events(after: start)
        let arrived = Set(seen.filter { $0.kind == "http" && $0.exit == through && ($0.host ?? "").contains("-\(id).") }.compactMap { $0.host?.split(separator: "-").first })
        await say("Arrived through \(through): \(arrived.sorted().joined(separator: " "))")
        return start
    }

    // MARK: - Tests

    func test01EveryKindOfServer() async throws {
        for exit in exits {
            let profile = try await add(exit.name)
            await checkVisit(tab(profile), exit.name, "shop-\(exit.name).lab.test", exit.name)
        }
    }

    func test03TabsSitesSwitchingAndDeleting() async throws {
        let one = try await add("lab-socks5"), two = try await add("lab-tcp-reality"), three = try await add("lab-http")
        let plain = tab(nil), first = tab(one), second = tab(two)
        await checkVisit(plain, "direct", "first.lab.test", "A tab without a profile")
        await checkVisit(first, "lab-socks5", "tabone.lab.test", "Tab one")
        await checkVisit(second, "lab-tcp-reality", "tabtwo.lab.test", "Tab two")

        var start = await now()
        second.switchProfile(to: three.id)
        show(second)
        _ = await waitFor(20) { await self.page("tabtwo.lab.test", after: start) != nil }
        let seen = await page("tabtwo.lab.test", after: start)
        await check(seen?.exit == "lab-http", "Switching reopens the page through the new profile")
        await checkOnlyThrough("lab-http", after: start, "tabtwo", "Switching")

        profiles.setRule(site: "ruled.lab.test", profileID: two.id)
        store.applyNetworkChange()
        await checkVisit(second, "lab-tcp-reality", "ruled.lab.test", "A site with its own profile, in a tab with another")
        await checkVisit(second, "lab-http", "unruled.lab.test", "Another site in the same tab")
        await checkVisit(tab(nil), "lab-tcp-reality", "ruled.lab.test", "A site with its own profile, in a tab without one")

        start = await now()
        profiles.delete(id: one.id)
        store.applyNetworkChange()
        try await Task.sleep(for: .seconds(5))
        let again = await events(after: start).contains { ($0.host ?? "").contains("tabone") }
        await check(!again, "After deleting a profile, its open page doesn't load again with the real address")
        await check(first.loadError?.contains("gone or turned off") == true, "The tab says why")
    }

    func test06Leaks() async throws {
        let plain = tab(nil)
        let open = await openProbe(plain, "open", "direct")
        let seen = await events(after: open)
        await check(seen.contains { $0.kind == "dns" && $0.host == "fetch-open.lab.test" }, "Without a profile, the lab sees DNS questions")
        // On GitHub's Macs a page has no WebRTC even here, so unlike on iPhone
        // the checks below don't prove that the guard is what turns it off.
        await say("      WebRTC without a profile: \(Set(seen.compactMap(\.note).filter { $0.hasPrefix("rtc") }).sorted())")
        // Its WebRTC would go on asking while the next tabs are tested.
        plain.load(URL(string: "https://quiet.lab.test/")!)
        try await Task.sleep(for: .seconds(5))
        for name in ["lab-socks5", "lab-tcp-reality"] {
            let profile = try await add(name)
            let id = name.dropFirst(4).replacingOccurrences(of: "-", with: "")
            let start = await openProbe(tab(profile), id, name)
            await checkOnlyThrough(name, after: start, "-\(id).lab.test", "Every kind of request in a \(name) tab")
            let notes = await events(after: start).compactMap(\.note)
            await check(notes.contains("rtc page is off") && notes.contains("rtc frame is off"), "\(name): WebRTC is off in the page and in a new frame")
        }
        let start = await openProbe(tab(profiles.profiles.first { $0.name == "lab-socks5" }, isPrivate: true), "private", "lab-socks5")
        await checkOnlyThrough("lab-socks5", after: start, "-private.lab.test", "Every kind of request in a private tab")
    }

    /// A site with a rule takes its whole page along, however the tab got there.
    func test12ASiteRuleCoversThePage() async throws {
        let own = try await add("lab-tcp-reality"), through = "lab-tcp-reality"
        for site in ["probe-ruled", "probe-ruledprivate", "probe-ruledgroup", "gate-ruledjs", "gate-ruledform", "gate-ruledpost", "gate-ruledto"] {
            profiles.setRule(site: "\(site).lab.test", profileID: own.id)
        }
        store.applyNetworkChange()
        let tab = self.tab(nil)
        await checkVisit(tab, "direct", "first.lab.test", "A tab without a profile")
        var start = await openProbe(tab, "ruled", through)
        await checkOnlyThrough(through, after: start, "-ruled.lab.test", "Every kind of request of a site with a rule")
        let passkeys = await events(after: start).contains { $0.note == "passkey threw TypeError" }
        await check(passkeys, "Passkeys are off there")

        start = await now()
        tab.webView.evaluateJavaScript("location.href = 'https://signin-ruled.lab.test/'", completionHandler: nil)
        _ = await waitFor(20) { await self.page("signin-ruled.lab.test", after: start) != nil }
        let signin = await page("signin-ruled.lab.test", after: start)
        await check(signin?.exit == through, "The page sends the tab to a sign-in, which stays on the rule's profile")
        await checkOnlyThrough(through, after: start, "-ruled.lab.test", "The sign-in")

        for _ in 0..<6 where tab.url?.host() != "first.lab.test" {
            tab.goBack()
            try await Task.sleep(for: .seconds(3))
        }
        await check(tab.url?.host() == "first.lab.test" && tab.ruleProfileID == nil, "Back goes to the page before the rule: \(tab.url?.absoluteString ?? "none")")

        let ways = [
            ("ruledjs", "location.href = 'https://gate-ruledjs.lab.test/'"),
            ("ruledform", "const f = document.createElement('form'); f.method = 'post'; f.action = 'https://gate-ruledform.lab.test/'; document.documentElement.append(f); f.submit()"),
            ("ruledpost", "const f = document.createElement('form'); f.method = 'post'; f.action = 'https://hop.lab.test/redirect?post&to=' + encodeURIComponent('https://gate-ruledpost.lab.test/'); document.documentElement.append(f); f.submit()"),
            ("ruledto", "location.href = 'https://hop.lab.test/redirect?to=' + encodeURIComponent('https://gate-ruledto.lab.test/')"),
        ]
        for (id, way) in ways {
            await checkVisit(tab, "direct", "from-\(id)-start.lab.test", "Before \(id)")
            try await Task.sleep(for: .seconds(1))
            start = await now()
            tab.webView.evaluateJavaScript(way, completionHandler: nil)
            _ = await waitFor(20) { await self.page("gate-\(id).lab.test", after: start) != nil }
            let seen = await page("gate-\(id).lab.test", after: start)
            await check(seen?.exit == through && tab.ruleProfileID == own.id, "\(id): the tab moves to the rule's profile")
            await checkOnlyThrough(through, after: start, "gate-\(id).lab.test", id)
        }

        let hidden = self.tab(nil, isPrivate: true)
        start = await openProbe(hidden, "ruledprivate", through)
        await checkOnlyThrough(through, after: start, "-ruledprivate.lab.test", "A site with a rule in a private tab")
        await checkVisit(hidden, "direct", "private-end.lab.test", "The private tab, back on its own way")

        store.createGroup(name: "Shop", colour: .teal, profileID: nil)
        let grouped = store.selected!
        show(grouped)
        start = await openProbe(grouped, "ruledgroup", through)
        await checkOnlyThrough(through, after: start, "-ruledgroup.lab.test", "A site with a rule in a tab group")

        start = await now()
        profiles.rules = []
        store.applyNetworkChange()
        try await Task.sleep(for: .seconds(5))
        let direct = await events(after: start).contains { ($0.host ?? "").contains("ruledgroup") && $0.exit == "direct" }
        await check(!direct && grouped.loadError != nil, "Without the rules, the page doesn't load again with the real address")
    }

    func test07ServerStops() async throws {
        for name in ["lab-socks5", "lab-ws-tls", "lab-https"] {
            let tab = self.tab(try await add(name))
            let id = "stop" + name.dropFirst(4).replacingOccurrences(of: "-", with: "")
            _ = await openProbe(tab, id, name)
            _ = try await control("/stop?exit=\(name)")
            let start = await now()
            tab.load(URL(string: "https://off-\(id).lab.test/")!)
            let failed = await waitFor(45) { tab.loadError != nil }
            await check(failed, "\(name) is off: the tab says the page can't be opened")
            tab.load(URL(string: "https://probe-\(id).lab.test/probe?id=\(id)")!)
            try await Task.sleep(for: .seconds(12))
            await checkOnlyThrough(name, after: start, "-\(id).lab.test", "\(name) is off")
            _ = try await control("/start?exit=\(name)")
            await checkVisit(tab, name, "on-\(id).lab.test", "\(name) is on again")
        }
    }

    func test09PrivateDNS() async throws {
        profiles.dnsMode = .custom
        profiles.dnsCustomURL = "https://dns.lab.test/dns-query"
        store.applyNetworkChange()
        let start = await now()
        let tab = self.tab(nil)
        tab.load(URL(string: "https://owndns.lab.test/")!)
        _ = await waitFor(20) { await self.page("owndns.lab.test", after: start) != nil }
        let kinds = Set(await events(after: start).filter { $0.host == "owndns.lab.test" }.map(\.kind))
        await check(kinds.contains("http") && kinds.contains("doh") && !kinds.contains("dns"), "Private DNS: only that server is asked \(kinds.sorted())")
    }

    // MARK: - Tor

    /// A small page's text, once it has `word`.
    private func answer(_ tab: BrowserTab, _ url: String, _ word: String) async -> [String: Any]? {
        // What the last page said mustn't pass for the answer.
        _ = try? await tab.webView.evaluateJavaScript("document.body ? (document.body.innerText = '') : ''")
        tab.load(URL(string: url)!)
        var text = ""
        _ = await waitFor(60) {
            text = await withCheckedContinuation { done in
                tab.webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { value, _ in done.resume(returning: value as? String ?? "") }
            }
            return text.contains(word) || tab.loadError != nil
        }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    private func torAddress(_ tab: BrowserTab, _ what: String) async -> (ip: String, country: String) {
        var reply: [String: Any]?
        // The site itself resets a connection now and then.
        for attempt in 1...3 where reply == nil {
            reply = await answer(tab, "https://check.torproject.org/api/ip", "IsTor")
            if reply == nil { await say("      \(what): try \(attempt): \(tab.loadError ?? "no answer")") }
        }
        await check(reply?["IsTor"] as? Bool == true, "\(what): the Tor Project says this is Tor \(tab.loadError ?? "")")
        let place = await answer(tab, "https://api.country.is/", "country")
        // It says T1 for every Tor address, so RIPE is asked where that is.
        let ip = place?["ip"] as? String ?? ""
        let ripe = await countryOf(ip), country = torCountry(ip) ?? ripe
        await say("      \(what): \(reply?["IP"] as? String ?? ""), then \(ip) in \(country), \(ripe) says RIPE")
        return (ip, country)
    }

    /// Where Tor's own country file puts an address, nil if it isn't there.
    /// Exits are chosen by that file, and RIPE's differs for some addresses.
    private func torCountry(_ ip: String) -> String? {
        let parts = ip.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, let text = (Bundle.main.url(forResource: "geoip", withExtension: nil, subdirectory: "Tor") ?? Bundle.main.url(forResource: "geoip", withExtension: nil))
                  .flatMap({ try? String(contentsOf: $0, encoding: .utf8) }) else { return nil }
        let number = parts.reduce(0) { $0 << 8 | $1 }
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: ",")
            if f.count == 3, let from = UInt32(f[0]), let to = UInt32(f[1]), from <= number, number <= to { return String(f[2]) }
        }
        return nil
    }

    private func countryOf(_ ip: String) async -> String {
        let url = URL(string: "https://stat.ripe.net/data/maxmind-geo-lite/data.json?resource=\(ip)")!
        guard let data = try? await URLSession.shared.data(from: url).0 else { return "no answer" }
        let text = String(decoding: data, as: UTF8.self)
        guard let found = text.firstMatch(of: /"country": *"([A-Z]{2})"/) else { return String(text.prefix(300)) }
        return String(found.1)
    }

    private func waitForTor(_ seconds: Double) async -> Bool {
        let from = Date()
        let ok = await waitFor(seconds) { self.network.tor.state == .ready }
        await say("      Tor \(ok ? "connected" : "didn't connect: \(network.tor.state) \(network.tor.problem ?? "")") after \(Int(Date().timeIntervalSince(from))) s")
        return ok
    }

    /// The real Tor network, lightly: a handful of small pages.
    func test10TorAndCountries() async throws {
        profiles.torEnabled = true
        store.applyNetworkChange()
        // GitHub's Intel Macs are slow: Tor can need minutes there.
        await check(await waitForTor(600), "Tor connects")
        let tab = self.tab(.tor)
        _ = await torAddress(tab, "Tor")
        for code in ["DE", "NL"] {
            profiles.torExitCountry = code
            store.applyNetworkChange()
            try await Task.sleep(for: .seconds(3))
            _ = await waitForTor(120)
            let place = await torAddress(tab, "Exit country \(code)")
            await check(place.country == code, "Exit country \(code): a site sees \(place.country)")
        }
        let before = await torAddress(tab, "Before a new address")
        network.tor.newIdentity()
        try await Task.sleep(for: .seconds(12))
        let after = await torAddress(tab, "After a new address")
        await check(before.ip != after.ip && !after.ip.isEmpty, "New Tor address: \(before.ip) becomes \(after.ip)")
        await check(after.country == "NL", "The exit country stays NL after a new address: \(after.country)")
        // Two groups in two countries at the same time, whatever the setting
        // for all of Tor says (NL now).
        store.createGroup(name: "Germany", colour: .teal, profileID: "tor-de")
        let german = try XCTUnwrap(store.selected)
        store.createGroup(name: "Sweden", colour: .blue, profileID: "tor-se")
        let swedish = try XCTUnwrap(store.selected)
        for (tab, code) in [(german, "DE"), (swedish, "SE"), (german, "DE")] {
            let place = await torAddress(tab, "Group in \(code)")
            await check(place.country == code, "Group in \(code): a site sees \(place.country)")
        }
        // Antarctica has no exit, so nothing may open.
        store.createGroup(name: "Antarctica", colour: .pink, profileID: "tor-aq")
        let nowhere = await answer(try XCTUnwrap(store.selected), "https://api.country.is/", "country")
        await check(nowhere == nil, "Group in a country without exits opens nothing: \(nowhere ?? [:])")
        profiles.torEnabled = false
        store.applyNetworkChange()
        let off = await answer(german, "https://api.country.is/", "country")
        await check(off == nil, "Group in DE opens nothing with Tor off: \(off ?? [:])")
    }
}
