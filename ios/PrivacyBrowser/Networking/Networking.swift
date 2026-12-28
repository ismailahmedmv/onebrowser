import CryptoKit
import Foundation
import Network
import Observation
import Onecore
import WebKit

/// Runs the network engine (netcore/, built by tools/build_netcore.sh) and
/// tells web views how to reach it. Each tab's website data store points at
/// the engine on 127.0.0.1 with its profile's id as the SOCKS5 user name and
/// a token made fresh at each launch as the password.
@MainActor
@Observable
final class NetworkEngine {
    enum State: Equatable {
        case stopped
        case running(port: Int)
        case failed(String)
    }

    private(set) var state: State = .stopped
    /// Private DNS services offered in Settings.
    let dnsPresets: [DNSPreset]

    @ObservationIgnored private let engine: OnecoreEngine?
    @ObservationIgnored let token: String
    @ObservationIgnored private var dataStores: [String: WKWebsiteDataStore] = [:]
    /// Every store that goes through the engine, private tabs' too, and the
    /// user name it signs in with.
    @ObservationIgnored private var routes: [Route] = []

    private struct Route {
        weak var store: WKWebsiteDataStore?
        let user: String
        var port: Int
    }

    init() {
        engine = OnecoreNewEngine()
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        let presetsJSON = OnecoreDNSPresetsJSON()
        dnsPresets = (try? JSONDecoder().decode([DNSPreset].self, from: Data(presetsJSON.utf8))) ?? []
    }

    var port: Int? {
        if case .running(let port) = state { return port }
        return nil
    }

    /// Starts the engine, or applies a new config if it's running.
    func apply(_ profiles: ProfileStore, torSocksPort: Int) {
        guard let engine else {
            state = .failed("The network engine is missing from this build.")
            return
        }
        let json = String(decoding: profiles.engineConfig(token: token, torSocksPort: torSocksPort, presets: dnsPresets), as: UTF8.self)
        do {
            var port = 0
            try engine.start(json, ret0_: &port)
            if state != .running(port: port) {
                state = .running(port: port)
                repoint()
            }
        } catch {
            // Not the old settings: they may send pages another way than the
            // person just chose.
            refuse(error.localizedDescription)
        }
    }

    /// Stops the engine, so pages that go through it don't load until `apply` works.
    func refuse(_ reason: String) {
        engine?.stop()
        state = .failed(reason)
        repoint()
    }

    /// Points every store at the engine's port, which changed.
    private func repoint() {
        for index in routes.indices {
            guard let store = routes[index].store else { continue }
            routes[index].port = point(store, user: routes[index].user)
        }
    }

    /// The local port a store is pointed at, or nil if it goes straight out.
    func port(for store: WKWebsiteDataStore) -> Int? {
        routes.first { $0.store === store }?.port
    }

    /// Closes a profile's open connections, so pages make new ones.
    func closeConnections(of profileID: String) {
        engine?.closeProfileConnections(profileID)
    }

    func stop() {
        engine?.stop()
        state = .stopped
    }

    // MARK: - Web views

    /// Whether a tab with this profile must go through the engine: any proxy
    /// or Tor, and Direct when it needs it (AppNetwork.directThroughEngine).
    func needsEngine(_ profile: BrowsingProfile, throughEngine: Bool) -> Bool {
        profile.usesProxy || throughEngine
    }

    /// The website data store for normal tabs of a profile. Each profile keeps
    /// its own cookies and storage, so sites can't link your countries.
    /// Direct uses the app's default store, through the engine only when
    /// private DNS is on or a site always uses a profile.
    func dataStore(for profile: BrowsingProfile, throughEngine: Bool) -> WKWebsiteDataStore {
        if profile.id == BrowsingProfile.directID {
            let store = WKWebsiteDataStore.default()
            routeDirect(store, throughEngine: throughEngine)
            return store
        }
        if let store = dataStores[profile.id] { return store }
        let store = WKWebsiteDataStore(forIdentifier: Self.storeIdentifier(for: profile.id))
        configure(store, profileID: profile.id)
        dataStores[profile.id] = store
        return store
    }

