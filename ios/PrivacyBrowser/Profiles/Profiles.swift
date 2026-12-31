import Foundation
import Observation
import Security

/// How a profile reaches the internet. Raw values match the network engine.
enum ProfileKind: String, Codable, CaseIterable, Identifiable {
    case direct, socks5, http, https, ssh, vless, tor

    var id: String { rawValue }

    var name: String {
        switch self {
        case .direct: "Direct"
        case .socks5: "SOCKS5 Proxy"
        case .http: "HTTP Proxy"
        case .https: "HTTPS Proxy"
        case .ssh: "SSH Server"
        case .vless: "VLESS / Reality"
        case .tor: "Tor"
        }
    }

    var defaultPort: Int {
        switch self {
        case .socks5: 1080
        case .http: 8080
        case .https: 443
        case .ssh: 22
        case .vless: 443
        case .direct, .tor: 0
        }
    }

    /// Kinds the user can add by hand. Direct and Tor always exist.
    static let addable: [ProfileKind] = [.socks5, .http, .https, .ssh, .vless]
}

struct VLESSSettings: Codable, Hashable {
    var uuid = ""
    var flow: String?
    var security: String?
    var sni: String?
    var fp: String?
    var pbk: String?
    var sid: String?
    var spx: String?
    var type: String?
    var path: String?
    var hostHeader: String?
    var serviceName: String?
    var alpn: String?
    var encryption: String?
    var pqv: String?
}

/// One way out to the internet: straight out, the user's own server, or Tor.
/// Field names match the network engine's JSON.
struct BrowsingProfile: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var country: String?
    var kind: ProfileKind
    var host: String?
    var port: Int?
    var username: String?
    var password: String?
    var sni: String?
    var sshHostKey: String?
    var sshPrivateKey: String?
    var sshKeyPassphrase: String?
    var vless: VLESSSettings?
    var bypass: [String]?

    static let directID = "direct"
    static let torID = "tor"

    static let direct = BrowsingProfile(id: directID, name: "Direct", kind: .direct)
    static let tor = BrowsingProfile(id: torID, name: "Tor", kind: .tor)

    /// Tor leaving in one country, "tor-de" for Germany. Not saved anywhere:
    /// the id says it all, and the network engine knows every one of them
    /// (netcore/tor_countries.go). Several work at the same time.
    static func tor(country code: String) -> BrowsingProfile {
        let name = Locale.current.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased()
        return BrowsingProfile(id: "\(torID)-\(code.lowercased())", name: "Tor: \(name)", country: code.uppercased(), kind: .tor)
    }

    /// The profile for an id such as "tor-de", nil for any other.
    static func torCountry(id: String?) -> BrowsingProfile? {
        guard let id, id.hasPrefix("\(torID)-") else { return nil }
        let code = id.dropFirst(torID.count + 1)
        guard code.count == 2, code.allSatisfy({ ("a"..."z").contains($0) }) else { return nil }
        return tor(country: String(code))
    }

    init(id: String = UUID().uuidString.lowercased(), name: String, country: String? = nil, kind: ProfileKind,
         host: String? = nil, port: Int? = nil, username: String? = nil, password: String? = nil) {
        self.id = id
        self.name = name
        self.country = country
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    /// Whether web views for this profile go through the network engine.
    var usesProxy: Bool { kind != .direct }

    var flag: String { Self.flag(for: country) }

    var subtitle: String {
        switch kind {
        case .direct: "No proxy"
        case .tor: country == nil ? "The Tor network" : "The Tor network, leaving in this country only"
        default:
            if let host, let port { "\(kind.name) · \(host):\(port)" } else { kind.name }
        }
    }

    /// The emoji flag for a two-letter country code, or a globe.
    static func flag(for country: String?) -> String {
        guard let code = country?.uppercased(), code.count == 2,
              code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }) else { return "🌐" }
        var flag = ""
        for scalar in code.unicodeScalars {
            if let regional = UnicodeScalar(0x1F1E6 - 0x41 + scalar.value) {
                flag.unicodeScalars.append(regional)
            }
        }
        return flag
    }
}

