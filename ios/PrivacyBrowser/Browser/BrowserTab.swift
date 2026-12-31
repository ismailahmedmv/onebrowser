import Observation
import UIKit
import WebKit

/// One tab: its web view and what the interface shows about it.
@MainActor
@Observable
final class BrowserTab: NSObject, Identifiable {
    let id = UUID()
    let isPrivate: Bool
    /// The tab group whose cookies and logins this tab shares, if any.
    let groupID: UUID?
    /// The country profile this tab goes through, unless a site rule says otherwise.
    private(set) var profileID: String
    /// The profile a site rule put this tab on, or nil (ProfileStore.ruleAfter).
    private(set) var ruleProfileID: String?
    /// The user's desktop or mobile choice in this tab, for one site.
    private var desktopChoice: (site: String, desktop: Bool)?
    /// Made the first time it's needed, not when the tab is. A web view made
    /// before the app's window exists crashed on scroll (TestFlight build 1).
    var webView: WKWebView {
        if let madeWebView { return madeWebView }
        let made = makeWebView()
        madeWebView = made
        return made
    }
    @ObservationIgnored private var madeWebView: WKWebView?

    private(set) var title = ""
    private(set) var url: URL?
    private(set) var progress = 0.0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// Trackers and ads blocked on the page that is open now (close count).
    private(set) var blockedCount = 0
    /// What was blocked on the open page, by host, for the privacy report.
    private(set) var blockedHosts: [String: Int] = [:]
    /// A page that failed to load, with WebKit's message.
    private(set) var loadError: String?
    /// A page that's on the phishing and malware list, not opened yet.
    private(set) var dangerWarning: URL?
    @ObservationIgnored private var dangerAllowed: Set<String> = []

    /// Opens the page the warning was about, for this tab only.
    func continueToDangerousSite() {
        guard let url = dangerWarning, let host = url.host()?.lowercased() else { return }
        dangerAllowed.insert(host)
        dangerWarning = nil
        start(url)
    }

    func leaveDangerousSite() {
        dangerWarning = nil
        if webView.url == nil { url = nil }
    }

    /// Set when HTTPS Only couldn't reach a site securely; holds the http address.
    private(set) var insecureFallback: URL?
    /// A window the page tried to open to another site without a tap on a
    /// link (how pop-unders work). It isn't shown, and its first page is on
    /// hold; a banner offers it in case it was wanted. Being the window
    /// WebKit made, it can still talk to this page then, as sign-ins do.
    private(set) var blockedPopup: BrowserTab?
    /// A link to another app, waiting for the person's answer.
    private(set) var appLink: AppLink?
    /// False once a page has asked about an app link, until the person opens
    /// the app, or opens or reloads a page here.
    @ObservationIgnored private var mayAskAboutApps = true
    var snapshot: UIImage?
    /// Goes up when the tab gets a new web view, so the screen shows the new one.
    private(set) var webViewGeneration = 0

