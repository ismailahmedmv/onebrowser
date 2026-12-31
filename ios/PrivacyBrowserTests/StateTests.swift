import Security
import WebKit
import XCTest
@testable import PrivacyBrowser

/// Settings get their own UserDefaults suite so tests never touch the app's.
@MainActor
private func freshDefaults(_ name: String = #function) -> UserDefaults {
    let suite = "coral-tests-\(name)-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

/// A local address that takes connections and never answers.
private final class SilentServer {
    let port: UInt16
    private let handle: Int32

    init() throws {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(handle, $0, length) == 0 && listen(handle, 8) == 0 && getsockname(handle, $0, &length) == 0
            }
        }
        self.handle = handle
        port = UInt16(bigEndian: address.sin_port)
        if !ready { throw POSIXError(.EADDRNOTAVAIL) }
    }

    func stop() { close(handle) }
}

/// A Mac app has a keychain only when it's signed by an Apple developer team.
/// GitHub's Macs can't do that, so there tools/build_mac.sh says so and these
/// tests are left to the iPhone and iPad runs. Anywhere else they fail if the
/// keychain can't be used.
func needsKeychain() throws {
    try XCTSkipIf(ProcessInfo.processInfo.environment["NO_KEYCHAIN"] == "1", "no keychain: not signed by an Apple team")
}

@MainActor
final class AppSettingsTests: XCTestCase {
    func testPrivacyDefaultsAreOn() {
        let settings = AppSettings(defaults: freshDefaults())
        XCTAssertTrue(settings.blockTrackers)
        XCTAssertTrue(settings.blockPopups)
        XCTAssertTrue(settings.cleanTrackingLinks)
        XCTAssertTrue(settings.httpsOnly)
        XCTAssertEqual(settings.shieldsDownSites, [])
        XCTAssertEqual(settings.totalBlocked, 0)
    }

    func testDuckDuckGoUntilSomeoneChooses() {
        let defaults = freshDefaults()
        XCTAssertEqual(AppSettings(defaults: defaults).searchEngine, .duckDuckGo)
        XCTAssertNil(defaults.string(forKey: "searchEngine"), "the default isn't saved as a choice")
        // Someone who picked Google in an earlier version.
        defaults.set("google", forKey: "searchEngine")
        XCTAssertEqual(AppSettings(defaults: defaults).searchEngine, .google)
    }

    func testTheOldCrashReportChoiceIsRemoved() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: "sendCrashReports")
        _ = AppSettings(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "sendCrashReports"))
    }

    func testShieldsPerSite() {
        let settings = AppSettings(defaults: freshDefaults())
        XCTAssertTrue(settings.shieldsUp(for: nil))
        settings.setShields(false, for: "WWW.Example.com")
        XCTAssertEqual(settings.shieldsDownSites, ["example.com"])
        XCTAssertFalse(settings.shieldsUp(for: "example.com"))
        XCTAssertFalse(settings.shieldsUp(for: "www.example.com"))
        XCTAssertTrue(settings.shieldsUp(for: "other.com"))

        settings.setShields(false, for: "example.com")
        XCTAssertEqual(settings.shieldsDownSites, ["example.com"], "no duplicates")

        settings.setShields(true, for: "example.com")
        XCTAssertTrue(settings.shieldsUp(for: "example.com"))
        XCTAssertEqual(settings.shieldsDownSites, [])
    }

    func testPopupsPerSite() {
        let settings = AppSettings(defaults: freshDefaults())
        XCTAssertTrue(settings.popupsBlocked(for: "news.example"))
        settings.setPopupsAllowed(true, for: "www.News.example")
        XCTAssertFalse(settings.popupsBlocked(for: "news.example"))
        XCTAssertTrue(settings.popupsBlocked(for: "other.example"))
        settings.blockPopups = false
        XCTAssertFalse(settings.popupsBlocked(for: "other.example"))
        settings.blockPopups = true
        settings.setPopupsAllowed(false, for: "news.example")
        XCTAssertTrue(settings.popupsBlocked(for: "news.example"))
    }

    func testSettingsAreSaved() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.searchEngine = .ecosia
        settings.httpsOnly = false
        settings.setShields(false, for: "b.com")
        settings.setShields(false, for: "a.com")
        settings.totalBlocked = 12

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.searchEngine, .ecosia)
        XCTAssertFalse(reloaded.httpsOnly)
        XCTAssertTrue(reloaded.blockTrackers)
        XCTAssertEqual(reloaded.shieldsDownSites, ["a.com", "b.com"])
        XCTAssertEqual(reloaded.totalBlocked, 12)
    }

    /// What's chosen for a site in a private tab is for private tabs only,
    /// and nothing of it is saved.
    func testPrivateChoicesArentKept() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.setShields(false, for: "www.secret.example", isPrivate: true)
        settings.setPopupsAllowed(true, for: "secret.example", isPrivate: true)
        XCTAssertFalse(settings.shieldsUp(for: "secret.example", isPrivate: true))
        XCTAssertFalse(settings.popupsBlocked(for: "secret.example", isPrivate: true))
        XCTAssertTrue(settings.shieldsUp(for: "secret.example"))
        XCTAssertTrue(settings.popupsBlocked(for: "secret.example"))
        XCTAssertEqual(settings.shieldsDownSites, [])
        XCTAssertNil(defaults.dictionaryRepresentation().values.first { "\($0)".contains("secret.example") })

        // A choice in a private tab goes before the saved one.
        settings.setShields(false, for: "news.example")
        settings.setShields(true, for: "news.example", isPrivate: true)
        XCTAssertTrue(settings.shieldsUp(for: "news.example", isPrivate: true))
        XCTAssertFalse(settings.shieldsUp(for: "news.example"))

        settings.forgetPrivateChoices()
        XCTAssertTrue(settings.shieldsUp(for: "secret.example", isPrivate: true))
        XCTAssertFalse(settings.shieldsUp(for: "news.example", isPrivate: true))
    }

    func testVideoAdsStartsWithTheOldYouTubeSetting() {
        XCTAssertTrue(AppSettings(defaults: freshDefaults()).blockVideoAds)

        let defaults = freshDefaults()
        defaults.set(false, forKey: "blockYouTubeAds")
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.blockVideoAds)
        settings.blockVideoAds = true
        XCTAssertTrue(AppSettings(defaults: defaults).blockVideoAds, "the new setting counts from then on")
    }

    func testVideoAdScriptsFollowTheSetting() {
        let settings = AppSettings(defaults: freshDefaults())
        let youTube = Bundle.main.url(forResource: "youtube", withExtension: "js").flatMap { try? $0.contentsOfText() }
        XCTAssertNotNil(youTube)
        XCTAssertTrue(PageScripts.scripts(for: settings).contains { $0.source == youTube })
        settings.blockVideoAds = false
        XCTAssertFalse(PageScripts.scripts(for: settings).contains { $0.source == youTube })
    }
}

