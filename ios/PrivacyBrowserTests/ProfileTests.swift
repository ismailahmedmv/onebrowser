import Onecore
import XCTest
@testable import PrivacyBrowser

@MainActor
final class ProfileStoreTests: XCTestCase {
    private var keychain: ProfileKeychain!

    override func setUp() {
        keychain = ProfileKeychain(service: "app.onebrowser.tests.\(UUID().uuidString)")
    }

    override func tearDown() {
        keychain.deleteAll()
    }

    private func freshDefaults() -> UserDefaults {
        let suite = "profile-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private let presets = [
        DNSPreset(id: "quad9", name: "Quad9", detail: "", url: "https://dns.quad9.net/dns-query", bootstrap: ["9.9.9.9"]),
        DNSPreset(id: "nextdns", name: "NextDNS", detail: "", url: "https://dns.nextdns.io/", bootstrap: ["45.90.28.0"], needsId: true),
    ]

    func testStartsWithDirectOnly() {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        XCTAssertEqual(store.profiles.map(\.id), ["direct"])
        XCTAssertEqual(store.defaultProfile.id, "direct")
        XCTAssertEqual(store.dnsMode, .system)
        XCTAssertFalse(store.torEnabled)
    }

    func testSavedObfs4BecomesSnowflake() {
        let defaults = freshDefaults()
        defaults.set("obfs4", forKey: "torBridgeMode")
        XCTAssertEqual(ProfileStore(defaults: defaults, keychain: keychain).bridgeMode, .snowflake)
        XCTAssertEqual(BridgeMode(saved: "unknown"), .none)
        XCTAssertEqual(BridgeMode(saved: nil), .none)
    }

    func testBridgesAreAskedForOnceADay() {
        let key = "torBridgesAsked", saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let now = Date.now
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertTrue(TorBridges.isRefreshDue(now: now))
        UserDefaults.standard.set(now, forKey: key)
        XCTAssertFalse(TorBridges.isRefreshDue(now: now + 3600))
        XCTAssertTrue(TorBridges.isRefreshDue(now: now + 86_400))
        XCTAssertTrue(TorBridges.isRefreshDue(now: now - 3600), "the clock was wrong")
        XCTAssertFalse(BridgeMode.custom.isBuiltin)
    }

    func testProfilesAreKeptInTheKeychain() throws {
        try needsKeychain()
        let defaults = freshDefaults()
        let store = ProfileStore(defaults: defaults, keychain: keychain)
        var uk = BrowsingProfile(name: "UK", country: "GB", kind: .socks5, host: "uk.example", port: 1080, username: "me", password: "secret")
        store.add([uk])
        store.defaultProfileID = uk.id
        uk.name = "London"
        store.update(uk)

        let reloaded = ProfileStore(defaults: defaults, keychain: keychain)
        XCTAssertEqual(reloaded.customProfiles.count, 1)
        XCTAssertEqual(reloaded.customProfiles[0].name, "London")
        XCTAssertEqual(reloaded.customProfiles[0].password, "secret")
        XCTAssertEqual(reloaded.defaultProfile.id, uk.id)
        XCTAssertNil(defaults.dictionaryRepresentation().values.first { "\($0)".contains("secret") },
                     "passwords must not be in UserDefaults")
    }

    func testDeletingAProfileDropsItsRulesAndDefault() {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        let us = BrowsingProfile(name: "US", country: "US", kind: .http, host: "us.example", port: 8080)
        store.add([us])
        store.defaultProfileID = us.id
        store.setRule(site: "WWW.Hulu.com", profileID: us.id)
        XCTAssertEqual(store.rules, [SiteRule(site: "hulu.com", profileId: us.id)])
        store.delete(id: us.id)
        XCTAssertEqual(store.rules, [])
        XCTAssertEqual(store.defaultProfileID, "direct")
    }

    func testTorProfileOnlyWhenTorIsOn() {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        XCTAssertEqual(store.profiles.map(\.id), ["direct"])
        store.torEnabled = true
        XCTAssertEqual(store.profiles.map(\.id), ["direct", "tor"])
    }