    private unowned let settings: AppSettings
    private unowned let blocker: ContentBlocker
    private unowned let network: AppNetwork
    @ObservationIgnored private weak var store: TabStore?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// The ContentBlocker.generation of the rule lists in place; nil for none.
    @ObservationIgnored private var attachedRules: Int?
    @ObservationIgnored private var upgrade = HTTPSUpgrade()
    /// The HTML file the person opened here, on Mac.
    @ObservationIgnored private var openedFile: URL? {
        didSet {
            oldValue?.stopAccessingSecurityScopedResource()
            _ = openedFile?.startAccessingSecurityScopedResource()
        }
    }
    /// The address LinkCleaner last opened, until a page opens.
    @ObservationIgnored private var cleanedURL: URL?
    @ObservationIgnored private var insecureHostsAllowed: Set<String> = []
    @ObservationIgnored private var pageSite: String?
    /// The configuration WebKit handed over for a pop-up. The pop-up's web view
    /// must be made from it, so the page that opened it can talk to it
    /// (window.opener), which sign-in and payment windows need.
    @ObservationIgnored private var openerConfiguration: WKWebViewConfiguration?
    /// The address of the page on screen, nil before the first one.
    @ObservationIgnored private var shownURL: URL?
    /// The person's own load, until its page shows or another load takes over.
    @ObservationIgnored private var personLoad: WKNavigation?
    @ObservationIgnored private var personLoading = false
    /// A page opened this tab, so it can write in it before anything loads.
    private let isPopup: Bool
    /// The tab that opened this one as a pop-up; it shows again when this closes.
    @ObservationIgnored weak var opener: BrowserTab?
    /// How a pop-up was opened, until its first real page has been checked:
    /// a page can open an empty window and send it to an ad afterwards.
    @ObservationIgnored private var uncheckedPopup: (openerHost: String?, tappedLink: Bool)?
    /// True in a pop-up that was stopped: its pages wait in `waitToOpen`.
    @ObservationIgnored private var onHold = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Bool, Never>] = []
    /// When WebKit last lost the page's process.
    @ObservationIgnored private var lastCrash: Date?
    /// True when WebKit lost the page while it was out of sight.
    @ObservationIgnored private var lostOutOfSight = false
    /// Back and forward history saved when the app last closed, put back
    /// when the web view is first made.
    @ObservationIgnored private var restoreState: Data?
    @ObservationIgnored private var restorePending = false

    /// A page the tab left when a site rule took it to another web view, for
    /// Back. `state` is the old web view's history, nil to open `url` afresh.
    private struct Crossing {
        let url: URL
        let ruleProfileID: String?
        let state: Data?
    }

    /// A page is on its way and hasn't shown anything yet. WebKit still calls
    /// it a tapped link when the server sends it on to another site.
    @ObservationIgnored private var isUnderWay = false

    /// Where Back goes when this web view has no page before this one.
    @ObservationIgnored private var crossings: [Crossing] = []

    /// A private tab's throwaway stores by profile, kept while the tab moves
    /// between its own and a site rule's. Its pop-ups use the same ones.
    @MainActor
    private final class PrivateStores { var byProfile: [String: WKWebsiteDataStore] = [:] }
    @ObservationIgnored private var privateStores = PrivateStores()

    init(
        isPrivate: Bool, groupID: UUID? = nil, profileID: String,
        settings: AppSettings, blocker: ContentBlocker, network: AppNetwork, store: TabStore,
        openerConfiguration: WKWebViewConfiguration? = nil, opener: BrowserTab? = nil, tappedLink: Bool = false
    ) {
        self.openerConfiguration = openerConfiguration
        isPopup = opener != nil
        self.isPrivate = isPrivate
        self.groupID = groupID
        self.profileID = profileID
        self.settings = settings
        self.blocker = blocker
        self.network = network
        self.store = store
        self.opener = opener
        if let opener {
            uncheckedPopup = (opener.host, tappedLink)
            // Its web view gets the opener's store, so it goes the same way.
            ruleProfileID = opener.ruleProfileID
            privateStores = opener.privateStores
        }

        super.init()
    }

    // MARK: - What the interface shows

    var host: String? { url?.host() }

    var displayTitle: String {
        if !title.isEmpty { return title }
        if let host { return Site.normalized(host) }
        return isPrivate ? "Private Tab" : "Start Page"
    }

    var displayAddress: String {
        guard let host else { return "" }
        return Site.normalized(host)
    }

    var isSecure: Bool { url?.scheme == "https" }

    var shieldsUp: Bool { settings.blockTrackers && settings.shieldsUp(for: host, isPrivate: isPrivate) }

    // MARK: - Actions

    func load(_ url: URL) {
        allowAppQuestion()
        loadError = nil
        lostProfileID = nil
        insecureFallback = nil
        upgrade = HTTPSUpgrade()
        // Before anything loads: what the person opens goes by its own site's rule.
        let rule = ruleAfter(url, stays: false)
        if rule != ruleProfileID { cross(to: rule) }
        start(url)
    }

    /// Opens an address the person asked for, which shows at once.
    private func start(_ url: URL) {
        let webView = self.webView
        personLoading = true
        guard url.isFileURL else {
            personLoad = webView.load(URLRequest(url: url))
            return
        }
        // Kept until the tab closes, so Back can return to it.
        if openedFile != url { openedFile = url }
        personLoad = webView.loadFileURL(url, allowingReadAccessTo: url)
    }

    /// Takes over WebKit's address, which is the one being loaded long before
    /// its page shows. A page could send itself to a bank's address that never
    /// answers and stay on screen under the bank's name. So while another
    /// site's page is on its way, the address stays that of the page on
    /// screen, unless the person opened it.
    private func updateAddress() {
        guard let next = madeWebView?.url else { return }
        if let shownURL {
            if Self.sameOrigin(next, shownURL) {
                self.shownURL = next
                url = next
            } else {
                url = personLoading ? next : shownURL
            }
        } else {
            url = personLoading || !isPopup ? next : URL(string: "about:blank")
        }
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard a != b else { return true }
        guard let scheme = a.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return scheme == b.scheme?.lowercased() && a.host()?.lowercased() == b.host()?.lowercased() && a.port == b.port
    }

    func reload() {
        if network.profiles.unreadable {
            // Opens this page again if the profiles can be read now.
            store?.readProfilesAgain()
            return
        }
        allowAppQuestion()
        loadError = nil
        lostProfileID = nil
        if webView.url == nil, let url { start(url) } else { webView.reload() }
    }

    func stop() { webView.stopLoading() }

    // MARK: - Reader View

    /// The page shows as Reader View now.
    private(set) var isReader = false
    @ObservationIgnored private var readerPending = false
    @ObservationIgnored private var readerNavigation = false

    /// Shows the page as plain text and pictures. Returns false if the page
    /// has no article to show. `goBack` returns to the page.
    @discardableResult
    func showReader() async -> Bool {
        guard let pageURL = url, let script = ReaderScript.source else { return false }
        // Runs where the page's own scripts can't see or change it.
        let result = try? await webView.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
        guard let html = result as? String else { return false }
        readerPending = true
        webView.loadHTMLString(html, baseURL: pageURL)
        return true
    }

    /// Shows the Find on Page bar.
    func findOnPage() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }
    func goBack() {
        // WebKit's history has no entry for Reader View: its own "back" would
        // go to the page before the article. So open the article again.
        if isReader, let url { return load(url) }
        if webView.canGoBack || crossings.isEmpty {
            webView.goBack()
        } else {
            goBackAcross()
        }
    }

    // MARK: - Site rules

    private func ruleAfter(_ target: URL?, stays: Bool) -> String? {
        network.profiles.ruleAfter(host: target?.host(), current: ruleProfileID, own: profileID, stays: stays)
    }

    /// Gives the tab a web view on the profile a site rule asks for, or its own
    /// again. A web view can't change its cookies or its sign-in to the engine,
    /// so this is the only way to take everything a page loads along.
    private func cross(to rule: String?) {
        if let madeWebView, !isReader, let page = madeWebView.backForwardList.currentItem?.url, !page.isFileURL {
            crossings.append(Crossing(url: page, ruleProfileID: ruleProfileID, state: madeWebView.interactionState as? Data))
            if crossings.count > 10 { crossings.removeFirst() }
        }
        ruleProfileID = rule
        dropWebView()
    }

    /// Back to a page from before a site rule moved the tab.
    private func goBackAcross() {
        guard let from = crossings.popLast() else { return }
        ruleProfileID = from.ruleProfileID
        dropWebView()
        loadError = nil
        insecureFallback = nil
        dangerWarning = nil
        url = from.url
        restoreState = from.state
        restorePending = true
        _ = webView
    }

    /// Ends the web view; the next use makes one for the tab's profile now.
    private func dropWebView() {
        close()
        madeWebView = nil
        snapshot = nil
        isReader = false
        lostOutOfSight = false
        isUnderWay = false
        restoreState = nil
        restorePending = false
        canGoBack = !crossings.isEmpty
        canGoForward = false
        webViewGeneration += 1
    }

    /// A site rule was added or removed, or its profile is gone. Call after
    /// the tab's own profile is up to date.
    func updateSiteRule() {
        guard !network.profiles.unreadable, !lostProfile else { return }
        // The pages Back would open may have a rule now, or no longer.
        crossings = []
        canGoBack = madeWebView?.canGoBack ?? false
        let before = ruleProfileID
        let rule = ruleAfter(url, stays: true)
        guard rule != before else { return }
        ruleProfileID = rule
        if let before, !profile.usesProxy {
            // The site would see the real address now.
            loseProfile(before, movingTo: profileID)
            return
        }
        // A tab that sleeps or was just restored makes its web view when it's shown.
        guard madeWebView != nil else { return }
        dropWebView()
        if let url { start(url) }
    }
    func goForward() { webView.goForward() }

    func continueInsecure() {
        guard let fallback = insecureFallback, let host = fallback.host() else { return }
        insecureHostsAllowed.insert(host.lowercased())
        insecureFallback = nil
        start(fallback)
    }

    private func makeWebView() -> WKWebView {
        let configuration: WKWebViewConfiguration
        let profile = self.profile
        let throughEngine = network.directThroughEngine
        let hasOpenersStore = openerConfiguration != nil
        shownURL = nil
        personLoad = nil
        personLoading = false
        if let opener = openerConfiguration {
            // A pop-up: WebKit's configuration already has the opener's data
            // store and route. It gets its own scripts and rule lists, so
            // changes here don't reach the opener's page.
            configuration = opener
            configuration.userContentController = WKUserContentController()
            openerConfiguration = nil
        } else {
            configuration = WKWebViewConfiguration()
        }
        // Each private tab gets its own throwaway storage, like Safari. Each
        // country profile keeps its own cookies, routed through its server.
        if hasOpenersStore {
            // Keeps the opener's store, so a sign-in there counts here too.
        } else if let group = network.profiles.group(id: groupID) {
            // A group's tabs share one store, and only with each other.
            configuration.websiteDataStore = ruleProfileID == nil
                ? network.engine.dataStore(for: group)
                : network.engine.dataStore(for: group, rule: profile)
        } else if isPrivate {
            configuration.websiteDataStore = privateStore(for: profile, throughEngine: throughEngine)
        } else {
            configuration.websiteDataStore = network.engine.dataStore(for: profile, throughEngine: throughEngine)
        }
        configuration.upgradeKnownHostsToHTTPS = settings.httpsOnly
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = !settings.popupsBlocked(for: url?.host(), isPrivate: isPrivate)
        configuration.allowsInlineMediaPlayback = true
        // Videos can go full screen (the page's own full-screen button).
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.defaultWebpagePreferences.preferredContentMode = .recommended
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        // Find on Page, from the menu or with Command-F on a keyboard.
        webView.isFindInteractionEnabled = true
        let controller = configuration.userContentController
        controller.add(WeakScriptMessageHandler(self), contentWorld: .defaultClient, name: ResourceWatcher.messageName)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        madeWebView = webView
        observeWebView()
        attachedRules = nil
        installedScripts = nil
        applyBlocking(for: url)
        if let state = restoreState {
            restoreState = nil
            webView.interactionState = state
        } else if restorePending, let url {
            // A restored tab without saved history.
            webView.load(URLRequest(url: url))
        }
        restorePending = false
        return webView
    }

    /// The private tab's store for a profile. The one it had before a site
    /// rule moved it is still there, so it comes back to the same cookies.
    private func privateStore(for profile: BrowsingProfile, throughEngine: Bool) -> WKWebsiteDataStore {
        if let store = privateStores.byProfile[profile.id] {
            if !profile.usesProxy, store.proxyConfigurations.isEmpty == throughEngine {
                network.engine.routeDirect(store, throughEngine: throughEngine)
            }
            return store
        }
        let store = network.engine.privateDataStore(for: profile, throughEngine: throughEngine)
        privateStores.byProfile[profile.id] = store
        return store
    }

    // MARK: - Sleeping

    /// When the tab was last on screen.
    @ObservationIgnored var lastActive = Date()
    /// True while a page can be running in the tab.
    var hasPage: Bool { madeWebView != nil && url != nil }
    /// True while the tab has no web view to save memory; it wakes when shown.
    var isAsleep: Bool { madeWebView == nil && restorePending }

    /// Frees the tab's web view, keeping its history, so idle tabs don't use
    /// memory. Private tabs and pop-ups never sleep: their cookies or their
    /// link to the opener would be lost.
    func sleep() {
        guard let webView = madeWebView, !isPrivate, opener == nil, url?.isFileURL != true, !webView.isLoading else { return }
        restoreState = webView.interactionState as? Data
        restorePending = true
        close()
        madeWebView = nil
        webViewGeneration += 1
    }

    // MARK: - Saving and restoring

    /// What's kept of this tab when the app closes.
    func savedTab() -> SavedTab {
        // The app may read a file only until it quits.
        if url?.isFileURL == true { return SavedTab(url: nil, title: "", profileID: profileID, groupID: groupID) }
        let state = (madeWebView?.interactionState as? Data) ?? restoreState
        return SavedTab(
            url: url, title: title, profileID: lostProfileID ?? profileID, groupID: groupID,
            ruleProfileID: ruleProfileID, state: state)
    }

    /// Puts back a tab saved at the last close. Nothing loads until the tab
    /// is shown, so many restored tabs don't slow the app down.
    func restore(from saved: SavedTab) {
        url = saved.url
        title = saved.title
        restoreState = saved.state
        restorePending = true
        ruleProfileID = saved.ruleProfileID
        updateSiteRule()
    }

    func takeSnapshot() {
        guard let webView = madeWebView, webView.window != nil, webView.bounds.width > 0 else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 300
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            if let image { self?.snapshot = image }
        }
    }

    /// Adds or removes the blocklist for the page being opened.
    func applyBlocking(for pageURL: URL?) {
        let pageHost = pageURL?.host() ?? host
        installUserScripts(for: pageHost)
        let block = settings.blockTrackers && settings.shieldsUp(for: pageHost, isPrivate: isPrivate) && !blocker.ruleLists.isEmpty
        let wanted = block ? blocker.generation : nil
        guard let webView = madeWebView, wanted != attachedRules else { return }
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        if block {
            for list in blocker.ruleLists { controller.add(list) }
        }
        attachedRules = wanted
    }

    /// Which page scripts are in place; nil before any are added.
    @ObservationIgnored private var installedScripts: PageScriptChoice?

    private struct PageScriptChoice: Equatable {
        var shieldsUp: Bool
        var webRTCOff: Bool
        var passkeysOff: Bool
    }

    /// Puts the tab's scripts in place: the WebRTC guard where pages can go
    /// through a proxy, server or Tor; the blocked-count watcher; and the privacy page
    /// scripts while the site's Shields are up. Takes effect from the next page.
    func installUserScripts(for pageHost: String?, force: Bool = false) {
        let wanted = PageScriptChoice(
            shieldsUp: settings.shieldsUp(for: pageHost, isPrivate: isPrivate), webRTCOff: webRTCOff, passkeysOff: passkeysOff)
        guard let webView = madeWebView, force || installedScripts != wanted else { return }
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        if wanted.webRTCOff {
            // WebRTC can reveal the real address around a proxy, and so can passkeys.
            controller.addUserScript(WebRTCGuard.script(passkeysOff: wanted.passkeysOff))
        }
        controller.addUserScript(ResourceWatcher.script)
        if wanted.shieldsUp {
            for script in PageScripts.scripts(for: settings) { controller.addUserScript(script) }
        }
        installedScripts = wanted
    }

    func applyPopupSetting(for pageURL: URL? = nil) {
        madeWebView?.configuration.preferences.javaScriptCanOpenWindowsAutomatically =
            !settings.popupsBlocked(for: pageURL?.host() ?? host, isPrivate: isPrivate)
    }

    // MARK: - Country profile

    /// The profile the tab's pages go through now.
    var profile: BrowsingProfile {
        network.profiles.profile(id: ruleProfileID) ?? network.profiles.profile(id: profileID) ?? .direct
    }

    /// Whether a page's traffic goes through a proxy, server or Tor: the
    /// tab's own, or the one this site always uses (Settings > Country Profiles).
    private func usesProxy(for pageHost: String?) -> Bool {
        profile.usesProxy || network.profiles.ruleProfile(for: pageHost)?.usesProxy == true
    }

    /// Whether WebRTC is off in this tab, because it could show the real
    /// address. A site that always uses a proxy, server or Tor can be in a
    /// frame of any page, so with one of those it's off in every tab.
    var webRTCOff: Bool { profile.usesProxy || network.profiles.rulesUseProxy }

    /// Whether passkeys are off in this tab, for the same reason. Only where
    /// the tab itself uses a proxy, server or Tor, so other tabs keep them.
    var passkeysOff: Bool { profile.usesProxy }

    /// Moves the tab to another profile because its own is gone (deleted, or
    /// Tor was turned off). The open page doesn't load again by itself: the
    /// site would see an address the person had chosen to hide from it.
    func loseProfile(_ lost: String, movingTo id: String) {
        let page = url
        let gone = "The country profile this page used is gone or turned off. Try Again opens it through"
        profileID = id
        ruleProfileID = nil
        crossings = []
        privateStores = PrivateStores()
        let old = madeWebView
        dropWebView()
        // Ends its scripts also while the screen still holds it.
        old?.loadHTMLString("", baseURL: nil)
        guard page != nil else { return }
        lostProfileID = lost
        loadError = "\(gone) \(profile.name)."
    }

    /// The profile the open page was on, while the person hasn't chosen to
    /// open it another way.
    @ObservationIgnored private var lostProfileID: String?
    var lostProfile: Bool { lostProfileID != nil }

    /// A Direct tab starts or stops going through the engine when private DNS
    /// or the sites that always use a profile change.
    func updateDirectRoute() {
        guard let madeWebView, groupID == nil, !profile.usesProxy else { return }
        let dataStore = madeWebView.configuration.websiteDataStore
        // Only when it changes: setting it again would interrupt loads.
        guard dataStore.proxyConfigurations.isEmpty == network.directThroughEngine else { return }
        network.engine.routeDirect(dataStore, throughEngine: network.directThroughEngine)
    }

    /// Moves the tab to another profile: a new web view with that profile's
    /// cookies and route, then the same page again. `chosen` is false when the
    /// tab follows its group: then it stays where a site rule put it.
    func switchProfile(to id: String, chosen: Bool = true) {
        guard id != profileID || (chosen && ruleAfter(url, stays: false) != ruleProfileID) else { return }
        let current = url
        profileID = id
        ruleProfileID = ruleAfter(current, stays: !chosen)
        crossings = []
        // A private tab starts afresh, so sites can't link the two.
        privateStores = PrivateStores()
        guard madeWebView != nil else { return }
        dropWebView()
        _ = webView
        guard let current else { return }
        allowAppQuestion()
        loadError = nil
        lostProfileID = nil
        insecureFallback = nil
        upgrade = HTTPSUpgrade()
        start(current)
    }

    /// Makes a new web view after the network settings changed.
    func rebuildWebView() {
        guard madeWebView != nil else { return }
        let current = url
        privateStores = PrivateStores()
        dropWebView()
        _ = webView
        // If its site rule changed too, updateSiteRule opens the page, or asks first.
        if let current, !lostProfile, ruleAfter(current, stays: true) == ruleProfileID {
            loadError = nil
            start(current)
        }
    }

    // MARK: - Desktop mode

    /// Whether the open site shows as on a computer.
    var showsDesktop: Bool {
        if let choice = desktopChoice, let host, choice.site == Site.normalized(host) { return choice.desktop }
        if network.profiles.wantsDesktop(host) { return true }
        return Platform.prefersDesktopSites
    }

    /// Switches the open site between its desktop and mobile versions. On
    /// iPhone a desktop choice is remembered for the site, except in private tabs.
    func toggleDesktop() {
        guard let host else { return }
        let desktop = !showsDesktop
        desktopChoice = (Site.normalized(host), desktop)
        if !Platform.prefersDesktopSites, !isPrivate {
            network.profiles.setDesktop(desktop, for: host)
        }
        reload()
    }

    private func contentMode(for target: URL?) -> WKWebpagePreferences.ContentMode {
        let targetHost = target?.host()
        if let choice = desktopChoice, let targetHost, choice.site == Site.normalized(targetHost) {
            return choice.desktop ? .desktop : .mobile
        }
        if network.profiles.wantsDesktop(targetHost) { return .desktop }
        return .recommended
    }

    func close() {
        discardBlockedPopup()
        endHold(opening: false)
        guard let webView = madeWebView else { return }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        observations.removeAll()
        openedFile = nil
    }

    // MARK: - Private

    private func observeWebView() {
        observations = [
            webView.observe(\.title) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.title = webView.title ?? ""
                    if !self.isPrivate, !self.isReader, let url = self.shownURL {
                        self.store?.library.updateTitle(url: url, title: self.title)
                    }
                }
            },
            webView.observe(\.url) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateAddress() }
            },
            webView.observe(\.estimatedProgress) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.progress = webView.estimatedProgress }
            },
            webView.observe(\.isLoading) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.isLoading = webView.isLoading }
            },
            webView.observe(\.canGoBack) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.canGoBack = webView.canGoBack || !self.crossings.isEmpty
                }
            },
            webView.observe(\.canGoForward) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoForward = webView.canGoForward }
            },
        ]
    }

    private func isUpgradeFailure(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code != NSURLErrorCancelled
    }

    /// Starts a replacement load once WebKit has cancelled the current one.
    private func loadAfterCancel(_ url: URL) {
        Task { @MainActor [weak self] in
            self?.webView.load(URLRequest(url: url))
        }
    }
}

