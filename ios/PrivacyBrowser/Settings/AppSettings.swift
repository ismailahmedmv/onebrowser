import Foundation
import Observation

enum SearchEngine: String, CaseIterable, Identifiable {
    case duckDuckGo, startpage, braveSearch, ecosia, google

    var id: String { rawValue }

    var name: String {
        switch self {
        case .duckDuckGo: "DuckDuckGo"
        case .startpage: "Startpage"
        case .braveSearch: "Brave Search"
        case .ecosia: "Ecosia"
        case .google: "Google"
        }
    }

    func searchURL(for query: String) -> URL? {
        let base: String
        switch self {
        case .duckDuckGo: base = "https://duckduckgo.com/"
        case .startpage: base = "https://www.startpage.com/sp/search"
        case .braveSearch: base = "https://search.brave.com/search"
        case .ecosia: base = "https://www.ecosia.org/search"
        case .google: base = "https://www.google.com/search"
        }
        var components = URLComponents(string: base)
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }
}

/// The user's settings, kept in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let searchEngine = "searchEngine"
        static let blockTrackers = "blockTrackers"
        static let blockPopups = "blockPopups"
        static let cleanTrackingLinks = "cleanTrackingLinks"
        static let httpsOnly = "httpsOnly"
        static let shieldsDownSites = "shieldsDownSites"
        static let popupsAllowedSites = "popupsAllowedSites"
        static let totalBlocked = "totalBlocked"
        static let alwaysPrivate = "alwaysPrivate"
        static let restoreTabs = "restoreTabs"
        static let clearOnExit = "clearOnExit"
        static let lockPrivateTabs = "lockPrivateTabs"
        static let rejectCookieBanners = "rejectCookieBanners"
        static let fingerprintProtection = "fingerprintProtection"
        static let blockVideoAds = "blockVideoAds"
        /// The setting before it covered every site; its value is the first one of blockVideoAds.
        static let oldBlockYouTubeAds = "blockYouTubeAds"
        static let warnDangerousSites = "warnDangerousSites"
        /// Earlier versions could send crash reports. This one can't, so the choice goes.
        static let oldSendCrashReports = "sendCrashReports"
    }

    private let defaults: UserDefaults

    var searchEngine: SearchEngine {
        didSet { defaults.set(searchEngine.rawValue, forKey: Key.searchEngine) }
    }
    var blockTrackers: Bool {
        didSet { defaults.set(blockTrackers, forKey: Key.blockTrackers) }
    }
    var blockPopups: Bool {
        didSet { defaults.set(blockPopups, forKey: Key.blockPopups) }
    }
    var cleanTrackingLinks: Bool {
        didSet { defaults.set(cleanTrackingLinks, forKey: Key.cleanTrackingLinks) }
    }
    var httpsOnly: Bool {
        didSet { defaults.set(httpsOnly, forKey: Key.httpsOnly) }
    }
    /// Sites where the user turned Shields off, as hosts without "www.".
    var shieldsDownSites: [String] {
        didSet { defaults.set(shieldsDownSites, forKey: Key.shieldsDownSites) }
    }
    /// Sites where the user allowed pop-ups although "Block Pop-ups" is on.
    var popupsAllowedSites: [String] {
        didSet { defaults.set(popupsAllowedSites, forKey: Key.popupsAllowedSites) }
    }
    var totalBlocked: Int {
        didSet { defaults.set(totalBlocked, forKey: Key.totalBlocked) }
    }
    /// New tabs open as private tabs, each sealed off from every other tab.
    var alwaysPrivate: Bool {
        didSet { defaults.set(alwaysPrivate, forKey: Key.alwaysPrivate) }
    }
    /// Normal tabs come back after the app closes.
    var restoreTabs: Bool {
        didSet { defaults.set(restoreTabs, forKey: Key.restoreTabs) }
    }
    /// Closes every tab and clears all site data when the app is left.
    var clearOnExit: Bool {
        didSet { defaults.set(clearOnExit, forKey: Key.clearOnExit) }
    }
    /// Face ID, Touch ID or the passcode opens private tabs after the app was left.
    var lockPrivateTabs: Bool {
        didSet { defaults.set(lockPrivateTabs, forKey: Key.lockPrivateTabs) }
    }
    /// Cookie pop-ups are answered with "reject" and hidden.
    var rejectCookieBanners: Bool {
        didSet { defaults.set(rejectCookieBanners, forKey: Key.rejectCookieBanners) }
    }
    /// Sites get less detail about the device, and slightly different
    /// answers each session, so they can't recognise it.
    var fingerprintProtection: Bool {
        didSet { defaults.set(fingerprintProtection, forKey: Key.fingerprintProtection) }
    }
    /// Ads are removed from video players, on every site.
    var blockVideoAds: Bool {
        didSet { defaults.set(blockVideoAds, forKey: Key.blockVideoAds) }
    }
    /// Known phishing and malware sites show a warning first.
    var warnDangerousSites: Bool {
        didSet { defaults.set(warnDangerousSites, forKey: Key.warnDangerousSites) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.blockTrackers: true,
            Key.blockPopups: true,
            Key.cleanTrackingLinks: true,
            Key.httpsOnly: true,
            Key.restoreTabs: true,
            Key.rejectCookieBanners: true,
            Key.fingerprintProtection: true,
            Key.oldBlockYouTubeAds: true,
            Key.warnDangerousSites: true,
        ])
        // Only a choice the person made is saved, so everyone else gets the default.
        searchEngine = SearchEngine(rawValue: defaults.string(forKey: Key.searchEngine) ?? "") ?? .duckDuckGo
        blockTrackers = defaults.bool(forKey: Key.blockTrackers)
        blockPopups = defaults.bool(forKey: Key.blockPopups)
        cleanTrackingLinks = defaults.bool(forKey: Key.cleanTrackingLinks)
        httpsOnly = defaults.bool(forKey: Key.httpsOnly)
        shieldsDownSites = defaults.stringArray(forKey: Key.shieldsDownSites) ?? []
        popupsAllowedSites = defaults.stringArray(forKey: Key.popupsAllowedSites) ?? []
        totalBlocked = defaults.integer(forKey: Key.totalBlocked)
        alwaysPrivate = defaults.bool(forKey: Key.alwaysPrivate)
        restoreTabs = defaults.bool(forKey: Key.restoreTabs)
        clearOnExit = defaults.bool(forKey: Key.clearOnExit)
        lockPrivateTabs = defaults.bool(forKey: Key.lockPrivateTabs)
        rejectCookieBanners = defaults.bool(forKey: Key.rejectCookieBanners)
        fingerprintProtection = defaults.bool(forKey: Key.fingerprintProtection)
        blockVideoAds = defaults.object(forKey: Key.blockVideoAds) as? Bool ?? defaults.bool(forKey: Key.oldBlockYouTubeAds)
        warnDangerousSites = defaults.bool(forKey: Key.warnDangerousSites)
        // Earlier versions could send crash reports. The choice goes, and what the reports left here.
        if defaults.object(forKey: Key.oldSendCrashReports) != nil {
            defaults.removeObject(forKey: Key.oldSendCrashReports)
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            for folder in ["io.sentry", "SentryCrash"] {
                try? FileManager.default.removeItem(at: caches.appendingPathComponent(folder))
            }
        }
    }

    /// Choices for sites made in private tabs: only private tabs follow them,
    /// and they're never saved.
    private var privateShields: [String: Bool] = [:]
    private var privatePopups: [String: Bool] = [:]

    /// Call when the last private tab closes.
    func forgetPrivateChoices() {
        privateShields = [:]
        privatePopups = [:]
    }

    func shieldsUp(for host: String?, isPrivate: Bool = false) -> Bool {
        guard let site = host.map(Site.normalized) else { return true }
        if isPrivate, let up = privateShields[site] { return up }
        return !shieldsDownSites.contains(site)
    }

    /// Whether pop-ups are blocked on this site: the global switch, unless the site is allowed.
    func popupsBlocked(for host: String?, isPrivate: Bool = false) -> Bool {
        guard blockPopups else { return false }
        guard let site = host.map(Site.normalized) else { return true }
        if isPrivate, let allowed = privatePopups[site] { return !allowed }
        return !popupsAllowedSites.contains(site)
    }

    func setPopupsAllowed(_ allowed: Bool, for host: String, isPrivate: Bool = false) {
        let site = Site.normalized(host)
        if isPrivate {
            privatePopups[site] = allowed
        } else if !allowed {
            popupsAllowedSites.removeAll { $0 == site }
        } else if !popupsAllowedSites.contains(site) {
            popupsAllowedSites.append(site)
            popupsAllowedSites.sort()
        }
    }

    func setShields(_ up: Bool, for host: String, isPrivate: Bool = false) {
        let site = Site.normalized(host)
        if isPrivate {
            privateShields[site] = up
        } else if up {
            shieldsDownSites.removeAll { $0 == site }
        } else if !shieldsDownSites.contains(site) {
            shieldsDownSites.append(site)
            shieldsDownSites.sort()
        }
    }
}