    /// What was put on Tor must never go out through the default instead.
    func testTurningTorOffKeepsEverythingOnTor() throws {
        let defaults = freshDefaults()
        let store = ProfileStore(defaults: defaults, keychain: keychain)
        store.torEnabled = true
        store.defaultProfileID = "tor"
        let group = TabGroup(name: "Onion", profileID: "tor")
        store.groups = [group]
        store.setRule(site: "bank.example", profileID: "tor")
        store.torEnabled = false

        let again = ProfileStore(defaults: defaults, keychain: keychain)
        XCTAssertEqual(again.defaultProfile.id, "tor", "the default mustn't drop to Direct")
        XCTAssertEqual(again.profile(for: group).id, "tor")
        XCTAssertEqual(again.ruleProfile(for: "www.bank.example")?.id, "tor")
        XCTAssertTrue(again.rulesUseProxy)
        XCTAssertEqual(again.choices(including: "tor").map(\.id), ["direct", "tor"], "it's what is chosen")
        let data = again.engineConfig(token: "t0123456789abcdefgh", torSocksPort: 9050, presets: presets)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["torSocksPort"] as? Int, 0, "so the engine refuses it")
        XCTAssertEqual(json["appProfile"] as? String, "tor")
        XCTAssertEqual(json["aliases"] as? [String: String], [group.engineUser: "tor"])
        XCTAssertEqual((json["rules"] as? [[String: String]])?.first?["profileId"], "tor")
        XCTAssertEqual(OnecoreValidateConfig(String(decoding: data, as: UTF8.self)), "")
    }

    func testRulesMatchAsInTheEngine() {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        store.rules = [SiteRule(site: "*.bank.example", profileId: "tor")]
        for host in ["bank.example", "www.bank.example", "WWW.Bank.example."] {
            XCTAssertEqual(store.ruleProfile(for: host)?.id, "tor", host)
        }
        XCTAssertNil(store.ruleProfile(for: "notbank.example"))
        store.rules = []
        store.setRule(site: " https://www.BBC.co.uk/news?x=1 ", profileID: "tor")
        store.setRule(site: "*.zdf.de.", profileID: "tor")
        XCTAssertEqual(store.rules.map(\.site), ["bbc.co.uk", "zdf.de"])
    }

    func testAClosedDNSServiceIsReplaced() {
        let defaults = freshDefaults()
        for (saved, used) in [("mullvad", "quad9"), ("mullvad-adblock", "adguard"), ("google", "google")] {
            ProfileStore(defaults: defaults, keychain: keychain).dnsPresetID = saved
            XCTAssertEqual(ProfileStore(defaults: defaults, keychain: keychain).dnsPresetID, used)
        }
    }

    func testPrivateDNSChoice() {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        XCTAssertNil(store.dohURL(presets: presets))
        store.dnsMode = .preset
        store.dnsPresetID = "quad9"
        XCTAssertEqual(store.dohURL(presets: presets)?.url, "https://dns.quad9.net/dns-query")
        store.dnsPresetID = "nextdns"
        XCTAssertNil(store.dohURL(presets: presets), "NextDNS needs an ID")
        store.nextDNSID = "abc123"
        XCTAssertEqual(store.dohURL(presets: presets)?.url, "https://dns.nextdns.io/abc123")
        store.nextDNSID = "abc/../x"
        XCTAssertNil(store.dohURL(presets: presets))
        store.dnsMode = .custom
        store.dnsCustomURL = "http://plain.example"
        XCTAssertNil(store.dohURL(presets: presets), "only https")
        store.dnsCustomURL = "https://doh.example/dns-query"
        XCTAssertEqual(store.dohURL(presets: presets)?.url, "https://doh.example/dns-query")
    }

    func testEngineConfig() throws {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        let de = BrowsingProfile(name: "DE", country: "DE", kind: .socks5, host: "de.example", port: 1080, username: "u", password: "p")
        store.add([de])
        store.setRule(site: "zdf.de", profileID: de.id)
        store.dnsMode = .preset
        store.dnsPresetID = "quad9"

        var data = store.engineConfig(token: "t0123456789abcdefgh", torSocksPort: 9050, presets: presets)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["token"] as? String, "t0123456789abcdefgh")
        XCTAssertEqual(json["torSocksPort"] as? Int, 0, "Tor is off")
        let profiles = try XCTUnwrap(json["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles.map { $0["id"] as? String }, ["direct", "tor", de.id])
        XCTAssertEqual(profiles[2]["kind"] as? String, "socks5")
        XCTAssertEqual(profiles[2]["host"] as? String, "de.example")
        XCTAssertEqual(profiles[2]["password"] as? String, "p")
        let dns = try XCTUnwrap(json["dns"] as? [String: Any])
        XCTAssertEqual(dns["mode"] as? String, "doh")
        XCTAssertEqual(dns["bootstrap"] as? [String], ["9.9.9.9"])
        XCTAssertEqual((json["rules"] as? [[String: String]])?.first?["profileId"], de.id)

        store.torEnabled = true
        data = store.engineConfig(token: "t0123456789abcdefgh", torSocksPort: 9050, presets: presets)
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["torSocksPort"] as? Int, 9050)
    }

    func testTorCountries() throws {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        let germany = BrowsingProfile.tor(country: "DE")
        XCTAssertEqual(germany.id, "tor-de")
        XCTAssertEqual(germany.kind, .tor)
        XCTAssertEqual(BrowsingProfile.torCountry(id: "tor-de"), germany)
        for id in ["tor", "tor-", "tor-d", "tor-deu", "tor-D1", "direct"] { XCTAssertNil(BrowsingProfile.torCountry(id: id), id) }

        let shops = TabGroup(name: "Shops", profileID: "tor-de"), news = TabGroup(name: "News", profileID: "tor-nl")
        store.groups = [shops, news]
        // With Tor off too: a group mustn't fall back to the default.
        XCTAssertFalse(store.torEnabled)
        XCTAssertEqual(store.profile(for: shops).id, "tor-de")
        let data = store.engineConfig(token: "t0123456789abcdefgh", torSocksPort: 9050, presets: presets)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["aliases"] as? [String: String], [shops.engineUser: "tor-de", news.engineUser: "tor-nl"])
        XCTAssertEqual(json["torSocksPort"] as? Int, 0)
        XCTAssertEqual(OnecoreValidateConfig(String(decoding: data, as: UTF8.self)), "")

        store.torEnabled = true
        store.torExitCountry = "SE"
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: store.engineConfig(token: "t0123456789abcdefgh", torSocksPort: 9050, presets: presets)) as? [String: Any])
        let tor = (all["profiles"] as? [[String: Any]])?.first { $0["id"] as? String == "tor" }
        XCTAssertEqual(tor?["country"] as? String, "SE")
        store.torEnabled = false

        XCTAssertEqual(store.choices(including: "tor-de").map(\.id), ["direct", "tor-de"])
        XCTAssertEqual(store.choices(including: "").map(\.id), ["direct"])
    }

    func testTorControlAddress() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "PORT=127.0.0.1:49151\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(TorService.controlAddress(file), "127.0.0.1:49151")
        XCTAssertEqual(TorService.controlAddress(nil), "")
    }

    func testDesktopSites() {
        let store = ProfileStore(defaults: freshDefaults(), keychain: keychain)
        XCTAssertFalse(store.wantsDesktop("example.com"))
        store.setDesktop(true, for: "www.Example.com")
        XCTAssertTrue(store.wantsDesktop("example.com"))
        XCTAssertTrue(store.wantsDesktop("m.example.com"))
        XCTAssertFalse(store.wantsDesktop("other.com"))
        store.setDesktop(false, for: "example.com")
        XCTAssertFalse(store.wantsDesktop("example.com"))
    }

    func testFlags() {
        XCTAssertEqual(BrowsingProfile.flag(for: "de"), "🇩🇪")
        XCTAssertEqual(BrowsingProfile.flag(for: "GB"), "🇬🇧")
        XCTAssertEqual(BrowsingProfile.flag(for: nil), "🌐")
        XCTAssertEqual(BrowsingProfile.flag(for: "D1"), "🌐")
    }

    func testStoreIdentifiersAreStable() {
        let a = NetworkEngine.storeIdentifier(for: "tor")
        XCTAssertEqual(a, NetworkEngine.storeIdentifier(for: "tor"))
        XCTAssertNotEqual(a, NetworkEngine.storeIdentifier(for: "direct"))
        let uuid = UUID()
        XCTAssertEqual(NetworkEngine.storeIdentifier(for: uuid.uuidString.lowercased()), uuid)
    }
}

