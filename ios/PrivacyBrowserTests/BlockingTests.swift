import CryptoKit
import XCTest
@testable import PrivacyBrowser

/// The same cases should pass in the Android app (PopupPolicyTest.kt).
final class PopupPolicyTests: XCTestCase {
    private func decide(_ target: String, opener: String? = "shop.example", tapped: Bool = false,
                        blocked: Bool = true, listed: Bool = false) -> PopupPolicy.Decision {
        PopupPolicy.decide(target: target, openerHost: opener, tappedLink: tapped, popupsBlocked: blocked, isListed: listed)
    }

    func testPopUndersAreOffered() {
        XCTAssertEqual(decide("casino.example"), .offer)
        XCTAssertEqual(decide("casino.example", tapped: true), .open)
        XCTAssertEqual(decide("casino.example", blocked: false), .open)
        XCTAssertEqual(decide("casino.example", opener: nil), .open)
        XCTAssertEqual(decide("help.shop.example"), .open, "the same site")
    }

    func testSignInAndPaymentWindowsOpen() {
        XCTAssertEqual(PopupPolicy.signInHosts.count, 11)
        for host in PopupPolicy.signInHosts { XCTAssertEqual(decide(host), .open, host) }
        XCTAssertEqual(decide("Accounts.Google.com"), .open)
    }

    func testOnlyExactSignInHosts() {
        for host in ["google.com", "ads.google.com", "evil.accounts.google.com", "accounts.google.com.evil.example",
                     "gist.github.com", "paypal.com", "notx.com"] {
            XCTAssertEqual(decide(host), .offer, host)
        }
    }

    func testListedHostsAreAlwaysBlocked() {
        XCTAssertEqual(decide("ads.example", tapped: true, blocked: false, listed: true), .block)
        XCTAssertEqual(decide("x.com", listed: true), .block)
    }

    @MainActor
    func testSignInHostsArentOnTheAdLists() async {
        let blocker = ContentBlocker()
        await blocker.load()
        for host in PopupPolicy.signInHosts { XCTAssertFalse(blocker.isPopupListed(host), host) }
    }
}

