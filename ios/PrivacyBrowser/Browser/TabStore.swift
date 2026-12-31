import LocalAuthentication
import Observation
import UIKit
import WebKit

/// One window's open tabs, normal and private, and which one is showing.
/// iPad and Mac can have several windows, each with its own TabStore;
/// changes to settings reach the tabs of every window (`everyTab`).
@MainActor
@Observable
final class TabStore {
    private(set) var tabs: [BrowserTab] = []
    private(set) var privateTabs: [BrowserTab] = []
    private(set) var selectedID: UUID? {
        didSet { selected?.openIfLost() }
    }

    let settings: AppSettings
    let blocker: ContentBlocker
    let network: AppNetwork
    // One of each for all windows.
    let downloads = DownloadStore.shared
    let library = LibraryStore.shared
    let lists = TabStore.sharedLists
    /// Known phishing and malware sites; empty until the first list download.
    var phishing: PhishingList { Self.sharedPhishing }
    static let sharedLists = ListUpdater()
    private static var sharedPhishing = PhishingList(data: nil)

    /// Where the open tabs are saved. Tests use their own file.
    let sessionURL: URL

    init(settings: AppSettings, blocker: ContentBlocker, network: AppNetwork,
         sessionURL: URL = TabSessionFile.defaultURL, startPrivate: Bool = false) {
        self.settings = settings
        self.blocker = blocker
        self.network = network
        self.sessionURL = sessionURL
        if startPrivate {
            // A new private window: nothing restored.
            newTab(isPrivate: true)
        } else if !restoreSession() {
            newDefaultTab()
        }
        startSleepWatch()
        Self.live.append(Weak(self))
    }

    // MARK: - Every window

    private struct Weak { weak var store: TabStore?; init(_ s: TabStore) { store = s } }
    private static var live: [Weak] = []

    /// The tab stores of all open windows.
    static var all: [TabStore] {
        live.removeAll { $0.store == nil }
        return live.compactMap(\.store)
    }

    /// Tabs in every window, normal and private.
    var everyTab: [BrowserTab] { Self.all.flatMap { $0.tabs + $0.privateTabs } }

    /// Called when a window closes, so its tabs stop and it leaves the list.
    func windowClosed() {
        for tab in tabs + privateTabs { tab.close() }
        sleepTimer?.invalidate()
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
        Self.live.removeAll { $0.store == nil || $0.store === self }
        forgetPrivateChoicesIfDone()
    }

    /// What was chosen for sites in private tabs lasts until the last one closes.
    private func forgetPrivateChoicesIfDone() {
        if !everyTab.contains(where: \.isPrivate) { settings.forgetPrivateChoices() }
    }

    // MARK: - Saving tabs between launches

    /// Saves the normal tabs, so they're back after the app closes. Called
    /// when the app goes to the background. Private tabs are never saved.
    func saveSession() {
        guard settings.restoreTabs, !settings.clearOnExit, !tabs.isEmpty else {
            TabSessionFile.remove(at: sessionURL)
            return
        }
        let selectedIndex = tabs.firstIndex { $0.id == selectedID }
        TabSessionFile.save(SavedSession(tabs: tabs.map { $0.savedTab() }, selected: selectedIndex), to: sessionURL)
    }

    /// Opens the tabs saved at the last close. Returns false if there were none.
    private func restoreSession() -> Bool {
        guard settings.restoreTabs, let session = TabSessionFile.load(from: sessionURL), !session.tabs.isEmpty else {
            return false
        }
        var restored: [BrowserTab] = []
        for saved in session.tabs {
            // A deleted group's or country's tabs come back on the default.
            let groupID = network.profiles.group(id: saved.groupID)?.id
            let profileID: String? = network.profiles.unreadable ? saved.profileID : network.profiles.profile(id: saved.profileID)?.id
            let tab = newTab(profileID: profileID, groupID: groupID)
            tab.restore(from: saved)
            // Also in a group: its own profile may be gone, or the page may have
            // been waiting for the person since its site rule went.
            let hidden = network.profiles.profile(id: saved.profileID)?.usesProxy == true
            if profileID == nil || (groupID != nil && hidden && !tab.profile.usesProxy) {
                tab.loseProfile(saved.profileID, movingTo: tab.profileID)
            }
            restored.append(tab)
        }
        let index = session.selected.flatMap { restored.indices.contains($0) ? $0 : nil } ?? restored.count - 1
        selectedID = restored[index].id
        if settings.alwaysPrivate { newTab(isPrivate: true) }
        return true
    }