/// Sends a site through a given profile whatever profile the tab uses.
struct SiteRule: Codable, Hashable, Identifiable {
    var site: String
    var profileId: String
    var id: String { site }
}

enum DNSMode: String, Codable, CaseIterable, Identifiable {
    case system, preset, custom
    var id: String { rawValue }
}

/// Tor bridges disguise Tor where it's blocked.
enum BridgeMode: String, Codable, CaseIterable, Identifiable {
    /// The saved choice. obfs4 was one in earlier test builds; those people
    /// still need a bridge.
    init(saved: String?) {
        self = saved == "obfs4" ? .snowflake : BridgeMode(rawValue: saved ?? "") ?? .none
    }

    case none, snowflake, webtunnel, custom
    var id: String { rawValue }
    /// Uses the Tor Project's own list, not lines the person pasted.
    var isBuiltin: Bool { self == .snowflake || self == .webtunnel }

    var name: String {
        switch self {
        case .none: "No Bridges"
        case .snowflake: "Snowflake (built-in)"
        case .webtunnel: "WebTunnel (built-in)"
        case .custom: "My Own Bridges"
        }
    }
}

/// Profiles, private DNS and Tor settings. Profiles hold passwords and keys,
/// so they live in the Keychain; the rest is in UserDefaults.
/// Tabs that share cookies, logins and site data with each other only,
/// optionally through a country profile.
struct TabGroup: Codable, Identifiable, Hashable {
    enum Colour: String, Codable, CaseIterable {
        case teal, blue, purple, pink, orange, green
    }

    var id = UUID()
    var name: String
    var colour: Colour = .teal
    /// The group's country profile, or nil to follow the default.
    var profileID: String?

    /// The name the group's web views sign in to the engine with. It stays
    /// the same when the group's country changes.
    var engineUser: String { "group-" + id.uuidString.lowercased() }
}

@MainActor
@Observable
final class ProfileStore {
    private enum Key {
        static let defaultProfile = "defaultProfileID"
        static let rules = "siteRules"
        static let dnsMode = "dnsMode"
        static let dnsPreset = "dnsPreset"
        static let dnsCustomURL = "dnsCustomURL"
        static let nextDNSID = "nextDNSID"
        static let torEnabled = "torEnabled"
        static let torExitCountry = "torExitCountry"
        static let bridgeMode = "torBridgeMode"
        static let customBridges = "torCustomBridges"
        static let desktopSites = "desktopSites"
        static let groups = "tabGroups"
    }

    private let defaults: UserDefaults
    private let keychain: ProfileKeychain

    /// The user's own servers and accounts, not Direct or Tor.
    private(set) var customProfiles: [BrowsingProfile]
    /// True when there are saved profiles but they couldn't be read. Nothing
    /// may load then, since tabs that use a server would go out directly, and
    /// nothing is saved over them. Cleared by readAgain or startOver.
    private(set) var unreadable = false
    static let unreadableMessage = "Your saved servers couldn't be read, so nothing was opened. Try again, or go on without them in Settings > Country Profiles."
    var defaultProfileID: String { didSet { defaults.set(defaultProfileID, forKey: Key.defaultProfile) } }
    var rules: [SiteRule] { didSet { save(rules, Key.rules) } }

    var dnsMode: DNSMode { didSet { defaults.set(dnsMode.rawValue, forKey: Key.dnsMode) } }
    var dnsPresetID: String { didSet { defaults.set(dnsPresetID, forKey: Key.dnsPreset) } }
    var dnsCustomURL: String { didSet { defaults.set(dnsCustomURL, forKey: Key.dnsCustomURL) } }
    var nextDNSID: String { didSet { defaults.set(nextDNSID, forKey: Key.nextDNSID) } }

