import XCTest
@testable import PrivacyBrowser

final class SiteTests: XCTestCase {
    func testNormalizedLowercasesAndDropsWWW() {
        XCTAssertEqual(Site.normalized("WWW.Example.COM"), "example.com")
        XCTAssertEqual(Site.normalized("news.example.com"), "news.example.com")
        XCTAssertEqual(Site.normalized("wwwexample.com"), "wwwexample.com")
    }

    func testBaseDomain() {
        XCTAssertEqual(Site.base(of: "example.com"), "example.com")
        XCTAssertEqual(Site.base(of: "a.b.Example.com"), "example.com")
        XCTAssertEqual(Site.base(of: "news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(Site.base(of: "shop.example.com.au"), "example.com.au")
        XCTAssertEqual(Site.base(of: "localhost"), "localhost")
    }

    func testIsLocal() {
        for host in ["localhost", "printer.local", "app.localhost", "127.0.0.1", "10.0.0.5",
                     "192.168.1.1", "172.16.0.1", "172.31.255.255"] {
            XCTAssertTrue(Site.isLocal(host), host)
        }
        for host in ["example.com", "8.8.8.8", "172.32.0.1", "192.169.0.1", "localhost.example.com"] {
            XCTAssertFalse(Site.isLocal(host), host)
        }
    }
}

final class AddressParserTests: XCTestCase {
    func testFullAddressIsKept() {
        let url = AddressParser.url(from: "  https://example.com/a?b=1 ", engine: .duckDuckGo)
        XCTAssertEqual(url?.absoluteString, "https://example.com/a?b=1")
    }

    func testBareHostGetsHTTPS() {
        XCTAssertEqual(AddressParser.url(from: "example.com", engine: .duckDuckGo)?.absoluteString,
                       "https://example.com")
        XCTAssertEqual(AddressParser.url(from: "example.com/path", engine: .duckDuckGo)?.absoluteString,
                       "https://example.com/path")
        XCTAssertEqual(AddressParser.url(from: "localhost:8080", engine: .duckDuckGo)?.absoluteString,
                       "https://localhost:8080")
    }

    func testWordsBecomeASearch() throws {
        let url = try XCTUnwrap(AddressParser.url(from: "private browser", engine: .duckDuckGo))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "duckduckgo.com")
        XCTAssertEqual(components.queryItems?.first { $0.name == "q" }?.value, "private browser")
    }

    func testOtherSchemesAreSearchedNotOpened() {
        let url = AddressParser.url(from: "javascript:alert(1)", engine: .duckDuckGo)
        XCTAssertEqual(url?.host(), "duckduckgo.com")
        XCTAssertEqual(AddressParser.url(from: "ftp://example.com", engine: .duckDuckGo)?.host(), "duckduckgo.com")
    }

    func testEmptyInputOpensNothing() {
        XCTAssertNil(AddressParser.url(from: "   ", engine: .duckDuckGo))
    }

    func testLooksLikeHost() {
        for text in ["example.com", "sub.example.co.uk/path", "192.168.0.1", "localhost", "example.com:443"] {
            XCTAssertTrue(AddressParser.looksLikeHost(text), text)
        }
        for text in ["hello", "example.123", "example.", ".com", "a..com"] {
            XCTAssertFalse(AddressParser.looksLikeHost(text), text)
        }
    }

    func testEverySearchEngineBuildsAURL() throws {
        for engine in SearchEngine.allCases {
            let url = try XCTUnwrap(engine.searchURL(for: "a&b c"), engine.name)
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.scheme, "https", engine.name)
            XCTAssertEqual(components.queryItems?.first { $0.name == "q" }?.value, "a&b c", engine.name)
        }
    }
}

final class LinkCleanerTests: XCTestCase {
    func testRemovesTrackingParametersOnly() {
        let url = URL(string: "https://example.com/p?utm_source=x&id=5&fbclid=y&UTM_Medium=z")!
        XCTAssertEqual(LinkCleaner.clean(url)?.absoluteString, "https://example.com/p?id=5")
    }