// MARK: - Navigation

extension BrowserTab: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        let policy = await decidePolicy(for: navigationAction)
        if navigationAction.targetFrame?.isMainFrame ?? true {
            preferences.preferredContentMode = contentMode(for: navigationAction.request.url)
            // Reader View pages never run scripts.
            preferences.allowsContentJavaScript = !readerNavigation
        }
        return (policy, preferences)
    }

    private func decidePolicy(for navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = navigationAction.request.url else { return .cancel }
        if readerPending, navigationAction.targetFrame?.isMainFrame ?? true {
            // Our own Reader View page: no rewriting.
            readerPending = false
            readerNavigation = true
            return .allow
        }
        // <a download> links and the like.
        if navigationAction.shouldPerformDownload { return .download }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let scheme = target.scheme?.lowercased() ?? ""

        // Only the file the person opened, not one a page points to.
        if target.isFileURL { return target.path == openedFile?.path ? .allow : .cancel }

        // Phone numbers, mail and App Store links open in their apps.
        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
            // Only links do. A script that clicks on one looks just like a tap, though.
            if navigationAction.navigationType == .linkActivated {
                let source = navigationAction.sourceFrame.securityOrigin.host
                if asksBeforeApps(source) {
                    askToOpen(target, from: source.isEmpty ? host : source)
                } else {
                    _ = await UIApplication.shared.open(target)
                }
            }
            return .cancel
        }
        guard isMainFrame else { return .allow }
        // A link for a new tab: checked there, not in this tab's page.
        guard navigationAction.targetFrame != nil else { return allowInTab(target) }
        if network.profiles.unreadable {
            loadError = ProfileStore.unreadableMessage
            return .cancel
        }
        if settings.blockTrackers { await blocker.waitForLists() }
        // The window may have closed while waiting.
        guard store != nil else { return .cancel }

        if let popup = uncheckedPopup, let host = target.host() {
            // The first real page of a window another page opened.
            uncheckedPopup = nil
            let decision = popupDecision(to: host, from: popup.openerHost, tappedLink: popup.tappedLink)
            if decision == .offer, let opener, store?.setAside(self) == true {
                opener.offer(self)
            } else if decision != .open {
                opener?.countBlocked(1)
                Task { @MainActor [weak self] in
                    if let self { self.store?.close(self) }
                }
                return .cancel
            }
        }
        guard await waitToOpen(), store != nil else { return .cancel }

        if settings.warnDangerousSites, RemoteSwitches.isOn(RemoteSwitches.phishingWarnings),
           let host = target.host()?.lowercased(),
           !dangerAllowed.contains(host), store?.phishing.contains(host: host) == true {
            dangerWarning = target
            return .cancel
        }

        let isGet = (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET"
        // A site that puts the parameters back when they're gone gets its way.
        if isGet, settings.cleanTrackingLinks, let cleaned = LinkCleaner.clean(target), cleaned != cleanedURL {
            cleanedURL = cleaned
            loadAfterCancel(cleaned)
            return .cancel
        }
        if isGet, settings.httpsOnly, scheme == "http", let host = target.host()?.lowercased(),
           !Site.isLocal(host), !insecureHostsAllowed.contains(host) {
            // A tap starts afresh; a redirect goes on with the same load.
            if navigationAction.navigationType != .other { upgrade = HTTPSUpgrade() }
            if let secure = upgrade.secure(target) {
                loadAfterCancel(secure)
            } else {
                // The secure page led back here: ask instead of going in circles.
                insecureFallback = target
            }
            return .cancel
        }
        // A pop-up stays, because it can talk to the page that opened it.
        // So does a form: payments go from site to site that way.
        let stays = navigationAction.navigationType != .linkActivated || isUnderWay || opener != nil || target.host().map(Site.base) == host.map(Site.base)
        let rule = ruleAfter(target, stays: stays)
        if rule != ruleProfileID {
            // Not now: WebKit still waits for this web view's answer. A form
            // that is sent is lost, but the page opens.
            let asked = madeWebView
            Task { @MainActor [weak self] in
                guard let self, self.store != nil, self.madeWebView === asked else { return }
                self.cross(to: rule)
                self.start(target)
            }
            return .cancel
        }
        applyBlocking(for: target)
        applyPopupSetting(for: target)
        return allowInTab(target)
    }

    /// Lets a page load. In tabs that ask before opening apps it stays in the
    /// browser: a plain .allow lets WebKit hand a tapped link to the site's
    /// own app, which would go out around the proxy or Tor. WebKit has
    /// no public name for this policy (_WKNavigationActionPolicyAllowWithoutTryingAppLink).
    private func allowInTab(_ target: URL) -> WKNavigationActionPolicy {
        guard asksBeforeApps(target.host()) else { return .allow }
        return WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
    }

    /// What to do with a window a page opened (PopupPolicy).
    private func popupDecision(to target: String, from openerHost: String?, tappedLink: Bool) -> PopupPolicy.Decision {
        guard settings.blockTrackers, settings.shieldsUp(for: openerHost, isPrivate: isPrivate) else { return .open }
        return PopupPolicy.decide(
            target: target, openerHost: openerHost, tappedLink: tappedLink,
            popupsBlocked: settings.popupsBlocked(for: openerHost, isPrivate: isPrivate), isListed: blocker.isPopupListed(target)
        )
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
        insecureFallback = nil
        isUnderWay = true
        if navigation !== personLoad {
            personLoad = nil
            personLoading = false
            updateAddress()
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        // Not the address the person asked for any more, so it waits for its page.
        personLoad = nil
        personLoading = false
        updateAddress()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isUnderWay = false
        personLoad = nil
        personLoading = false
        if let committed = webView.url {
            shownURL = committed
            url = committed
        }
        isReader = readerNavigation
        readerNavigation = false
        blockedHosts = [:]
        if !isPrivate, !isReader, let url = webView.url {
            store?.library.recordVisit(url: url, title: webView.title ?? "")
        }
        blockedCount = 0
        discardBlockedPopup()
        pageSite = webView.url?.host().map(Site.base(of:))
        upgrade.opened()
        cleanedURL = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isUnderWay = false
        if navigation === personLoad {
            personLoad = nil
            personLoading = false
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        // WebKit reports "frame load interrupted" when a download or app link takes over.
        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
        let failedURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
        // The problem page covers the tab, so it can say which address it was.
        if shownURL == nil, let failedURL { url = failedURL }
        if isUpgradeFailure(error),
           let failedHost = failedURL?.host() ?? webView.url?.host(), upgrade.isTrying(failedHost),
           var components = failedURL.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) {
            components.scheme = "http"
            insecureFallback = components.url
            upgrade = HTTPSUpgrade()
            return
        }
        if case .failed(let reason) = network.engine.state,
           groupID != nil || network.engine.needsEngine(profile, throughEngine: network.directThroughEngine) {
            // Says more than "can't connect", which is all WebKit knows.
            loadError = reason
        } else if profile.kind == .tor, !network.profiles.torEnabled {
            loadError = "This tab uses Tor, and Tor is off, so nothing was opened. Turn Tor on in Settings, or choose another country for the tab."
        } else {
            loadError = error.localizedDescription
        }
    }

    /// Files the web view can't show, or that the site marks as attachments,
    /// are downloaded.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if !navigationResponse.canShowMIMEType { return .download }
        if navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().hasPrefix("attachment") {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        store?.downloads.track(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        store?.downloads.track(download)
        // A site rule made a new web view for what turned out to be a file:
        // show the page again. The download goes on without this one.
        if webView === madeWebView, webView.backForwardList.currentItem == nil, !crossings.isEmpty { goBackAcross() }
    }

    /// WebKit lost the page: opens it again, but not for ever if the page
    /// itself is what stops it. iOS also takes pages out of sight to free
    /// memory; those open again when they're shown.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView.window != nil, UIApplication.shared.applicationState != .background else {
            lostOutOfSight = true
            return
        }
        let again = lastCrash.map { Date.now.timeIntervalSince($0) < 5 * 60 } ?? false
        lastCrash = .now
        if again {
            loadError = "This page stopped working twice, so One Browser stopped reloading it."
        } else {
            webView.reload()
        }
    }

    /// Call when the tab is shown. A tab without a web view opens its page by itself.
    func openIfLost() {
        guard lostOutOfSight else { return }
        lostOutOfSight = false
        madeWebView?.reload()
    }
}