/// The app's Info.plist is a short file, plus the INFOPLIST_KEY_ settings in
/// project.yml.
final class InfoPlistTests: XCTestCase {
    /// What Apple asks of an app that can be the default browser, and what it doesn't allow.
    func testFollowsApplesRulesForBrowsers() throws {
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        XCTAssertEqual(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }, ["http", "https"])
        for key in ["NSPhotoLibraryUsageDescription", "NSLocationAlwaysUsageDescription",
                    "NSLocationAlwaysAndWhenInUseUsageDescription", "NSHomeKitUsageDescription",
                    "NSBluetoothAlwaysUsageDescription", "NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"] {
            XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: key), key)
        }
        // Only a Mac needs file types for it.
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") != nil, Platform.isMac)
    }

    /// Otherwise testers get a build only after someone answers Apple by hand.
    func testAnswersApplesEncryptionQuestion() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool, false)
    }

    func testHasBothParts() throws {
        let transport = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any])
        XCTAssertEqual(transport["NSAllowsArbitraryLoadsInWebContent"] as? Bool, true, "Continue to Site needs it")
        XCTAssertNil(transport["NSAllowsArbitraryLoads"], "only for web pages")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "One Browser")
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription"))
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString"))
        let build = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "OneBrowserBuild") as? String)
        XCTAssertNotNil(Int(build), "Settings shows it: \(build)")
    }
}

@MainActor
final class WindowSessionsTests: XCTestCase {
    /// Two windows must never save their tabs to one file.
    func testANameInUseIsntGivenOutAgain() {
        let name = UUID().uuidString
        let first = WindowSessions.claim(name)
        XCTAssertEqual(first.name, name)
        let second = WindowSessions.claim(name)
        XCTAssertNotEqual(second.name, name)
        WindowSessions.release(name)
        XCTAssertEqual(WindowSessions.claim(name).name, name, "free again once its window closed")
    }

    /// iOS drops windows in the background; one that comes back must find its tabs.
    func testADroppedWindowGetsItsNameBack() {
        let name = UUID().uuidString
        var session: WindowSession? = WindowSessions.claim(name)
        XCTAssertTrue(WindowSessions.isInUse(name))
        XCTAssertEqual(session?.name, name)
        session = nil
        XCTAssertFalse(WindowSessions.isInUse(name))
        XCTAssertEqual(WindowSessions.claim(name).name, name)

        WindowSessions.release(WindowSessions.main)
        session = WindowSessions.claim("")
        XCTAssertEqual(session?.name, WindowSessions.main)
        session = nil
        XCTAssertNotEqual(WindowSessions.claim("").name, WindowSessions.main, "a new window doesn't take the dropped one's tabs")
        XCTAssertEqual(WindowSessions.claim(WindowSessions.main).name, WindowSessions.main)
    }

    func testClearingRemovesClosedWindowsTabsToo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = SavedSession(tabs: [SavedTab(url: nil, title: "", profileID: "direct")], selected: 0)
        TabSessionFile.save(session, to: folder.appending(path: "tabs.plist"))
        TabSessionFile.save(session, to: folder.appending(path: "tabs-\(UUID().uuidString).plist"))
        try Data().write(to: folder.appending(path: "other.plist"))
        TabSessionFile.removeAll(in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["other.plist"])
    }
}

@MainActor
final class ContentBlockerTests: XCTestCase {
    func testBundledListLoadsAndCompiles() async {
        let blocker = ContentBlocker()
        await blocker.load()
        guard case .ready(let count) = blocker.status else {
            return XCTFail("Blocklist didn't load: \(blocker.status)")
        }
        XCTAssertGreaterThan(count, 50_000)
        XCTAssertFalse(blocker.ruleLists.isEmpty)
        XCTAssertEqual(blocker.failedLists, [], "these WebKit lists didn't compile")
    }

    func testPopupList() async {
        let blocker = ContentBlocker()
        await blocker.load()
        // EasyList: ||canyoublockit.com^$popup,third-party
        XCTAssertTrue(blocker.isPopupListed("canyoublockit.com"))
        XCTAssertTrue(blocker.isPopupListed("ads.doubleclick.net"))
        XCTAssertFalse(blocker.isPopupListed("accounts.google.com"))
    }

    func testIsListedMatchesParentDomains() async {
        let blocker = ContentBlocker()
        await blocker.load()
        XCTAssertTrue(blocker.isListed("doubleclick.net"))
        XCTAssertTrue(blocker.isListed("stats.g.DoubleClick.net"))
        XCTAssertTrue(blocker.isListed("www.google-analytics.com"))
        XCTAssertFalse(blocker.isListed("example.com"))
        XCTAssertFalse(blocker.isListed("net"))
        XCTAssertFalse(blocker.isListed("notdoubleclick.net"))
    }

    func testBundledListsAreClean() throws {
        let text = try XCTUnwrap(Bundle.main.url(forResource: "blocklist-domains", withExtension: "txt"))
            .contentsOfText()
        let domains = text.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(Set(domains).count, domains.count, "duplicate domains")
        for domain in domains {
            XCTAssertEqual(domain, domain.lowercased(), domain)
            XCTAssertTrue(AddressParser.looksLikeHost(domain), domain)
        }

        let manifestURL = try XCTUnwrap(Bundle.main.url(forResource: "rules-manifest", withExtension: "json"))
        let manifest = try JSONDecoder().decode([ContentBlocker.ListInfo].self, from: Data(contentsOf: manifestURL))
        XCTAssertTrue(manifest.contains { $0.name.hasPrefix("rules-network-") })
        XCTAssertTrue(manifest.contains { $0.name.hasPrefix("rules-cosmetic-") })
        for info in manifest {
            let url = try XCTUnwrap(Bundle.main.url(forResource: info.name, withExtension: "json"), info.name)
            let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
            XCTAssertEqual(rules.count, info.rules, info.name)
            XCTAssertLessThanOrEqual(rules.count, 150_000, "WebKit's limit")
        }
    }

    /// iPhone and Android should block the same domains.
    func testSameListAsAndroid() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let android = repo.appending(path: "android/app/src/main/assets/filters.txt")
        guard FileManager.default.fileExists(atPath: android.path) else {
            throw XCTSkip("Android project isn't next to this checkout.")
        }
        let ios = try XCTUnwrap(Bundle.main.url(forResource: "blocklist-domains", withExtension: "txt"))
        func set(_ url: URL) throws -> Set<String> {
            Set(try url.contentsOfText().split(whereSeparator: \.isNewline).map(String.init))
        }
        let androidDomains = Set(try android.contentsOfText().split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("D\t") || $0.hasPrefix("T\t") }
            .map { String($0.dropFirst(2)) })
        XCTAssertEqual(try set(ios), androidDomains)
    }
}