    var selected: BrowserTab? {
        guard let selectedID else { return nil }
        return tabs.first { $0.id == selectedID } ?? privateTabs.first { $0.id == selectedID }
    }

    @discardableResult
    func newTab(url: URL? = nil, isPrivate: Bool = false, profileID: String? = nil, groupID: UUID? = nil) -> BrowserTab {
        let group = network.profiles.group(id: groupID)
        // While the saved servers can't be read, a group's tab keeps the one it
        // is meant for, so it asks first if the person goes on without them.
        let kept = network.profiles.unreadable ? group?.profileID : nil
        let profile = kept ?? group.map { network.profiles.profile(for: $0).id } ?? profileID ?? network.profiles.newTabProfileID
        let tab = BrowserTab(
            isPrivate: isPrivate && group == nil, groupID: group?.id, profileID: profile,
            settings: settings, blocker: blocker, network: network, store: self
        )
        if tab.isPrivate { privateTabs.append(tab) } else { tabs.append(tab) }
        selectedID = tab.id
        if let url { tab.load(url) }
        return tab
    }

    /// A new tab of the kind the user chose in Settings: private, or normal.
    @discardableResult
    func newDefaultTab(url: URL? = nil) -> BrowserTab {
        newTab(url: url, isPrivate: settings.alwaysPrivate)
    }

    /// Opens a web address from another app, or on Mac an HTML file, in a new
    /// tab of the kind chosen in Settings. An empty one on screen will do.
    func openFromOutside(_ url: URL) {
        guard (url.isFileURL && Platform.isMac) || ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        if let tab = selected, tab.url == nil, !tab.isLoading, tab.groupID == nil,
           tab.isPrivate == settings.alwaysPrivate, tab.profileID == network.profiles.newTabProfileID {
            tab.load(url)
        } else {
            newDefaultTab(url: url)
        }
    }

    // MARK: - Tab groups

    func tabs(in group: TabGroup) -> [BrowserTab] { tabs.filter { $0.groupID == group.id } }

    var ungroupedTabs: [BrowserTab] { tabs.filter { $0.groupID == nil } }

    /// Normal tabs as the window shows them: those in no group, then each group's.
    var normalTabsInOrder: [BrowserTab] { ungroupedTabs + network.profiles.groups.flatMap { tabs(in: $0) } }

    /// The tabs in the Mac window's tab strip. Locked private tabs aren't.
    var stripTabs: [BrowserTab] { normalTabsInOrder + (privateLocked ? [] : privateTabs) }