// MARK: - Links to other apps

extension BrowserTab {
    struct AppLink {
        /// The site that wants to open it.
        let site: String
        let url: URL
    }

    /// Whether another app could give away what this tab hides: the tab is
    /// private, or its page or one of these hosts goes through a proxy,
    /// server or Tor. Then no app opens before the person agrees.
    func asksBeforeApps(_ hosts: String?...) -> Bool {
        isPrivate || ([host] + hosts).contains { usesProxy(for: $0) }
    }

    /// Asks the person about an app link. A page gets one question, not a row
    /// of them, and a pop-up shares it with the page that opened it.
    func askToOpen(_ link: URL, from site: String?) {
        guard store?.selected === self, takeAppQuestion() else { return }
        appLink = AppLink(site: site.map(Site.normalized) ?? "This page", url: link)
    }

    /// The person agreed.
    func openAppLink(_ link: AppLink) {
        allowAppQuestion()
        UIApplication.shared.open(link.url)
    }

    func dismissAppLink() { appLink = nil }

    /// Uses up the question. Returns false if a page already did.
    private func takeAppQuestion() -> Bool {
        if let opener { return opener.takeAppQuestion() }
        defer { mayAskAboutApps = false }
        return mayAskAboutApps
    }

    private func allowAppQuestion() {
        appLink = nil
        mayAskAboutApps = true
        opener?.allowAppQuestion()
    }
}