    var torEnabled: Bool { didSet { defaults.set(torEnabled, forKey: Key.torEnabled) } }
    /// Two-letter code, or "" for any country.
    var torExitCountry: String { didSet { defaults.set(torExitCountry, forKey: Key.torExitCountry) } }
    var bridgeMode: BridgeMode { didSet { defaults.set(bridgeMode.rawValue, forKey: Key.bridgeMode) } }
    var customBridges: String { didSet { defaults.set(customBridges, forKey: Key.customBridges) } }

    /// Sites the user asked to see as on a computer.
    var desktopSites: [String] { didSet { defaults.set(desktopSites, forKey: Key.desktopSites) } }

    /// Tab groups, kept between launches with their cookies.
    var groups: [TabGroup] { didSet { save(groups, Key.groups) } }

    init(defaults: UserDefaults = .standard, keychain: ProfileKeychain = ProfileKeychain()) {
        self.defaults = defaults
        self.keychain = keychain
        let saved = keychain.load()
        customProfiles = saved ?? []
        defaultProfileID = defaults.string(forKey: Key.defaultProfile) ?? BrowsingProfile.directID
        rules = Self.load([SiteRule].self, Key.rules, defaults) ?? []
        dnsMode = DNSMode(rawValue: defaults.string(forKey: Key.dnsMode) ?? "") ?? .system
        dnsPresetID = DNSPreset.replacement(for: defaults.string(forKey: Key.dnsPreset) ?? "quad9")
        dnsCustomURL = defaults.string(forKey: Key.dnsCustomURL) ?? ""
        nextDNSID = defaults.string(forKey: Key.nextDNSID) ?? ""
        torEnabled = defaults.bool(forKey: Key.torEnabled)
        torExitCountry = defaults.string(forKey: Key.torExitCountry) ?? ""
        bridgeMode = BridgeMode(saved: defaults.string(forKey: Key.bridgeMode))
        customBridges = defaults.string(forKey: Key.customBridges) ?? ""
        desktopSites = defaults.stringArray(forKey: Key.desktopSites) ?? []
        groups = Self.load([TabGroup].self, Key.groups, defaults) ?? []
        unreadable = saved == nil
        checkDefault()
    }

    private func checkDefault() {
        if !unreadable, profile(id: defaultProfileID) == nil { defaultProfileID = BrowsingProfile.directID }
    }

    /// Tries the saved profiles again, if they couldn't be read. Returns true
    /// if that worked, so tabs can take their profiles.
    func readAgain() -> Bool {
        guard unreadable, let saved = keychain.load() else { return false }
        customProfiles = saved
        unreadable = false
        checkDefault()
        return true
    }

    /// Goes on without the saved profiles, when the person chose to: they're deleted.
    func startOver() {
        unreadable = false
        checkDefault()
        saveProfiles()
    }

    private func saveProfiles() {
        if !unreadable { keychain.save(customProfiles) }
    }

    /// Every profile a tab can use: Direct, Tor when on, then the user's own.
    var profiles: [BrowsingProfile] {
        var all = [BrowsingProfile.direct]
        if torEnabled { all.append(.tor) }
        return all + customProfiles
    }

    func profile(id: String?) -> BrowsingProfile? {
        guard let id else { return nil }
        // Tor and its countries also while Tor is off: their pages then stay
        // closed, rather than going out through the default.
        if id == BrowsingProfile.torID { return .tor }
        return BrowsingProfile.torCountry(id: id) ?? profiles.first { $0.id == id }
    }

    /// The profiles to offer where `id` is chosen now. A Tor country, or Tor
    /// while it's off, is only among them once it's chosen; the full list of
    /// countries is TorCountryList.
    func choices(including id: String?) -> [BrowsingProfile] {
        var all = profiles
        guard let chosen = profile(id: id), !all.contains(where: { $0.id == chosen.id }) else { return all }
        all.insert(chosen, at: all.lastIndex { $0.kind == .direct || $0.kind == .tor }.map { $0 + 1 } ?? 0)
        return all
    }

    /// The profile for a new tab. Falls back to Direct only if the chosen one
    /// was deleted; a profile that's down still fails closed.
    var defaultProfile: BrowsingProfile { profile(id: defaultProfileID) ?? .direct }