    func testDropsTheQueryWhenNothingIsLeft() {
        let url = URL(string: "https://example.com/?gclid=abc")!
        XCTAssertEqual(LinkCleaner.clean(url)?.absoluteString, "https://example.com/")
    }

    func testReturnsNilWhenThereIsNothingToRemove() {
        XCTAssertNil(LinkCleaner.clean(URL(string: "https://example.com/p")!))
        XCTAssertNil(LinkCleaner.clean(URL(string: "https://example.com/p?id=5&q=utm")!))
    }

    func testKeepsTheFragment() {
        let url = URL(string: "https://example.com/p?utm_campaign=a&x=1#top")!
        XCTAssertEqual(LinkCleaner.clean(url)?.absoluteString, "https://example.com/p?x=1#top")
    }
}

final class HTTPSUpgradeTests: XCTestCase {
    private let page = URL(string: "http://site.example/a")!

    func testUpgradesOnceThenStops() {
        var upgrade = HTTPSUpgrade()
        XCTAssertEqual(upgrade.secure(page)?.absoluteString, "https://site.example/a")
        XCTAssertTrue(upgrade.isTrying("Site.example"))
        // https://site.example redirects to another http page of its own.
        XCTAssertNil(upgrade.secure(URL(string: "http://site.example/home")!))
        // Another host in the same load gets its own try, but there's no way round.
        XCTAssertEqual(upgrade.secure(URL(string: "http://www.site.example/")!)?.host(), "www.site.example")
        XCTAssertNil(upgrade.secure(page))
    }

    func testAPageThatSendsTheBrowserBackIsNoticedToo() {
        var upgrade = HTTPSUpgrade()
        let start = Date.now
        XCTAssertNotNil(upgrade.secure(page, now: start))
        upgrade.opened()
        XCTAssertFalse(upgrade.isTrying("site.example"))
        XCTAssertNil(upgrade.secure(page, now: start.addingTimeInterval(2)), "a script or refresh tag went back to http")
        XCTAssertNotNil(upgrade.secure(URL(string: "http://site.example/b")!, now: start.addingTimeInterval(2)))
        upgrade.opened()
        XCTAssertNotNil(upgrade.secure(page, now: start.addingTimeInterval(60)), "asked for again later")
    }

    func testThePlainPortGoes() {
        var upgrade = HTTPSUpgrade()
        XCTAssertEqual(upgrade.secure(URL(string: "http://a.example:80/x")!)?.absoluteString, "https://a.example/x")
        XCTAssertEqual(upgrade.secure(URL(string: "http://b.example:8080/")!)?.absoluteString, "https://b.example:8080/")
    }
}

final class RemoteSwitchesTests: XCTestCase {
    func testEverythingIsOnUntilAManifestTurnsItOff() throws {
        let suite = "remote-switches-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(RemoteSwitches.isOn(RemoteSwitches.youTube, defaults: defaults))
        RemoteSwitches.save([RemoteSwitches.youTube: false, RemoteSwitches.fingerprint: true], defaults: defaults)
        XCTAssertFalse(RemoteSwitches.isOn(RemoteSwitches.youTube, defaults: defaults))
        XCTAssertTrue(RemoteSwitches.isOn(RemoteSwitches.videoAds, defaults: defaults), "the general one is separate")
        XCTAssertEqual(RemoteSwitches.off(defaults: defaults), ["youtube": false])
        XCTAssertTrue(RemoteSwitches.isOn(RemoteSwitches.fingerprint, defaults: defaults))
        XCTAssertTrue(RemoteSwitches.isOn("somethingNew", defaults: defaults))
        // A later manifest without the switch turns the feature back on.
        RemoteSwitches.save(nil, defaults: defaults)
        XCTAssertTrue(RemoteSwitches.isOn(RemoteSwitches.youTube, defaults: defaults))
    }

    func testManifestSwitchesDecode() throws {
        let json = #"{"format":1,"files":{},"switches":{"youtube":false}}"#
        let manifest = try JSONDecoder().decode(ListUpdater.Manifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.switches, ["youtube": false])
        let old = try JSONDecoder().decode(ListUpdater.Manifest.self, from: Data(#"{"format":1,"files":{}}"#.utf8))
        XCTAssertNil(old.switches)
    }
}