@MainActor
final class TabStoreTests: XCTestCase {
    private func makeStore() -> TabStore {
        let profiles = ProfileStore(defaults: freshDefaults(), keychain: ProfileKeychain(service: "app.onebrowser.tests.\(UUID().uuidString)"))
        let network = AppNetwork(profiles: profiles)
        network.apply()
        // Its own session file, so tabs the app saved don't come back here.
        let session = FileManager.default.temporaryDirectory.appending(path: "tabs-\(UUID().uuidString).plist")
        return TabStore(settings: AppSettings(defaults: freshDefaults()), blocker: ContentBlocker(), network: network, sessionURL: session)
    }

    func testStartsWithOneSelectedTab() {
        let store = makeStore()
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.privateTabs.count, 0)
        XCTAssertEqual(store.selected?.id, store.tabs.first?.id)
        XCTAssertEqual(store.selected?.displayTitle, "Start Page")
    }

    func testTabStripOrderAndNeighbours() {
        let store = makeStore()
        let first = store.tabs[0]
        let group = store.createGroup(name: "Work", colour: .blue, profileID: nil)
        let grouped = store.tabs(in: group)[0]
        let second = store.newTab()
        let secret = store.newTab(isPrivate: true)
        XCTAssertEqual(store.stripTabs.map(\.id), [first, second, grouped, secret].map(\.id))
        XCTAssertEqual(store.neighbour(of: first)?.id, second.id)
        XCTAssertEqual(store.neighbour(of: grouped)?.id, second.id, "the last tab goes to the one on its left")
        XCTAssertNil(store.neighbour(of: secret), "never from a private tab to a normal one")
    }

    func testTabsShrinkTogetherButNotTooFar() {
        XCTAssertEqual(Desktop.tabWidths(count: 1, in: 1000).selected, 240)
        XCTAssertEqual(Desktop.tabWidths(count: 10, in: 1000).other, 100)
        XCTAssertEqual(Desktop.tabWidths(count: 20, in: 1000).selected, 64, "the selected one keeps its title")
        XCTAssertEqual(Desktop.tabWidths(count: 20, in: 1000).other, 49)
        XCTAssertEqual(Desktop.tabWidths(count: 90, in: 1000).other, 28)
        XCTAssertEqual(Desktop.tabWidths(count: 0, in: 0).selected, 64)
    }

    func testPrivateTabsAreKeptApart() {
        let store = makeStore()
        let privateTab = store.newTab(isPrivate: true)
        XCTAssertTrue(privateTab.isPrivate)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.privateTabs.map(\.id), [privateTab.id])
        XCTAssertEqual(store.selected?.id, privateTab.id)
        XCTAssertFalse(privateTab.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(store.tabs[0].webView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(privateTab.displayTitle, "Private Tab")
    }

    func testClosingTheSelectedTabSelectsAnother() {
        let store = makeStore()
        let first = store.tabs[0]
        let second = store.newTab()
        let privateTab = store.newTab(isPrivate: true)

        store.close(privateTab)
        XCTAssertEqual(store.privateTabs.count, 0)
        XCTAssertEqual(store.selected?.id, second.id, "falls back to the last normal tab")

        store.select(first)
        store.close(second)
        XCTAssertEqual(store.selected?.id, first.id, "closing another tab keeps the selection")
    }

    func testClosingTheLastTabOpensANewOne() {
        let store = makeStore()
        let only = store.tabs[0]
        store.close(only)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertNotEqual(store.tabs[0].id, only.id)
        XCTAssertEqual(store.selected?.id, store.tabs[0].id)
    }

    func testCloseAllPrivateLeavesNormalTabs() {
        let store = makeStore()
        store.newTab(isPrivate: true)
        store.newTab(isPrivate: true)
        store.closeAll(isPrivate: true)
        XCTAssertEqual(store.privateTabs.count, 0)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.selected?.id, store.tabs[0].id)
    }

    func testDirectTabsUseNoProxy() {
        let store = makeStore()
        let tab = store.tabs[0]
        XCTAssertEqual(tab.profileID, "direct")
        XCTAssertTrue(tab.webView.configuration.websiteDataStore.proxyConfigurations.isEmpty)
    }

    /// In WebKit itself, also in a frame the page makes.
    func testPagesHaveNoPasskeysOrWebTransportBehindAProxy() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WebRTCGuard.script(passkeysOff: true))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString("<p id=ready>test</p>", baseURL: URL(string: "https://example.com/")!)
        var ready = false
        for _ in 0..<100 where !ready {
            try await Task.sleep(for: .milliseconds(100))
            ready = (try? await webView.evaluateJavaScript("!!document.getElementById('ready')")) as? Bool == true
        }
        XCTAssertTrue(ready)
        let types = try await webView.evaluateJavaScript("""
        document.body.append(document.createElement('iframe'));
        [window, window[0]].map((w) => [typeof w.navigator.credentials, typeof w.PublicKeyCredential, typeof w.WebTransport].join(' ')).join(', ')
        """) as? String
        XCTAssertEqual(types, "undefined undefined undefined, undefined undefined undefined")
    }

    func testProfileTabsGoThroughTheEngineWithTheirOwnCookies() {
        let store = makeStore()
        let profile = BrowsingProfile(name: "DE", country: "DE", kind: .socks5, host: "de.example", port: 1080)
        store.network.profiles.add([profile])
        store.applyNetworkChange()

        let tab = store.newTab(profileID: profile.id)
        let dataStore = tab.webView.configuration.websiteDataStore
        XCTAssertEqual(dataStore.proxyConfigurations.count, 1)
        XCTAssertTrue(dataStore.isPersistent)
        XCTAssertNotEqual(dataStore.identifier, WKWebsiteDataStore.default().identifier)
        XCTAssertEqual(dataStore.identifier, NetworkEngine.storeIdentifier(for: profile.id))
        // WebRTC and passkeys are turned off where they could reveal the real address.
        XCTAssertTrue(tab.webView.configuration.userContentController.userScripts.contains { $0.source == WebRTCGuard.sourceWithoutPasskeys })
        XCTAssertTrue(tab.passkeysOff)
        XCTAssertFalse(store.newTab(profileID: BrowsingProfile.direct.id).passkeysOff)

        let privateTab = store.newTab(isPrivate: true, profileID: profile.id)
        XCTAssertFalse(privateTab.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(privateTab.webView.configuration.websiteDataStore.proxyConfigurations.count, 1)
    }

    func testSwitchingProfileMakesANewWebView() {
        let store = makeStore()
        let profile = BrowsingProfile(name: "US", kind: .http, host: "us.example", port: 8080)
        store.network.profiles.add([profile])
        let tab = store.tabs[0]
        let old = tab.webView
        tab.switchProfile(to: profile.id)
        XCTAssertEqual(tab.profileID, profile.id)
        XCTAssertEqual(tab.webViewGeneration, 1)
        XCTAssertFalse(tab.webView === old)
        XCTAssertEqual(tab.webView.configuration.websiteDataStore.proxyConfigurations.count, 1)
    }

    func testDeletedProfileMovesTabsToTheDefault() {
        let store = makeStore()
        let profile = BrowsingProfile(name: "NL", kind: .socks5, host: "nl.example", port: 1080)
        store.network.profiles.add([profile])
        let tab = store.newTab(profileID: profile.id)
        store.network.profiles.delete(id: profile.id)
        store.applyNetworkChange()
        XCTAssertEqual(tab.profileID, "direct")
    }

    /// The whole tab moves, so nothing on the page goes another way.
    func testASiteRuleMovesTheTabAndBackReturns() async throws {
        let store = makeStore()
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        store.network.profiles.add([uk])
        store.network.profiles.setRule(site: "ruled.example", profileID: uk.id)
        store.applyNetworkChange()
        let tab = store.newTab()
        let own = tab.webView.configuration.websiteDataStore
        tab.load(URL(string: "https://www.ruled.example/")!)
        XCTAssertEqual(tab.profile.name, "UK")
        XCTAssertEqual(tab.profileID, "direct", "the tab's own choice stays")
        XCTAssertEqual(tab.webView.configuration.websiteDataStore.identifier, NetworkEngine.storeIdentifier(for: uk.id))
        XCTAssertEqual(tab.savedTab().ruleProfileID, uk.id)
        tab.load(URL(string: "https://other.example/")!)
        XCTAssertEqual(tab.profile.id, "direct")
        XCTAssertTrue(tab.webView.configuration.websiteDataStore === own)
    }

    func testPrivateAndGroupTabsKeepTheirCookiesOnASiteRule() {
        let store = makeStore()
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        store.network.profiles.add([uk])
        store.network.profiles.setRule(site: "ruled.example", profileID: uk.id)
        store.applyNetworkChange()
        let ruled = URL(string: "https://ruled.example/")!, other = URL(string: "https://other.example/")!
        let tab = store.newTab(isPrivate: true)
        let own = tab.webView.configuration.websiteDataStore
        tab.load(ruled)
        let moved = tab.webView.configuration.websiteDataStore
        XCTAssertFalse(moved.isPersistent)
        XCTAssertFalse(moved === own)
        XCTAssertEqual(moved.proxyConfigurations.count, 1)
        tab.load(other)
        XCTAssertTrue(tab.webView.configuration.websiteDataStore === own)
        tab.load(ruled)
        XCTAssertTrue(tab.webView.configuration.websiteDataStore === moved)

        let group = store.createGroup(name: "Shop", colour: .teal, profileID: nil)
        let grouped = store.selected!
        grouped.load(ruled)
        let id = grouped.webView.configuration.websiteDataStore.identifier
        XCTAssertNotNil(id)
        XCTAssertNotEqual(id, group.id)
        XCTAssertNotEqual(id, NetworkEngine.storeIdentifier(for: uk.id))
        XCTAssertEqual(grouped.profile.name, "UK")
    }

    func testAPageDoesNotReloadWhenItsSiteRuleIsGone() {
        let store = makeStore()
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        store.network.profiles.add([uk])
        store.network.profiles.setRule(site: "ruled.example", profileID: uk.id)
        let tab = store.newTab()
        tab.restore(from: SavedTab(url: URL(string: "https://ruled.example/")!, title: "", profileID: "direct"))
        XCTAssertEqual(tab.profile.name, "UK", "a tab saved before the rule gets it")
        store.network.profiles.delete(id: uk.id)
        store.applyNetworkChange()
        XCTAssertEqual(tab.profile.id, "direct")
        XCTAssertTrue(tab.lostProfile)
        XCTAssertFalse(tab.webView.isLoading)
    }

    func testWhereASiteRulePutsATab() {
        let profiles = makeStore().network.profiles
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        profiles.add([uk])
        profiles.setRule(site: "bbc.co.uk", profileID: uk.id)
        profiles.setRule(site: "bank.example", profileID: "direct")
        func after(_ host: String?, _ current: String? = nil, own: String = "direct", stays: Bool = false) -> String? {
            profiles.ruleAfter(host: host, current: current, own: own, stays: stays)
        }
        XCTAssertEqual(after("www.bbc.co.uk"), uk.id)
        XCTAssertNil(after("bbc.co.uk", own: uk.id), "the tab is on it already")
        XCTAssertNil(after("bank.example", own: "tor"), "the rest of the page keeps its protection")
        // The page leads away: it stays. The person does: it doesn't.
        XCTAssertEqual(after("login.example", uk.id, stays: true), uk.id)
        XCTAssertNil(after("login.example", uk.id))
        profiles.setRule(site: "bbc.co.uk", profileID: nil)
        XCTAssertNil(after("login.example", uk.id, stays: true), "its rule is gone")
    }

    /// The page a proxy tab was on must not load again on its own over another
    /// route when the profile goes away, in a group or not.
    func testAPageDoesNotReloadWhenItsProfileIsGone() throws {
        let store = makeStore()
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        store.network.profiles.add([uk])
        let group = store.createGroup(name: "Streaming", colour: .teal, profileID: uk.id)
        let grouped = try XCTUnwrap(store.selected)
        let single = store.newTab(profileID: uk.id)
        let page = URL(string: "https://example.com/")!
        for tab in [grouped, single] {
            tab.restore(from: SavedTab(url: page, title: "", profileID: uk.id, groupID: tab.groupID, state: nil))
        }
        store.network.profiles.delete(id: uk.id)
        store.applyNetworkChange()
        for tab in [grouped, single] {
            XCTAssertEqual(tab.profileID, "direct")
            XCTAssertTrue(tab.lostProfile)
            XCTAssertNotNil(tab.loadError)
            XCTAssertFalse(tab.isAsleep)
            XCTAssertFalse(tab.webView.isLoading)
            XCTAssertEqual(tab.savedTab().profileID, uk.id)
        }

        // Still waiting for the person after a relaunch.
        store.saveSession()
        let again = TabStore(settings: store.settings, blocker: ContentBlocker(), network: store.network, sessionURL: store.sessionURL)
        let back = again.tabs.filter { $0.url == page }
        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back.filter { $0.groupID == group.id }.count, 1)
        for tab in back {
            XCTAssertTrue(tab.lostProfile)
            XCTAssertFalse(tab.webView.isLoading)
        }
    }

    /// A group's old page may still run when its server is deleted, so the
    /// engine gets the new settings a moment later, whoever else asks.
    func testTheEngineWaitsForAGroupsOldPage() async throws {
        let store = makeStore()
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        store.network.profiles.add([uk])
        store.network.profiles.defaultProfileID = uk.id
        store.applyNetworkChange()
        store.createGroup(name: "Follows the default", colour: .teal, profileID: nil)
        let tab = try XCTUnwrap(store.selected)
        tab.load(URL(string: "https://example.com/")!)
        XCTAssertTrue(tab.hasPage)
        store.network.profiles.delete(id: uk.id)
        store.applyNetworkChange()
        XCTAssertTrue(store.network.isHeld)
        // The changed default asks again right after.
        store.applyNetworkChange()
        store.network.apply()
        XCTAssertTrue(store.network.isHeld)
        XCTAssertTrue(tab.lostProfile)
        for _ in 0..<50 where store.network.isHeld { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(store.network.isHeld)
        XCTAssertTrue(tab.lostProfile, "still waits for the person")
    }

    /// With Tor off, a tab or group on Tor stays there and opens nothing.
    func testTorTabsStayOnTorWhileItsOff() {
        let store = makeStore()
        store.network.profiles.torEnabled = true
        let single = store.newTab(profileID: "tor")
        // Not createGroup, which would start the real Tor here.
        let group = TabGroup(name: "Onion", profileID: "tor")
        store.network.profiles.groups.append(group)
        let grouped = store.newTab(groupID: group.id)
        store.network.profiles.torEnabled = false
        store.applyNetworkChange()
        for tab in [single, grouped] {
            XCTAssertEqual(tab.profile.id, "tor")
            XCTAssertTrue(tab.webRTCOff)
            XCTAssertEqual(tab.webView.configuration.websiteDataStore.proxyConfigurations.count, 1)
        }
    }

    /// The address bar names the page on screen, not one a page sends itself to.
    func testAPageCantShowUnderAnotherAddress() async throws {
        let store = makeStore()
        store.settings.blockTrackers = false // no waiting for the lists
        let tab = store.newTab()
        tab.webView.loadHTMLString("<title>Mine</title>Log in", baseURL: URL(string: "https://mine.example/"))
        for _ in 0..<100 where tab.title != "Mine" { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(tab.host, "mine.example")
        // An address that takes the connection and never answers.
        let silent = try SilentServer()
        defer { silent.stop() }
        _ = try await tab.webView.evaluateJavaScript("location.href = 'http://127.0.0.1:\(silent.port)/'; 1")
        for _ in 0..<100 where tab.webView.url?.host() != "127.0.0.1" { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(tab.webView.url?.host(), "127.0.0.1", "WebKit gives the new address already")
        XCTAssertEqual(tab.host, "mine.example")
        // The person's own choice shows at once.
        tab.load(URL(string: "http://127.0.0.1:\(silent.port)/typed")!)
        XCTAssertEqual(tab.host, "127.0.0.1")
        tab.stop()
    }

    func testSameOrigin() {
        func same(_ a: String, _ b: String) -> Bool { BrowserTab.sameOrigin(URL(string: a)!, URL(string: b)!) }
        XCTAssertTrue(same("https://a.example/1", "https://A.example/2#x"))
        XCTAssertFalse(same("https://a.example/", "https://a.example:444/"))
        XCTAssertFalse(same("https://a.example/", "http://a.example/"))
        XCTAssertFalse(same("https://a.example/", "https://b.a.example/"))
        XCTAssertFalse(same("data:text/html,1", "data:text/html,2"))
    }

    func testDirectTabsUseTheEngineWhenASiteHasItsOwnProfile() {
        let store = makeStore()
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        store.network.profiles.add([uk])
        let tab = store.newTab()
        let privateTab = store.newTab(isPrivate: true)
        XCTAssertTrue(tab.webView.configuration.websiteDataStore.proxyConfigurations.isEmpty)
        XCTAssertTrue(privateTab.webView.configuration.websiteDataStore.proxyConfigurations.isEmpty)

        store.network.profiles.setRule(site: "bbc.co.uk", profileID: uk.id)
        store.applyNetworkChange()
        XCTAssertEqual(tab.webView.configuration.websiteDataStore.proxyConfigurations.count, 1)
        XCTAssertEqual(privateTab.webView.configuration.websiteDataStore.proxyConfigurations.count, 1)
        // WebRTC is off on other sites too: that one can be in a frame there.
        XCTAssertTrue(tab.webRTCOff)
        XCTAssertFalse(tab.passkeysOff, "Tabs without a profile keep passkeys")
        tab.installUserScripts(for: "example.com")
        XCTAssertTrue(tab.webView.configuration.userContentController.userScripts.contains { $0.source == WebRTCGuard.source })

        store.network.profiles.rules = []
        store.applyNetworkChange()
        XCTAssertTrue(tab.webView.configuration.websiteDataStore.proxyConfigurations.isEmpty)
        tab.installUserScripts(for: "example.com")
        XCTAssertFalse(tab.webView.configuration.userContentController.userScripts.contains { $0.source == WebRTCGuard.source })
    }

    /// Pages must not go on using the old settings when the engine can't take
    /// the new ones, and must find the engine again on its new port.
    func testStoresFollowTheEnginesPort() throws {
        let store = makeStore()
        let profile = BrowsingProfile(name: "DE", kind: .socks5, host: "de.example", port: 1080)
        store.network.profiles.add([profile])
        store.applyNetworkChange()
        let normal = store.newTab(profileID: profile.id).webView.configuration.websiteDataStore
        let privateStore = store.newTab(isPrivate: true, profileID: profile.id).webView.configuration.websiteDataStore
        let engine = store.network.engine
        XCTAssertEqual(engine.port(for: normal), try XCTUnwrap(engine.port))

        engine.refuse("test")
        XCTAssertNil(engine.port)
        XCTAssertEqual(engine.port(for: normal), 9, "nothing listens there")
        XCTAssertEqual(engine.port(for: privateStore), 9)
        XCTAssertEqual(normal.proxyConfigurations.count, 1, "never straight out")

        store.network.refresh()
        let port = try XCTUnwrap(engine.port)
        XCTAssertNotEqual(port, 9)
        XCTAssertEqual(engine.port(for: normal), port)
        XCTAssertEqual(engine.port(for: privateStore), port, "private tabs' stores too")
    }

    // MARK: Pop-ups

    func testAnOpenedBlockedPopupKeepsTheTabsRoute() throws {
        let store = makeStore()
        let profile = BrowsingProfile(name: "DE", kind: .socks5, host: "de.example", port: 1080)
        store.network.profiles.add([profile])
        store.applyNetworkChange()

        let privateTab = store.newTab(isPrivate: true, profileID: profile.id)
        let stopped = stoppedPopup(of: privateTab, in: store)
        XCTAssertEqual(store.privateTabs.map(\.id), [privateTab.id], "not shown yet")
        XCTAssertEqual(store.selected?.id, privateTab.id)
        XCTAssertEqual(privateTab.blockedCount, 1)

        privateTab.openBlockedPopup()
        XCTAssertNil(privateTab.blockedPopup)
        // The window WebKit made, not a new one, so it can talk to its page.
        XCTAssertEqual(store.privateTabs.map(\.id), [privateTab.id, stopped.id])
        XCTAssertEqual(store.selected?.id, stopped.id)
        XCTAssertTrue(stopped.isPrivate)
        XCTAssertEqual(stopped.profileID, profile.id)
        XCTAssertTrue(stopped.webView.configuration.websiteDataStore === privateTab.webView.configuration.websiteDataStore)

        let group = store.createGroup(name: "Berlin", colour: .teal, profileID: profile.id)
        let groupTab = try XCTUnwrap(store.selected)
        _ = stoppedPopup(of: groupTab, in: store)
        groupTab.openBlockedPopup()
        XCTAssertNotEqual(store.selected?.id, groupTab.id)
        XCTAssertEqual(store.selected?.groupID, group.id)
        XCTAssertEqual(store.selected?.profileID, profile.id)
    }

    /// A pop-up as createWebViewWith makes it when PopupPolicy says to offer it.
    private func stoppedPopup(of tab: BrowserTab, in store: TabStore) -> BrowserTab {
        let popup = store.newPopupTab(configuration: tab.webView.configuration, opener: tab, tappedLink: false, stopped: true)
        _ = popup.webView
        tab.offer(popup)
        return popup
    }

    func testAStoppedPopupGoesWithItsPage() {
        let store = makeStore()
        let tab = store.tabs[0]
        let first = stoppedPopup(of: tab, in: store)
        let second = stoppedPopup(of: tab, in: store)
        XCTAssertNil(first.webView.navigationDelegate, "only the last one waits")
        XCTAssertTrue(tab.blockedPopup === second)

        tab.discardBlockedPopup()
        XCTAssertNil(tab.blockedPopup)
        XCTAssertNil(second.webView.navigationDelegate)
        tab.openBlockedPopup()
        XCTAssertEqual(store.tabs.count, 1, "nothing left to open")

        let third = stoppedPopup(of: tab, in: store)
        store.close(tab)
        XCTAssertNil(third.webView.navigationDelegate)
        XCTAssertFalse(store.tabs.contains { $0 === third })
    }

    /// An empty window that then goes to another site is taken off the screen.
    func testAnOpenPopupCanBeSetAside() {
        let store = makeStore()
        let tab = store.tabs[0]
        let popup = store.newPopupTab(configuration: tab.webView.configuration, opener: tab, tappedLink: false)
        XCTAssertEqual(store.selected?.id, popup.id)
        XCTAssertTrue(store.setAside(popup))
        XCTAssertEqual(store.tabs.map(\.id), [tab.id])
        XCTAssertEqual(store.selected?.id, tab.id)
    }

    func testATabWithAnOpenPopupStaysAwake() {
        let store = makeStore()
        let opener = store.tabs[0]
        let idle = store.newTab()
        _ = idle.webView
        let popup = store.newPopupTab(configuration: opener.webView.configuration, opener: opener, tappedLink: false)
        _ = popup.webView
        store.sleepIdleTabs(all: true)
        XCTAssertFalse(opener.isAsleep, "a sign-in window reports back to it")
        XCTAssertTrue(idle.isAsleep)
        store.close(popup)
        store.select(idle)
        store.sleepIdleTabs(all: true)
        XCTAssertTrue(opener.isAsleep)
    }

    func testAPageThatKeepsStoppingIsntReloadedForEver() {
        let store = makeStore()
        let tab = store.tabs[0]
        let window = UIWindow()
        window.addSubview(tab.webView)
        tab.webViewWebContentProcessDidTerminate(tab.webView)
        XCTAssertNil(tab.loadError, "tried again once")
        tab.webViewWebContentProcessDidTerminate(tab.webView)
        XCTAssertNotNil(tab.loadError)
    }

    /// iOS takes pages out of sight to free memory; that isn't the page's fault.
    func testAPageLostOutOfSightIsntAnError() {
        let store = makeStore()
        let tab = store.tabs[0]
        for _ in 0..<3 { tab.webViewWebContentProcessDidTerminate(tab.webView) }
        XCTAssertNil(tab.loadError)
        store.select(tab)
        XCTAssertNil(tab.loadError)
    }

    // MARK: Links from and to other apps

    func testLinksFromOtherAppsOpenInTabsOfTheChosenKind() {
        let store = makeStore()
        store.openFromOutside(URL(string: "other-app:x")!)
        XCTAssertNil(store.tabs[0].url)
        XCTAssertFalse(store.tabs[0].isLoading)

        let link = URL(string: "https://site.invalid/")!
        store.openFromOutside(link)
        XCTAssertEqual(store.tabs.count, 1, "the empty tab will do")
        store.newTab(isPrivate: true)
        store.openFromOutside(link)
        XCTAssertEqual(store.tabs.count, 2, "but not a private one")
        XCTAssertEqual(store.selected?.isPrivate, false)
        store.settings.alwaysPrivate = true
        store.openFromOutside(link)
        XCTAssertEqual(store.privateTabs.count, 2)
        XCTAssertEqual(store.selected?.isPrivate, true)
    }

    func testAnOpenedFileIsntKeptWithTheSavedTabs() {
        let store = makeStore()
        let file = URL(fileURLWithPath: "/tmp/page.html")
        store.tabs[0].restore(from: SavedTab(url: file, title: "Page", profileID: "direct"))
        XCTAssertNil(store.tabs[0].savedTab().url)
        XCTAssertEqual(store.tabs[0].savedTab().title, "")
    }

    func testTabsThatHideTheAddressAskBeforeOpeningApps() {
        let store = makeStore()
        let uk = BrowsingProfile(name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        store.network.profiles.add([uk])
        store.network.profiles.torEnabled = true
        let tab = store.tabs[0]
        XCTAssertFalse(tab.asksBeforeApps("www.bbc.co.uk"))
        XCTAssertTrue(store.newTab(isPrivate: true).asksBeforeApps("example.com"))
        XCTAssertTrue(store.newTab(profileID: uk.id).asksBeforeApps("example.com"))
        XCTAssertTrue(store.newTab(profileID: "tor").asksBeforeApps("example.com"))

        store.network.profiles.setRule(site: "bbc.co.uk", profileID: uk.id)
        XCTAssertTrue(tab.asksBeforeApps("www.bbc.co.uk"))
        XCTAssertFalse(tab.asksBeforeApps("example.com"))
        tab.restore(from: SavedTab(url: URL(string: "https://www.bbc.co.uk/")!, title: "", profileID: "direct", groupID: nil, state: nil))
        XCTAssertTrue(tab.asksBeforeApps("example.com"), "the page itself goes through the server")
    }

    func testAPageCantKeepAskingToOpenApps() {
        let store = makeStore()
        let tab = store.newTab(isPrivate: true)
        // No app opens this one, so the test stays in front.
        let link = URL(string: "no-such-app:one")!
        func ask(_ tab: BrowserTab) { tab.askToOpen(link, from: "www.Shop.example") }

        ask(tab)
        XCTAssertEqual(tab.appLink?.site, "shop.example")
        tab.askToOpen(URL(string: "no-such-app:two")!, from: "shop.example")
        XCTAssertEqual(tab.appLink?.url, link, "one question at a time")

        tab.dismissAppLink()
        ask(tab)
        XCTAssertNil(tab.appLink, "the answer was no")
        let popup = store.newPopupTab(configuration: tab.webView.configuration, opener: tab, tappedLink: false)
        ask(popup)
        XCTAssertNil(popup.appLink, "nor through a pop-up")
        store.close(popup)

        tab.reload()
        ask(tab)
        XCTAssertNotNil(tab.appLink)
        tab.openAppLink(tab.appLink!)
        XCTAssertNil(tab.appLink)
        ask(tab)
        XCTAssertNotNil(tab.appLink, "the answer was yes")
    }

    func testAPageOutOfSightDoesntAskToOpenApps() {
        let store = makeStore()
        let tab = store.newTab(isPrivate: true)
        store.newTab()
        tab.askToOpen(URL(string: "no-such-app:one")!, from: nil)
        XCTAssertNil(tab.appLink)
        store.select(tab)
        tab.askToOpen(URL(string: "no-such-app:one")!, from: nil)
        XCTAssertEqual(tab.appLink?.site, "This page")
    }

    // MARK: Saved servers that can't be read

    func testNothingLoadsAndNothingIsSavedOverServersThatCantBeRead() throws {
        try needsKeychain()
        let service = "app.onebrowser.tests.\(UUID().uuidString)"
        let keychain = ProfileKeychain(service: service)
        defer { keychain.deleteAll() }
        try saveRaw(Data("not a list".utf8), service: service)
        let defaults = freshDefaults()
        defaults.set("uk", forKey: "defaultProfileID")
        let profiles = ProfileStore(defaults: defaults, keychain: keychain)
        XCTAssertTrue(profiles.unreadable)
        XCTAssertEqual(profiles.defaultProfileID, "uk", "not Direct")
        XCTAssertEqual(profiles.newTabProfileID, "uk")

        let network = AppNetwork(profiles: profiles)
        network.apply()
        XCTAssertNil(network.engine.port)
        XCTAssertTrue(network.directThroughEngine, "Direct tabs don't go out either")
        let session = FileManager.default.temporaryDirectory.appending(path: "tabs-\(UUID().uuidString).plist")
        let store = TabStore(settings: AppSettings(defaults: freshDefaults()), blocker: ContentBlocker(), network: network, sessionURL: session)
        XCTAssertEqual(store.tabs[0].profileID, "uk")
        XCTAssertEqual(store.tabs[0].webView.configuration.websiteDataStore.proxyConfigurations.count, 1)

        profiles.add([BrowsingProfile(name: "New", kind: .socks5, host: "new.example", port: 1080)])
        XCTAssertNil(keychain.load(), "what was saved is still there")

        // It can be read again, as after the first unlock.
        let uk = BrowsingProfile(id: "uk", name: "UK", kind: .socks5, host: "uk.example", port: 1080)
        try saveRaw(JSONEncoder().encode([uk]), service: service)
        store.readProfilesAgain()
        XCTAssertFalse(profiles.unreadable)
        XCTAssertEqual(profiles.customProfiles.map(\.id), ["uk"])
        XCTAssertNotNil(network.engine.port)
        XCTAssertEqual(store.tabs[0].profile.name, "UK")
        XCTAssertEqual(store.tabs[0].webView.configuration.websiteDataStore.identifier, NetworkEngine.storeIdentifier(for: "uk"))
    }

    func testGoingOnWithoutTheServers() throws {
        try needsKeychain()
        let service = "app.onebrowser.tests.\(UUID().uuidString)"
        let keychain = ProfileKeychain(service: service)
        defer { keychain.deleteAll() }
        try saveRaw(Data("not a list".utf8), service: service)
        let defaults = freshDefaults()
        defaults.set("uk", forKey: "defaultProfileID")
        let profiles = ProfileStore(defaults: defaults, keychain: keychain)
        let own = TabGroup(name: "Its own server", profileID: "nl"), following = TabGroup(name: "Follows the default")
        profiles.groups = [own, following]
        let network = AppNetwork(profiles: profiles)
        let session = FileManager.default.temporaryDirectory.appending(path: "tabs-\(UUID().uuidString).plist")
        let store = TabStore(settings: AppSettings(defaults: freshDefaults()), blocker: ContentBlocker(), network: network, sessionURL: session)
        let tabs = [own, following].map { group in
            let tab = store.newTab(groupID: group.id)
            tab.restore(from: SavedTab(url: URL(string: "https://example.com/")!, title: "", profileID: tab.profileID, groupID: group.id))
            return tab
        }
        XCTAssertEqual(tabs.map(\.profileID), ["nl", "uk"])

        profiles.startOver()
        XCTAssertFalse(profiles.unreadable)
        XCTAssertEqual(profiles.defaultProfileID, "direct")
        XCTAssertEqual(keychain.load(), [])
        store.applyNetworkChange(rebuildAll: true)
        XCTAssertTrue(tabs.allSatisfy(\.lostProfile), "no page opens directly by itself")
    }

    /// Puts something in the Keychain the way ProfileKeychain does.
    private func saveRaw(_ data: Data, service: String) throws {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "profiles",
        ]
        SecItemDelete(item as CFDictionary)
        XCTAssertEqual(SecItemAdd(item.merging([kSecValueData as String: data]) { $1 } as CFDictionary, nil), errSecSuccess)
    }

    func testPrivateChoicesLastUntilTheLastPrivateTabCloses() {
        let store = makeStore()
        let a = store.newTab(isPrivate: true)
        let b = store.newTab(isPrivate: true)
        store.settings.setShields(false, for: "secret.example", isPrivate: true)
        store.close(a)
        XCTAssertFalse(store.settings.shieldsUp(for: "secret.example", isPrivate: true))
        store.close(b)
        XCTAssertTrue(store.settings.shieldsUp(for: "secret.example", isPrivate: true))
    }

    func testAPopupTabKeepsItsOpenersStoreAndPlace() {
        let store = makeStore()
        let opener = store.newTab(isPrivate: true)
        let last = store.newTab(isPrivate: true)
        let popup = store.newPopupTab(configuration: opener.webView.configuration, opener: opener, tappedLink: false)
        XCTAssertTrue(popup.isPrivate)
        XCTAssertTrue(popup.webView.configuration.websiteDataStore === opener.webView.configuration.websiteDataStore)
        XCTAssertEqual(store.privateTabs.map(\.id), [opener.id, popup.id, last.id])
        store.close(popup)
        XCTAssertEqual(store.selected?.id, opener.id)
    }

    func testNewTabsUseTheDefaultProfileAndLinksKeepTheirs() {
        let store = makeStore()
        let profile = BrowsingProfile(name: "JP", kind: .socks5, host: "jp.example", port: 1080)
        store.network.profiles.add([profile])
        store.network.profiles.defaultProfileID = profile.id
        XCTAssertEqual(store.newTab().profileID, profile.id)
        XCTAssertEqual(store.newTab(profileID: "direct").profileID, "direct")
    }

    // MARK: Tab groups and private tabs

    func testGroupTabsShareOneStoreAndOthersDont() {
        let store = makeStore()
        let group = store.createGroup(name: "Work", colour: .blue, profileID: nil)
        let first = store.selected!
        XCTAssertEqual(first.groupID, group.id)
        let second = store.newTab(groupID: group.id)
        let firstStore = first.webView.configuration.websiteDataStore
        XCTAssertTrue(firstStore === second.webView.configuration.websiteDataStore)
        XCTAssertEqual(firstStore.identifier, group.id)
        XCTAssertTrue(firstStore.isPersistent)
        // Always through the engine, signed in as the group.
        XCTAssertEqual(firstStore.proxyConfigurations.count, 1)
        let plain = store.newTab()
        XCTAssertFalse(plain.webView.configuration.websiteDataStore === firstStore)
        XCTAssertEqual(store.tabs(in: group).count, 2)
        XCTAssertFalse(store.ungroupedTabs.contains { $0.groupID != nil })
    }

    func testGroupsAreSavedAndGoInTheEngineConfig() throws {
        try needsKeychain()
        let defaults = freshDefaults()
        let keychain = ProfileKeychain(service: "app.onebrowser.tests.\(UUID().uuidString)")
        let profiles = ProfileStore(defaults: defaults, keychain: keychain)
        let profile = BrowsingProfile(name: "UK", country: "GB", kind: .socks5, host: "uk.example", port: 1080)
        profiles.add([profile])
        let onUK = TabGroup(name: "UK Streaming", colour: .pink, profileID: profile.id)
        let onDefault = TabGroup(name: "Work")
        profiles.groups = [onUK, onDefault]

        let again = ProfileStore(defaults: defaults, keychain: keychain)
        XCTAssertEqual(again.groups, [onUK, onDefault])

        let json = try JSONSerialization.jsonObject(with: again.engineConfig(token: String(repeating: "a", count: 32), torSocksPort: 0, presets: [])) as! [String: Any]
        let aliases = json["aliases"] as! [String: String]
        XCTAssertEqual(aliases[onUK.engineUser], profile.id)
        XCTAssertEqual(aliases[onDefault.engineUser], "app")
        XCTAssertEqual(json["appProfile"] as? String, "direct")

        // Deleting the profile moves the group back to the default.
        again.delete(id: profile.id)
        XCTAssertNil(again.group(id: onUK.id)?.profileID)
    }

    func testChangingAGroupsCountryMovesItsTabs() {
        let store = makeStore()
        let profile = BrowsingProfile(name: "DE", country: "DE", kind: .socks5, host: "de.example", port: 1080)
        store.network.profiles.add([profile])
        var group = store.createGroup(name: "Berlin", colour: .green, profileID: nil)
        let tab = store.selected!
        XCTAssertEqual(tab.profileID, "direct")
        _ = tab.webView
        group.profileID = profile.id
        store.updateGroup(group)
        XCTAssertEqual(tab.profileID, profile.id)
        XCTAssertEqual(tab.webViewGeneration, 1)
        XCTAssertTrue(tab.webView.configuration.websiteDataStore.identifier == group.id)
    }

    func testMovingATabIntoAGroupAndDeletingTheGroup() async {
        let store = makeStore()
        let group = store.createGroup(name: "Shop", colour: .orange, profileID: nil)
        let loose = store.newTab()
        store.move(loose, to: group)
        XCTAssertEqual(store.tabs(in: group).count, 2)
        XCTAssertEqual(store.selected?.groupID, group.id)
        await store.deleteGroup(group)
        XCTAssertTrue(store.network.profiles.groups.isEmpty)
        XCTAssertTrue(store.tabs.allSatisfy { $0.groupID == nil })
        XCTAssertFalse(store.tabs.isEmpty)
    }

    func testEachPrivateTabHasItsOwnStore() {
        let store = makeStore()
        let a = store.newTab(isPrivate: true)
        let b = store.newTab(isPrivate: true)
        XCTAssertFalse(a.webView.configuration.websiteDataStore === b.webView.configuration.websiteDataStore)
        XCTAssertFalse(a.webView.configuration.websiteDataStore.isPersistent)
    }

    func testAlwaysPrivateMakesNewTabsPrivate() {
        let store = makeStore()
        store.settings.alwaysPrivate = true
        XCTAssertTrue(store.newDefaultTab().isPrivate)
        // Closing the last tab opens a private one too.
        store.closeAll(isPrivate: false)
        store.closeAll(isPrivate: true)
        XCTAssertEqual(store.selected?.isPrivate, true)
    }

    func testShieldsFollowSettings() {
        let store = makeStore()
        let tab = store.tabs[0]
        XCTAssertTrue(tab.shieldsUp)
        store.settings.blockTrackers = false
        XCTAssertFalse(tab.shieldsUp)
    }
}

private extension URL {
    func contentsOfText() throws -> String { try String(contentsOf: self, encoding: .utf8) }
}