    /// Makes a group and opens its first tab.
    @discardableResult
    func createGroup(name: String, colour: TabGroup.Colour, profileID: String?) -> TabGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = TabGroup(name: trimmed.isEmpty ? "Group \(network.profiles.groups.count + 1)" : trimmed,
                             colour: colour, profileID: profileID)
        network.profiles.groups.append(group)
        turnTorOn(for: profileID)
        network.apply()
        newTab(groupID: group.id)
        return group
    }

    func updateGroup(_ group: TabGroup) {
        guard let index = network.profiles.groups.firstIndex(where: { $0.id == group.id }) else { return }
        // Not for a new name: Tor may be off on purpose.
        if network.profiles.groups[index].profileID != group.profileID { turnTorOn(for: group.profileID) }
        network.profiles.groups[index] = group
        applyNetworkChange()
    }

    /// Choosing a Tor country is asking for Tor.
    func turnTorOn(for profileID: String?) {
        if BrowsingProfile.torCountry(id: profileID) != nil { network.profiles.torEnabled = true }
    }

    /// Puts a tab outside a group on a Tor country.
    func useTor(country code: String, for tab: BrowserTab) {
        let id = BrowsingProfile.tor(country: code).id
        turnTorOn(for: id)
        network.apply()
        tab.switchProfile(to: id)
    }

    /// Closes a group's tabs and deletes its cookies and logins.
    func deleteGroup(_ group: TabGroup) async {
        for store in Self.all { for tab in store.tabs(in: group) { store.close(tab) } }
        let torRules = network.profiles.rules.map(\.profileId).filter { $0 == BrowsingProfile.torID || BrowsingProfile.torCountry(id: $0) != nil }
        network.profiles.groups.removeAll { $0.id == group.id }
        network.apply()
        await network.engine.removeData(for: group, profileIDs: network.profiles.profiles.map(\.id) + torRules)
    }

    /// Moves a tab into a group, or out of one (nil). The page opens again
    /// with the new cookies, since a web view can't change its storage.
    func move(_ tab: BrowserTab, to group: TabGroup?) {
        guard !tab.isPrivate, tab.groupID != group?.id else { return }
        let moved = newTab(url: tab.url, profileID: group == nil ? network.profiles.newTabProfileID : nil, groupID: group?.id)
        close(tab)
        selectedID = moved.id
    }

    /// A tab for a window a page opened. It must use WebKit's configuration,
    /// and it keeps the opener's privacy, country and group. A pop-up that was
    /// stopped isn't shown (BrowserTab.offer).
    func newPopupTab(configuration: WKWebViewConfiguration, opener: BrowserTab, tappedLink: Bool, stopped: Bool = false) -> BrowserTab {
        let tab = BrowserTab(
            isPrivate: opener.isPrivate, groupID: opener.groupID, profileID: opener.profileID,
            settings: settings, blocker: blocker, network: network, store: self,
            openerConfiguration: configuration, opener: opener, tappedLink: tappedLink
        )
        if !stopped { showPopup(tab) }
        return tab
    }

    /// Shows a pop-up in a tab beside the one that opened it.
    func showPopup(_ tab: BrowserTab) {
        let openerID = tab.opener?.id
        if tab.isPrivate {
            let index = privateTabs.firstIndex { $0.id == openerID }.map { $0 + 1 } ?? privateTabs.endIndex
            privateTabs.insert(tab, at: index)
        } else {
            let index = tabs.firstIndex { $0.id == openerID }.map { $0 + 1 } ?? tabs.endIndex
            tabs.insert(tab, at: index)
        }
        selectedID = tab.id
    }

    /// Takes a pop-up that was stopped away again and shows the tab that
    /// opened it. Returns false if that one is gone.
    func setAside(_ popup: BrowserTab) -> Bool {
        guard let opener = popup.opener, (tabs + privateTabs).contains(where: { $0 === opener }) else { return false }
        tabs.removeAll { $0 === popup }
        privateTabs.removeAll { $0 === popup }
        if selectedID == popup.id { selectedID = opener.id }
        return true
    }

    func select(_ tab: BrowserTab) {
        selected?.lastActive = .now
        selectedID = tab.id
        tab.lastActive = .now
    }

    /// Call when the app comes back on screen.
    func appCameBack() {
        for store in Self.all { store.selected?.openIfLost() }
        readProfilesAgain()
        network.refresh()
        Task { await refreshLists() }
    }

    /// Tries saved servers that couldn't be read again, and opens the tabs
    /// that waited for them.
    func readProfilesAgain() {
        if network.profiles.readAgain() { applyNetworkChange(rebuildAll: true) }
    }

    // MARK: - List updates

    /// Loads the phishing list, then checks for new lists and switches once a
    /// day; what changed goes to the open tabs of every window.
    func refreshLists() async {
        if phishing.count == 0 { await loadPhishingList() }
        let before = lists.generation
        let switchesBefore = RemoteSwitches.off()
        await lists.updateIfDue(using: network.engine.session(
            for: network.profiles.defaultProfile.id, throughEngine: network.directThroughEngine))
        if lists.generation != before {
            await loadPhishingList()
            await blocker.load(from: lists)
        } else if RemoteSwitches.off() == switchesBefore {
            return
        }
        applyBlockingToAllTabs()
    }

    private func loadPhishingList() async {
        guard let url = lists.url(for: "common/phishing.bin") else { return }
        Self.sharedPhishing = await Task.detached(priority: .utility) { PhishingList(data: try? Data(contentsOf: url)) }.value
    }

    // MARK: - Tab sleep

    /// Tabs not shown for this long give up their web view.
    static let sleepAfter: TimeInterval = 30 * 60

    /// Puts idle tabs to sleep. With `all`, every tab but the one on screen
    /// sleeps, as when iOS says memory is low. A tab whose pop-up is open
    /// stays: a sign-in there reports back to its page.
    func sleepIdleTabs(all: Bool = false, now: Date = .now) {
        let openers = Set((tabs + privateTabs).compactMap { $0.opener?.id })
        for tab in tabs where tab.id != selectedID && !openers.contains(tab.id) {
            if all || now.timeIntervalSince(tab.lastActive) > Self.sleepAfter { tab.sleep() }
        }
    }

    @ObservationIgnored private var sleepTimer: Timer?
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?

    private func startSleepWatch() {
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepIdleTabs() }
        }
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepIdleTabs(all: true) }
        }
    }

    func close(_ tab: BrowserTab) {
        tab.close()
        let wasSelected = tab.id == selectedID
        let neighbour = Platform.hasDesktopLayout ? neighbour(of: tab) : nil
        if tab.isPrivate {
            privateTabs.removeAll { $0.id == tab.id }
        } else {
            tabs.removeAll { $0.id == tab.id }
        }
        forgetPrivateChoicesIfDone()
        guard wasSelected else { return }
        // A closed pop-up goes back to the page that opened it.
        if let opener = tab.opener, (tabs + privateTabs).contains(where: { $0 === opener }) {
            selectedID = opener.id
            return
        }
        let sameKind = tab.isPrivate ? privateTabs : tabs
        selectedID = neighbour?.id ?? sameKind.last?.id ?? tabs.last?.id
        if selectedID == nil { newDefaultTab() }
    }

    /// The tab of the same kind to its right, or at the end to its left. That's
    /// the one a tab strip shows when this one closes.
    func neighbour(of tab: BrowserTab) -> BrowserTab? {
        let list = tab.isPrivate ? privateTabs : normalTabsInOrder
        guard let index = list.firstIndex(where: { $0 === tab }), list.count > 1 else { return nil }
        return list[index + 1 < list.count ? index + 1 : index - 1]
    }

    func closeAll(isPrivate: Bool) {
        for tab in isPrivate ? privateTabs : tabs { close(tab) }
        if isPrivate { privateLocked = false }
    }

    /// Opens what the user typed: a web address, or a search.
    func open(_ input: String, in tab: BrowserTab) {
        guard let url = AddressParser.url(from: input, engine: settings.searchEngine) else { return }
        tab.load(url)
    }

    func setPopupsAllowed(_ allowed: Bool, for tab: BrowserTab) {
        guard let host = tab.host else { return }
        settings.setPopupsAllowed(allowed, for: host, isPrivate: tab.isPrivate)
        for other in everyTab where other.host.map(Site.normalized) == Site.normalized(host) {
            other.applyPopupSetting()
        }
    }

    func setShields(_ up: Bool, for tab: BrowserTab) {
        guard let host = tab.host else { return }
        settings.setShields(up, for: host, isPrivate: tab.isPrivate)
        for other in everyTab where (other.isPrivate || !tab.isPrivate)
            && other.host.map(Site.normalized) == Site.normalized(host) {
            other.applyBlocking(for: other.url)
            if !other.lostProfile { other.reload() }
        }
    }

    func applyBlockingToAllTabs() {
        for tab in everyTab {
            tab.installUserScripts(for: tab.host, force: true)
            tab.applyBlocking(for: tab.url)
            tab.applyPopupSetting()
        }
    }

    /// Clears cookies, cache and site data for normal tabs. Private tabs keep
    /// nothing anyway.
    func clearBrowsingData() async {
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        await network.engine.clearAllProfileData()
        for tab in Self.all.flatMap(\.tabs) where !tab.lostProfile { tab.reload() }
    }

    // MARK: - Private tab lock

    /// Private tabs are hidden until Face ID, Touch ID or the passcode.
    private(set) var privateLocked = false

    /// Called when the app goes to the background.
    func lockPrivateTabsIfWanted() {
        if settings.lockPrivateTabs, !privateTabs.isEmpty { privateLocked = true }
    }

    /// Asks for Face ID, Touch ID or the passcode. Returns true when unlocked.
    @discardableResult
    func unlockPrivateTabs() async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "Use Passcode"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode on this device: nothing to check against.
            privateLocked = false
            return true
        }
        let ok = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your private tabs")) ?? false
        if ok { privateLocked = false }
        return ok
    }

    // MARK: - Fire button

    /// Closes every tab and forgets everything: cookies, site data and cache
    /// for every country and group, history and the saved tabs. Bookmarks,
    /// settings and downloaded files stay.
    func burnEverything() async {
        // Every window's tabs; this window then opens a fresh one.
        for store in Self.all {
            for tab in store.tabs + store.privateTabs { tab.close() }
            store.tabs = []
            store.privateTabs = []
            store.selectedID = nil
            if store !== self { store.newDefaultTab() }
        }
        settings.forgetPrivateChoices()
        TabSessionFile.removeAll(in: sessionURL.deletingLastPathComponent())
        await Self.forgetData(network)
        newDefaultTab()
    }

    /// The part of burnEverything that needs no window.
    static func forgetData(_ network: AppNetwork) async {
        TabSessionFile.removeAll()
        LibraryStore.shared.clearHistory()
        DownloadStore.shared.clearFinished()
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        await network.engine.clearAllProfileData()
    }

    // MARK: - Country profiles

    /// Applies changed profiles, DNS or Tor settings. Tabs whose route
    /// changed get a new web view, because open connections keep the old one.
    func applyNetworkChange(rebuildAll: Bool = false) {
        let gone = { (tab: BrowserTab) in self.network.profiles.profile(id: tab.profileID) == nil }
        var livePages = false
        if !network.profiles.unreadable {
            // Their profile was deleted.
            for tab in everyTab where gone(tab) {
                if tab.groupID != nil, tab.hasPage { livePages = true }
                let group = network.profiles.group(id: tab.groupID)
                tab.loseProfile(tab.profileID, movingTo: group.map { network.profiles.profile(for: $0).id } ?? network.profiles.defaultProfile.id)
            }
        }
        guard livePages else { return followNetworkChange(network, rebuildAll: rebuildAll) }
        // The screen lets go of an old page a moment later. The engine still
        // has the old settings until then: with the new ones, a group's page
        // would go on through the default.
        Task { [network] in
            try? await Task.sleep(for: .milliseconds(500))
            followNetworkChange(network, rebuildAll: rebuildAll)
        }
    }

    private func followNetworkChange(_ network: AppNetwork, rebuildAll: Bool) {
        network.apply()
        for tab in everyTab {
            // Until the saved servers can be read, the tab keeps its choice
            // and opens nothing.
            if network.profiles.profile(id: tab.profileID) == nil { continue }
            if let group = network.profiles.group(id: tab.groupID) {
                // Group tabs follow the group's country (or the default).
                tab.switchProfile(to: network.profiles.profile(for: group).id, chosen: false)
                if rebuildAll { tab.rebuildWebView() }
            } else if rebuildAll {
                tab.rebuildWebView()
            } else {
                tab.updateDirectRoute()
            }
            tab.updateSiteRule()
        }
    }
}