// MARK: - New windows

extension BrowserTab: WKUIDelegate {
    /// The menu for a link held down. iOS's own opens the page in Safari from
    /// its preview, and phone and mail links straight in their apps. In tabs
    /// that ask first, the menu has only WebKit's actions, without a preview.
    func webView(
        _ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo
    ) async -> UIContextMenuConfiguration? {
        guard asksBeforeApps(elementInfo.linkURL?.host()) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { UIMenu(children: $0) }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Links and windows that open a new window open in a new tab, made
        // from WebKit's configuration so the page that opened it can still
        // talk to it (Sign in with Google or Apple, PayPal and other pop-ups).
        // Pop-ups a page opens without a tap are stopped by WebKit when
        // "Block Pop-ups" is on. The new tab keeps this tab's country and group.
        guard let store else { return nil }
        let tappedLink = navigationAction.navigationType == .linkActivated
        // An empty window is checked when its first page loads (decidePolicy).
        let decision = navigationAction.request.url?.host().map {
            popupDecision(to: $0, from: host, tappedLink: tappedLink)
        } ?? .open
        if decision == .block {
            countBlocked(1)
            return nil
        }
        let popup = store.newPopupTab(
            configuration: configuration, opener: self, tappedLink: tappedLink, stopped: decision == .offer)
        if decision == .offer { offer(popup) }
        return popup.webView
    }