    /// The default for a new tab, kept while the profiles can't be read.
    var newTabProfileID: String { unreadable ? defaultProfileID : defaultProfile.id }

    func add(_ new: [BrowsingProfile]) {
        customProfiles.append(contentsOf: new)
        saveProfiles()
    }

    func update(_ profile: BrowsingProfile) {
        guard let index = customProfiles.firstIndex(where: { $0.id == profile.id }) else { return }
        customProfiles[index] = profile
        saveProfiles()
    }

    func delete(id: String) {
        customProfiles.removeAll { $0.id == id }
        rules.removeAll { $0.profileId == id }
        if defaultProfileID == id { defaultProfileID = BrowsingProfile.directID }
        for index in groups.indices where groups[index].profileID == id { groups[index].profileID = nil }
        saveProfiles()
    }

    func group(id: UUID?) -> TabGroup? {
        guard let id else { return nil }
        return groups.first { $0.id == id }
    }

    /// The profile a group's tabs go out through.
    func profile(for group: TabGroup) -> BrowsingProfile {
        profile(id: group.profileID) ?? defaultProfile
    }

    func move(from source: IndexSet, to destination: Int) {
        customProfiles.move(fromOffsets: source, toOffset: destination)
        saveProfiles()
    }

    func setRule(site: String, profileID: String?) {
        // Also a whole address someone pasted.
        var typed = site.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.hasPrefix("*.") { typed.removeFirst(2) }
        let host = URL(string: typed.contains("://") ? typed : "https://" + typed)?.host() ?? typed
        let site = Site.normalized(host.hasSuffix(".") ? String(host.dropLast()) : host)
        guard !site.isEmpty else { return }
        rules.removeAll { $0.site == site }
        if let profileID { rules.append(SiteRule(site: site, profileId: profileID)) }
        rules.sort { $0.site < $1.site }
    }

    /// The profile a site always uses in every tab, if it has a rule. Matches
    /// as the network engine does (config.go, matchSite); first rule wins.
    func ruleProfile(for host: String?) -> BrowsingProfile? {
        guard !rules.isEmpty, let host = host?.lowercased() else { return nil }
        let clean = host.hasSuffix(".") ? String(host.dropLast()) : host
        return rules.first { rule in
            let site = rule.site.hasPrefix("*.") ? String(rule.site.dropFirst(2)) : rule.site
            return profile(id: rule.profileId) != nil && (clean == site || clean.hasSuffix("." + site))
        }
        .flatMap { profile(id: $0.profileId) }
    }

    /// The profile a site rule puts a tab on when it opens a page on `host`,
    /// or nil if the tab goes its own way, through the profile `own`. The whole
    /// page goes through it, not only what comes from the site itself, so
    /// nothing on the page sees the real address. `current` is what the tab is
    /// on now by a rule. With `stays` it keeps that on sites without a rule:
    /// while the page itself leads there (a sign-in, a payment, a redirect),
    /// not the person. A rule to Direct covers the site's own addresses only,
    /// as the engine does by itself: the rest of the page would lose its
    /// protection.
    func ruleAfter(host: String?, current: String?, own: String, stays: Bool) -> String? {
        if unreadable { return current }
        if let rule = ruleProfile(for: host), rule.usesProxy { return rule.id == own ? nil : rule.id }
        guard stays, let current, profile(id: current) != nil, rules.contains(where: { $0.profileId == current }) else { return nil }
        return current
    }

    /// Whether any site always goes through a proxy, server or Tor.
    var rulesUseProxy: Bool {
        rules.contains { profile(id: $0.profileId)?.usesProxy == true }
    }

    func wantsDesktop(_ host: String?) -> Bool {
        guard let host else { return false }
        let site = Site.normalized(host)
        return desktopSites.contains { site == $0 || site.hasSuffix("." + $0) }
    }

    func setDesktop(_ on: Bool, for host: String) {
        let site = Site.normalized(host)
        desktopSites.removeAll { $0 == site }
        if on { desktopSites.append(site); desktopSites.sort() }
    }