    /// Points a Direct tab's store at the engine, or straight out.
    func routeDirect(_ store: WKWebsiteDataStore, throughEngine: Bool) {
        if throughEngine {
            configure(store, profileID: BrowsingProfile.directID)
        } else {
            routes.removeAll { $0.store === store }
            store.proxyConfigurations = []
        }
    }

    /// A tab group's store: its own cookies, routed through the engine under
    /// the group's sign-in name, so a new country needs no new store.
    func dataStore(for group: TabGroup) -> WKWebsiteDataStore {
        if let store = dataStores[group.engineUser] { return store }
        let store = WKWebsiteDataStore(forIdentifier: group.id)
        configure(store, profileID: group.engineUser)
        dataStores[group.engineUser] = store
        return store
    }

    /// The store a group's tabs use on sites with a rule: still the group's
    /// own cookies, but signed in as the rule's profile.
    func dataStore(for group: TabGroup, rule profile: BrowsingProfile) -> WKWebsiteDataStore {
        let key = Self.ruleKey(group, profile.id)
        if let store = dataStores[key] { return store }
        let store = WKWebsiteDataStore(forIdentifier: Self.ruleIdentifier(key))
        configure(store, profileID: profile.id)
        dataStores[key] = store
        return store
    }

    private static func ruleKey(_ group: TabGroup, _ profileID: String) -> String { "\(group.engineUser)-rule-\(profileID)" }