    /// Camera and microphone: iOS asks the person, naming the site. In tabs
    /// that go through a proxy or Tor the answer is no, since video calls
    /// there would need WebRTC, which is off.
    func webView(
        _ webView: WKWebView,
        decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        usesProxy(for: host) || usesProxy(for: origin.host) ? .deny : .prompt
    }

    /// The page closed its own window (window.close()), as sign-in pop-ups do.
    func webViewDidClose(_ webView: WKWebView) {
        guard webView === madeWebView else { return }
        if let opener, opener.blockedPopup === self {
            opener.discardBlockedPopup()
        } else {
            store?.close(self)
        }
    }
}

// MARK: - Blocked count

extension BrowserTab {
    func countBlocked(_ count: Int) {
        guard count > 0 else { return }
        blockedCount += count
        settings.totalBlocked += count
    }

    // MARK: Stopped pop-ups

    /// Stops a pop-up of this page and offers it in the "Pop-up blocked" banner.
    func offer(_ popup: BrowserTab) {
        discardBlockedPopup()
        popup.uncheckedPopup = nil
        popup.onHold = true
        blockedPopup = popup
        countBlocked(1)
    }

    /// Opens the pop-up from the banner: its first page goes on loading.
    func openBlockedPopup() {
        guard let popup = blockedPopup else { return }
        blockedPopup = nil
        store?.showPopup(popup)
        popup.endHold(opening: true)
    }

    /// Closes the stopped pop-up: it wasn't wanted, or the page that opened
    /// it is gone.
    func discardBlockedPopup() {
        guard let popup = blockedPopup else { return }
        blockedPopup = nil
        popup.close()
    }

    /// Holds a stopped pop-up's page until the person opens it. Loading its
    /// address again later instead would cut it off from the page that opened
    /// it (window.opener). Returns false if it was discarded.
    private func waitToOpen() async -> Bool {
        guard onHold else { return true }
        return await withCheckedContinuation { waiting.append($0) }
    }

    private func endHold(opening: Bool) {
        onHold = false
        let answers = waiting
        waiting = []
        for answer in answers { answer.resume(returning: opening) }
    }
}

extension BrowserTab: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == ResourceWatcher.messageName, attachedRules != nil,
              let body = message.body as? [String: Any],
              let hosts = body["hosts"] as? [String] else { return }
        var added = 0
        for host in hosts {
            let lower = host.lowercased()
            // Only third-party requests are blocked, as in the rule list.
            if Site.base(of: lower) == pageSite { continue }
            if blocker.isListed(lower) {
                added += 1
                blockedHosts[lower, default: 0] += 1
            }
        }
        countBlocked(added)
    }
}