    // MARK: - Private DNS

    /// The DoH address in use, or nil for the system's DNS.
    func dohURL(presets: [DNSPreset]) -> (url: String, bootstrap: [String])? {
        switch dnsMode {
        case .system:
            return nil
        case .custom:
            let url = dnsCustomURL.trimmingCharacters(in: .whitespaces)
            return url.hasPrefix("https://") ? (url, []) : nil
        case .preset:
            guard let preset = presets.first(where: { $0.id == dnsPresetID }) else { return nil }
            if preset.needsId == true {
                let id = nextDNSID.trimmingCharacters(in: .whitespaces)
                guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
                return (preset.url + id, preset.bootstrap)
            }
            return (preset.url, preset.bootstrap)
        }
    }

    // MARK: - Engine config

    /// The JSON the network engine runs on.
    func engineConfig(token: String, torSocksPort: Int, presets: [DNSPreset]) -> Data {
        struct DNS: Encodable { var mode: String; var url: String?; var bootstrap: [String]? }
        struct Config: Encodable {
            var token: String
            var profiles: [BrowsingProfile]
            var dns: DNS
            var rules: [SiteRule]
            var torSocksPort: Int
            var appProfile: String
            var aliases: [String: String]
        }
        var dns = DNS(mode: "system")
        if let doh = dohURL(presets: presets) {
            dns = DNS(mode: "doh", url: doh.url, bootstrap: doh.bootstrap.isEmpty ? nil : doh.bootstrap)
        }
        // Tor is always listed: while it's off its port is 0, and the engine
        // refuses what asks for it.
        let profiles = torEnabled ? self.profiles : [BrowsingProfile.direct, .tor] + customProfiles
        // The engine has the Tor countries without being told.
        let ids = Set(profiles.map(\.id))
        let known = { (id: String) in ids.contains(id) || BrowsingProfile.torCountry(id: id) != nil }
        let config = Config(
            token: token,
            // With an exit country for all of Tor the engine makes sure of it:
            // Tor itself goes on using circuits of the country before.
            profiles: profiles.map { profile in
                guard profile.id == BrowsingProfile.torID, torExitCountry.count == 2 else { return profile }
                var tor = profile
                tor.country = torExitCountry.uppercased()
                return tor
            },
            dns: dns,
            rules: rules.filter { known($0.profileId) || $0.profileId == BrowsingProfile.directID },
            torSocksPort: torEnabled ? torSocksPort : 0,
            // Groups that follow the default sign in as "app", so changing
            // the default moves them too.
            appProfile: known(defaultProfileID) ? defaultProfileID : BrowsingProfile.directID,
            aliases: Dictionary(uniqueKeysWithValues: groups.map { group in
                (group.engineUser, group.profileID.flatMap { known($0) ? $0 : nil } ?? "app")
            })
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(config)) ?? Data()
    }

    // MARK: - Saving

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String, _ defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

/// A private DNS service from the network engine's list.
struct DNSPreset: Codable, Identifiable, Hashable {
    /// The service to use for a saved choice. Mullvad closed its public DNS in
    /// November 2026 and points people to Quad9; its ad blocking one becomes
    /// AdGuard's.
    static func replacement(for id: String) -> String {
        switch id {
        case "mullvad": "quad9"
        case "mullvad-adblock": "adguard"
        default: id
        }
    }

    var id: String
    var name: String
    var detail: String
    var url: String
    var bootstrap: [String]
    var needsId: Bool?
}

/// Keeps the user's profiles, with their passwords and keys, in the Keychain,
/// on this device only.
struct ProfileKeychain {
    var service = "app.onebrowser.profiles"
    var account = "profiles"

    /// The saved profiles, empty if there are none, or nil if they couldn't be
    /// read: the Keychain is locked right after a restart, for example.
    func load() -> [BrowsingProfile]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode([BrowsingProfile].self, from: data)
    }

    func save(_ profiles: [BrowsingProfile]) {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    func deleteAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