final class TorSettingsTests: XCTestCase {
    func testValuesAreQuotedForTheControlPort() {
        XCTAssertEqual(TorService.quoted("snowflake 1.2.3.4:443 AB url=x"), #""snowflake 1.2.3.4:443 AB url=x""#)
        XCTAssertEqual(TorService.quoted(#"a"b\c"#), #""a\"b\\c""#)
        XCTAssertEqual(TorService.quoted(""), "\"\"")
    }

    func testReadsBootstrapProgress() {
        XCTAssertEqual(TorService.bootstrapProgress(#"NOTICE BOOTSTRAP PROGRESS=85 TAG=ap_conn SUMMARY="Connecting""#), 85)
        XCTAssertNil(TorService.bootstrapProgress(""))
        // Tor's replies to other commands can come first; taking one for the
        // answer left the app without Tor's port, and no Tor page opened.
        XCTAssertNil(TorService.value(of: "net/listeners/socks", in: [Data("OK".utf8)]))
        XCTAssertNil(TorService.value(of: "net/listeners/socks", in: [Data("status/bootstrap-phase=NOTICE BOOTSTRAP PROGRESS=5".utf8), Data("OK".utf8)]))
        XCTAssertEqual(TorService.value(of: "net/listeners/socks", in: [Data(#"net/listeners/socks="127.0.0.1:49152""#.utf8), Data("OK".utf8)]), #""127.0.0.1:49152""#)
    }
}

/// Downloaded lists: all of a set or none of it.
@MainActor
final class ListSetTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        suite = "lists-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A small complete set that blocks one host.
    private func makeSet(_ host: String) -> [String: Data] {
        let rules = Data(#"[{"trigger":{"url-filter":"^https?://\#(host)/"},"action":{"type":"block"}}]"#.utf8)
        let sha = ListUpdater.sha256(rules).prefix(16)
        return [
            "ios/blocklist-domains.txt": Data("\(host)\n".utf8),
            "ios/popup-domains.txt": Data("popup.\(host)\n".utf8),
            "ios/rules-manifest.json": Data(#"[{"name":"rules-network-1","rules":1,"sha":"\#(sha)"}]"#.utf8),
            "ios/rules-network-1.json": rules,
        ]
    }

    private func write(_ files: [String: Data], to folder: URL) throws {
        for (name, data) in files {
            let url = folder.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }

    func testUsesACompleteDownloadAndTakesNewOnes() async throws {
        let lists = ListUpdater(folder: folder, defaults: defaults)
        let blocker = ContentBlocker()
        await blocker.load(from: lists)
        XCTAssertFalse(blocker.usesDownloadedLists, "nothing downloaded yet")
        XCTAssertFalse(blocker.ruleLists.isEmpty)
        let bundled = blocker.generation

        try write(makeSet("one.invalid"), to: folder)
        await blocker.load(from: lists)
        XCTAssertTrue(blocker.usesDownloadedLists)
        XCTAssertEqual(blocker.ruleLists.count, 1)
        XCTAssertGreaterThan(blocker.generation, bundled, "open tabs must see that the lists changed")
        XCTAssertTrue(blocker.isListed("one.invalid"))
        XCTAssertTrue(blocker.isPopupListed("popup.one.invalid"))

        try write(makeSet("two.invalid"), to: folder)
        await blocker.load(from: lists)
        XCTAssertTrue(blocker.isListed("two.invalid"))
        XCTAssertFalse(blocker.isListed("one.invalid"))
    }

    func testAnIncompleteOrMixedDownloadFallsBackToTheBundledSet() async throws {
        let lists = ListUpdater(folder: folder, defaults: defaults)
        let blocker = ContentBlocker()
        let whole = makeSet("one.invalid")
        for name in whole.keys.sorted() {
            try? FileManager.default.removeItem(at: folder)
            try write(whole.filter { $0.key != name }, to: folder)
            await blocker.load(from: lists)
            XCTAssertFalse(blocker.usesDownloadedLists, "without \(name)")
            XCTAssertFalse(blocker.ruleLists.isEmpty, "blocking stays on without \(name)")
            XCTAssertTrue(blocker.isListed("doubleclick.net"))
        }
        // The new manifest with the old rules.
        var mixed = whole
        mixed["ios/rules-manifest.json"] = makeSet("two.invalid")["ios/rules-manifest.json"]
        try write(mixed, to: folder)
        await blocker.load(from: lists)
        XCTAssertFalse(blocker.usesDownloadedLists)
        XCTAssertFalse(blocker.ruleLists.isEmpty)
    }

    func testAManifestCantReachOutsideTheFolder() throws {
        let lists = ListUpdater(folder: folder, defaults: defaults)
        try write(makeSet("one.invalid"), to: folder)
        let files = try XCTUnwrap(lists.downloadedBlocklist())
        XCTAssertNotNil(files("rules-network-1", "json"))
        XCTAssertNil(files("../secret", "json"))
        XCTAssertNil(files("/etc/hosts", "json"))
    }

    func testAnUpdateGoesInAllAtOnce() async throws {
        let lists = ListUpdater(folder: folder, defaults: defaults, keys: ListServer.keys)
        let session = ListServer.session()

        ListServer.serve(makeSet("one.invalid"))
        await lists.update(using: session)
        XCTAssertNil(lists.lastError)
        XCTAssertEqual(lists.generation, 1)
        XCTAssertNotNil(lists.downloadedBlocklist())

        // One file is missing on the server: the old set stays, whole.
        ListServer.serve(makeSet("two.invalid"), missing: "ios/rules-network-1.json")
        await lists.update(using: session)
        XCTAssertNotNil(lists.lastError)
        XCTAssertEqual(lists.generation, 1)
        let domains = try String(contentsOf: folder.appending(path: "ios/blocklist-domains.txt"), encoding: .utf8)
        XCTAssertEqual(domains, "one.invalid\n")

        // It's back: the rest arrives and the new set goes in.
        ListServer.serve(makeSet("two.invalid"))
        await lists.update(using: session)
        XCTAssertNil(lists.lastError)
        XCTAssertEqual(lists.generation, 2)
        let blocker = ContentBlocker()
        await blocker.load(from: lists)
        XCTAssertTrue(blocker.usesDownloadedLists)
        XCTAssertTrue(blocker.isListed("two.invalid"))

        // Nothing new: no reload.
        await lists.update(using: session)
        XCTAssertEqual(lists.generation, 2)

        // Still used after the app starts again.
        XCTAssertNotNil(ListUpdater(folder: folder, defaults: defaults, keys: ListServer.keys).downloadedBlocklist())
    }

    // MARK: Signatures

    /// The list key and the signed manifest in tools/testdata.
    private static let sampleKey = """
        # A key made only for the tests; its private half was thrown away. Never ships.
        MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE40rSjk/uYpjZqbWfxxekZSXiWzMLDbn3s5JwLbtbZxdYTd56lWFnw3R/NHFQTV8lhSJ9sYmQWrKaaavPkxOj2Q==
        """
    private static let sample = """
        MEQCIHcW79Zi8BuXsj8y2qlujmyHcA8QICRbzqc+pdsaIGRBAiAxJGYYrx1WpKx1+rFRnhCxbZPDUzLtCCCWFLjEBi0f6A==
        {"built":"2027-01-04T05:00:00Z","files":{},"format":1,"switches":{"youtube":false}}

        """

    func testReadsTheSampleEveryAppIsTestedWith() throws {
        let keys = ListUpdater.keys(in: Self.sampleKey)
        XCTAssertEqual(keys.count, 1, "the comment isn't a key")
        let json = try XCTUnwrap(ListUpdater.verified(Data(Self.sample.utf8), keys: keys))
        let manifest = try ListUpdater.Manifest(json: json)
        XCTAssertEqual(manifest.built, try Date("2027-01-04T05:00:00Z", strategy: .iso8601))
        XCTAssertEqual(manifest.switches, ["youtube": false])
        // With another key beside it, as while a key is being replaced.
        XCTAssertNotNil(ListUpdater.verified(Data(Self.sample.utf8), keys: ListServer.keys + keys))
    }

    /// A damaged line in lists/list-keys.txt would quietly stop updates.
    func testEveryKeyInTheAppCanBeRead() throws {
        let file = try XCTUnwrap(Bundle.main.url(forResource: "list-keys", withExtension: "txt"))
        let lines = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline)
        XCTAssertEqual(ListUpdater.bundledKeys().count, lines.filter { !$0.hasPrefix("#") }.count)
    }

    func testAnythingElseIsRefused() {
        let keys = ListUpdater.keys(in: Self.sampleKey)
        for (name, file) in [
            "a changed switch": Self.sample.replacingOccurrences(of: "false", with: "true"),
            "a byte more": Self.sample + " ",
            "no last newline": String(Self.sample.dropLast()),
            "no signature": String(Self.sample.drop { $0 != "{" }),
            "only a signature": String(Self.sample.prefix { $0 != "\n" }),
            "an empty first line": "\n" + Self.sample,
            "nothing": "",
        ] {
            XCTAssertNil(ListUpdater.verified(Data(file.utf8), keys: keys), name)
        }
        XCTAssertNil(ListUpdater.verified(Data(Self.sample.utf8), keys: ListServer.keys), "another key")
        XCTAssertNil(ListUpdater.verified(Data(Self.sample.utf8), keys: []))
    }

    /// Nothing from a manifest that isn't accepted is used, its switches included.
    func testOnlyASignedManifestThatIsntOlderCounts() async {
        let lists = ListUpdater(folder: folder, defaults: defaults, keys: ListServer.keys)
        let session = ListServer.session()
        func isYouTubeOn() -> Bool { RemoteSwitches.isOn(RemoteSwitches.youTube, defaults: defaults) }

        ListServer.serve(makeSet("one.invalid"), switches: #"{"youtube":false}"#, signedBy: P256.Signing.PrivateKey())
        await lists.update(using: session)
        XCTAssertNotNil(lists.lastError)
        ListServer.serve(makeSet("one.invalid"), built: nil, switches: #"{"youtube":false}"#)
        await lists.update(using: session)
        XCTAssertNotNil(lists.lastError)
        XCTAssertNil(lists.downloadedBlocklist())
        XCTAssertTrue(isYouTubeOn())

        ListServer.serve(makeSet("two.invalid"), built: "2027-02-01T00:00:00Z", switches: #"{"youtube":false}"#)
        await lists.update(using: session)
        XCTAssertNil(lists.lastError)
        XCTAssertEqual(lists.generation, 1)
        XCTAssertFalse(isYouTubeOn())

        // An older one, also after the app starts again.
        let again = ListUpdater(folder: folder, defaults: defaults, keys: ListServer.keys)
        ListServer.serve(makeSet("one.invalid"), built: "2027-01-31T23:59:59Z")
        await again.update(using: session)
        XCTAssertNotNil(again.lastError)
        XCTAssertEqual(again.generation, 0)
        XCTAssertFalse(isYouTubeOn())
    }

    func testWithoutAKeyNothingIsDownloadedOrKept() async throws {
        XCTAssertTrue(ListUpdater.keys(in: "# no key yet\n\nnot a key\n").isEmpty)
        let signed = ListUpdater(folder: folder, defaults: defaults, keys: ListServer.keys)
        ListServer.serve(makeSet("one.invalid"))
        await signed.update(using: ListServer.session())
        XCTAssertNotNil(signed.downloadedBlocklist())

        let lists = ListUpdater(folder: folder, defaults: defaults, keys: [])
        XCTAssertNil(lists.downloadedBlocklist())
        ListServer.serve(makeSet("two.invalid"))
        await lists.update(using: ListServer.session())
        XCTAssertEqual(ListServer.requests, 0)
        XCTAssertNil(lists.downloadedBlocklist())
    }

    /// Lists and switches from a version that didn't check signatures go.
    func testUnsignedLeftoversArentUsed() throws {
        try write(makeSet("one.invalid"), to: folder)
        RemoteSwitches.save([RemoteSwitches.youTube: false], defaults: defaults)
        defaults.set(Date.now, forKey: "listsUpdated")
        let lists = ListUpdater(folder: folder, defaults: defaults, keys: ListServer.keys)
        XCTAssertNil(lists.downloadedBlocklist())
        XCTAssertNil(lists.lastUpdate, "so new ones are fetched right away")
        XCTAssertTrue(RemoteSwitches.isOn(RemoteSwitches.youTube, defaults: defaults))
    }
}

/// Checking for lists each time the app comes back on screen.
@MainActor
final class ListScheduleTests: XCTestCase {
    func testOnceADayAndNotOftenerThanHourlyAfterAFailure() async {
        let suite = "schedule-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let lists = ListUpdater(folder: folder, defaults: defaults, keys: ListServer.keys)
        let session = ListServer.session()
        var checks = 0
        func counted() -> URLSession {
            checks += 1
            return session
        }
        func check(after hours: Double) async {
            await lists.updateIfDue(using: counted(), now: Date.now.addingTimeInterval(hours * 3_600))
        }

        ListServer.serve([:], missing: "manifest.signed")
        await check(after: 0)
        await check(after: 0.5)
        XCTAssertEqual(checks, 1)
        XCTAssertNotNil(lists.lastError)

        ListServer.serve([:])
        await check(after: 1.1)
        XCTAssertEqual(checks, 2)
        XCTAssertNil(lists.lastError)
        await check(after: 20)
        XCTAssertEqual(checks, 2, "checked less than a day ago")
        await check(after: 25)
        XCTAssertEqual(checks, 3)
    }

    func testWaitingForTheFirstListsHasALimit() async {
        let blocker = ContentBlocker()
        let start = ContinuousClock.now
        await blocker.waitForLists(atMost: .milliseconds(200))
        // The limit is for all pages together.
        await blocker.waitForLists(atMost: .seconds(30))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
        await blocker.load()
        XCTAssertNotEqual(blocker.status, .loading)
    }
}

/// Answers the list updater's requests from memory.
private final class ListServer: URLProtocol {
    private static let key = P256.Signing.PrivateKey()
    /// What an updater needs to accept these lists.
    static var keys: [P256.Signing.PublicKey] { [key.publicKey] }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var files: [String: Data] = [:]
    private nonisolated(unsafe) static var asked = 0
    /// Requests since the last `serve`.
    static var requests: Int { lock.withLock { asked } }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ListServer.self]
        return URLSession(configuration: configuration)
    }

    static func serve(_ set: [String: Data], missing: String? = nil, built: String? = "2027-01-04T05:00:00Z",
                      switches: String = "{}", signedBy signer: P256.Signing.PrivateKey? = nil) {
        let entries = set.map { #""\#($0.key)":{"sha256":"\#(ListUpdater.sha256($0.value))","size":\#($0.value.count)}"# }
        let date = built.map { #""built":"\#($0)","# } ?? ""
        let json = Data(#"{\#(date)"format":1,"files":{\#(entries.joined(separator: ","))},"switches":\#(switches)}"#.utf8)
        var all = set
        if let signature = try? (signer ?? key).signature(for: json) {
            all["manifest.signed"] = Data((signature.derRepresentation.base64EncodedString() + "\n").utf8) + json
        }
        if let missing { all[missing] = nil }
        lock.withLock {
            files = all
            asked = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let name = String(url.path.split(separator: "/v1/").last ?? "")
        let data = Self.lock.withLock {
            Self.asked += 1
            return Self.files[name]
        }
        let response = HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let data { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