    /// A stable UUID for a group's store on a rule's profile.
    private static func ruleIdentifier(_ key: String) -> UUID {
        let hash = Array(SHA256.hash(data: Data(key.utf8)))
        return UUID(uuid: (hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], (hash[6] & 0x0F) | 0x40, hash[7],
                           (hash[8] & 0x3F) | 0x80, hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]))
    }

    /// Removes a deleted group's cookies and storage, also those on the
    /// profiles its tabs could be put on by a site rule.
    func removeData(for group: TabGroup, profileIDs: [String]) async {
        await Self.empty(dataStore(for: group))
        dataStores[group.engineUser] = nil
        try? await WKWebsiteDataStore.remove(forIdentifier: group.id)
        for id in profileIDs { await removeRuleData(for: group, profileID: id) }
    }

    private func removeRuleData(for group: TabGroup, profileID: String) async {
        let key = Self.ruleKey(group, profileID), identifier = Self.ruleIdentifier(key)
        guard await WKWebsiteDataStore.allDataStoreIdentifiers.contains(identifier) else { return }
        await Self.empty(dataStores[key] ?? WKWebsiteDataStore(forIdentifier: identifier))
        dataStores[key] = nil
        try? await WKWebsiteDataStore.remove(forIdentifier: identifier)
    }

    /// A throwaway store for a private tab, routed like its profile.
    func privateDataStore(for profile: BrowsingProfile, throughEngine: Bool) -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore.nonPersistent()
        if needsEngine(profile, throughEngine: throughEngine) {
            configure(store, profileID: profile.id)
        }
        return store
    }

    /// Sends a store through the engine from now on.
    private func configure(_ store: WKWebsiteDataStore, profileID: String) {
        routes.removeAll { $0.store == nil || $0.store === store }
        routes.append(Route(store: store, user: profileID, port: point(store, user: profileID)))
    }

    /// If the engine isn't running the port is one nothing listens on, so
    /// pages fail instead of going out directly. Returns the port.
    private func point(_ store: WKWebsiteDataStore, user: String) -> Int {
        let port = self.port ?? 9
        var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(
            host: "127.0.0.1", port: NWEndpoint.Port(integerLiteral: UInt16(clamping: port))))
        proxy.applyCredential(username: user, password: token)
        // Never fall back to going out directly.
        proxy.allowFailover = false
        store.proxyConfigurations = [proxy]
        return port
    }

    /// A URLSession that goes out the same way as a tab on this profile, for
    /// the app's own downloads (list updates). Fails rather than going direct.
    func session(for profileID: String, throughEngine: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        if profileID != BrowsingProfile.directID || throughEngine {
            let port = NWEndpoint.Port(integerLiteral: UInt16(clamping: self.port ?? 9))
            var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: port))
            proxy.applyCredential(username: profileID, password: token)
            proxy.allowFailover = false
            configuration.proxyConfigurations = [proxy]
        }
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration)
    }

    /// Removes a deleted profile's cookies and storage, also what tab groups
    /// kept on it by a site rule.
    func removeData(for profileID: String, groups: [TabGroup]) async {
        for group in groups { await removeRuleData(for: group, profileID: profileID) }
        await Self.empty(dataStores[profileID] ?? WKWebsiteDataStore(forIdentifier: Self.storeIdentifier(for: profileID)))
        dataStores[profileID] = nil
        try? await WKWebsiteDataStore.remove(forIdentifier: Self.storeIdentifier(for: profileID))
    }

    /// Clears a store before it's removed: WebKit refuses to remove one that a
    /// closing web view still holds, which would leave its cookies behind.
    private static func empty(_ store: WKWebsiteDataStore) async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// Clears every profile's cookies and storage.
    func clearAllProfileData() async {
        for identifier in await WKWebsiteDataStore.allDataStoreIdentifiers {
            let store = WKWebsiteDataStore(forIdentifier: identifier)
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
    }

    /// A stable UUID per profile id, so a profile finds its cookies again.
    static func storeIdentifier(for profileID: String) -> UUID {
        if let uuid = UUID(uuidString: profileID) { return uuid }
        // Fixed ids (tor) get a UUID made from their name.
        var bytes = [UInt8](repeating: 0, count: 16)
        for (i, byte) in Array(("onebrowser-" + profileID).utf8).enumerated() {
            bytes[i % 16] = bytes[i % 16] &* 31 &+ byte
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    // MARK: - Tests and imports

    struct TestResult: Decodable {
        var ok: Bool
        var latencyMs: Int?
        var ip: String?
        var country: String?
        var error: String?
        var sshHostKey: String?
    }

    /// Connects through a profile and reports the address and country sites see.
    func test(_ profileID: String) async -> TestResult {
        guard let engine else { return TestResult(ok: false, error: "The network engine is missing.") }
        let json = await Task.detached { engine.testProfile(profileID, timeoutMs: 20_000) }.value
        return (try? JSONDecoder().decode(TestResult.self, from: Data(json.utf8)))
            ?? TestResult(ok: false, error: "The test didn't finish.")
    }

    /// Reads a vless://, socks5://, http(s)://, ssh:// link or host:port:user:pass.
    nonisolated static func parseLink(_ link: String) throws -> BrowsingProfile {
        var error: NSError?
        let json = OnecoreParseLink(link, &error)
        if let error { throw error }
        var profile = try JSONDecoder().decode(BrowsingProfile.self, from: Data(json.utf8))
        profile.id = UUID().uuidString.lowercased()
        return profile
    }

    enum Account {
        case webshare(apiKey: String)
        case nordSocks(user: String, password: String)
        case nordHTTPS(user: String, password: String, country: String)
        case pia(user: String, password: String)
    }

    /// Lists the servers in an account the user already has.
    nonisolated static func importAccount(_ account: Account) async throws -> [BrowsingProfile] {
        let json: String = try await Task.detached {
            var error: NSError?
            let out: String
            switch account {
            case .webshare(let key): out = OnecoreWebshareProxies(key, &error)
            case .nordSocks(let user, let pw): out = OnecoreNordVPNSocksServers(user, pw, &error)
            case .nordHTTPS(let user, let pw, let country): out = OnecoreNordVPNHTTPSServers(user, pw, country, 3, &error)
            case .pia(let user, let pw): out = OnecorePIASocksServers(user, pw, &error)
            }
            if let error { throw error }
            return out
        }.value
        var profiles = try JSONDecoder().decode([BrowsingProfile].self, from: Data(json.utf8))
        for i in profiles.indices { profiles[i].id = UUID().uuidString.lowercased() }
        return profiles
    }
}