/// The real engine, from Swift: links, config and a local test.
@MainActor
final class NetworkEngineTests: XCTestCase {
    func testParsesLinks() throws {
        let p = try NetworkEngine.parseLink("vless://b831381d-6324-4d53-ad4f-8cda48b30811@vps.example:443?security=reality&sni=www.example.com&pbk=AAAA&sid=ab&type=tcp&flow=xtls-rprx-vision#Home")
        XCTAssertEqual(p.kind, .vless)
        XCTAssertEqual(p.name, "Home")
        XCTAssertEqual(p.vless?.pbk, "AAAA")
        XCTAssertEqual(p.vless?.flow, "xtls-rprx-vision")
        let s = try NetworkEngine.parseLink("1.2.3.4:5868:user:pass")
        XCTAssertEqual(s.kind, .socks5)
        XCTAssertEqual(s.port, 5868)
        XCTAssertThrowsError(try NetworkEngine.parseLink("ftp://nope"))
    }

    func testEngineStartsAndRejectsBadConfig() async {
        let store = ProfileStore(defaults: UserDefaults(suiteName: "engine-\(UUID().uuidString)")!,
                                 keychain: ProfileKeychain(service: "app.onebrowser.tests.\(UUID().uuidString)"))
        let engine = NetworkEngine()
        XCTAssertFalse(engine.dnsPresets.isEmpty)
        engine.apply(store, torSocksPort: 0)
        guard case .running(let port) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertGreaterThan(port, 0)
        let result = await engine.test("missing")
        XCTAssertFalse(result.ok)
        engine.stop()
        XCTAssertEqual(engine.state, .stopped)
    }
}
