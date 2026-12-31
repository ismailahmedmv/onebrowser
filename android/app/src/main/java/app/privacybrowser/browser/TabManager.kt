package app.privacybrowser.browser

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.net.http.SslError
import android.os.Message
import android.view.View
import android.webkit.GeolocationPermissions
import android.webkit.PermissionRequest
import android.webkit.ValueCallback
import android.webkit.CookieManager
import android.webkit.HttpAuthHandler
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerClient
import android.webkit.ServiceWorkerController
import android.webkit.SslErrorHandler
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.graphics.scale
import androidx.core.view.drawToBitmap
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import app.privacybrowser.blocking.AddressParser
import app.privacybrowser.blocking.Blocker
import app.privacybrowser.blocking.CosmeticFilter
import app.privacybrowser.blocking.LinkCleaner
import app.privacybrowser.blocking.PopupPolicy
import app.privacybrowser.blocking.RemoteSwitches
import app.privacybrowser.blocking.RequestType
import app.privacybrowser.blocking.Site
import app.privacybrowser.network.AppNetwork
import app.privacybrowser.network.CountryProfile
import app.privacybrowser.network.GroupColour
import app.privacybrowser.network.NetworkEngine
import app.privacybrowser.network.ProfileKind
import app.privacybrowser.network.TabGroup
import app.privacybrowser.settings.AppSettings
import java.io.ByteArrayInputStream
import java.lang.ref.WeakReference
import java.util.UUID
import kotlin.math.roundToInt

/** All open tabs, normal and private, and which one is showing. */
class TabManager(
    private val context: Context,
    val settings: AppSettings,
    val blocker: Blocker,
    val network: AppNetwork,
) {
    val tabs = mutableStateListOf<BrowserTab>()
    val privateTabs = mutableStateListOf<BrowserTab>()
    var selectedId by mutableStateOf<Long?>(null)
        private set

    /** True when private tabs get their own cookies and storage (WebView profiles). */
    val privateTabsIsolated: Boolean = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)

    private var nextId = 1L
    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    private val sessionPrefs = context.getSharedPreferences("onebrowser_tabs", Context.MODE_PRIVATE)

    /** File pickers, full screen and permission prompts; set by MainActivity. */
    var host: PageHost? = null

    val downloads = Downloads(context, network.engine)
    val library = Library(context)
    val lists = app.privacybrowser.blocking.ListUpdater(context, network.engine)
    /** Known phishing and malware sites; read by the network thread. */
    @Volatile var phishing = app.privacybrowser.blocking.PhishingList(null)
        private set
    /** Made fresh at each launch, so fingerprint answers change between sessions. */
    private val fingerprintSeed = (java.security.SecureRandom().nextInt() ushr 1).coerceAtLeast(1)
    private fun asset(name: String): String? =
        runCatching { context.assets.open(name).bufferedReader().readText() }.getOrNull()
    private val cookieScript by lazy { asset("pagescripts/cookie-banners.js") }
    private val fingerprintScript by lazy { asset("pagescripts/fingerprint.js")?.replace("__ONE_SEED__", fingerprintSeed.toString()) }
    private val videoAdsScript by lazy { asset("pagescripts/video-ads.js") }
    /** For YouTube's own player, which needs its own way of skipping ads. */
    private val youTubeScript by lazy { asset("pagescripts/youtube.js") }

    private val readerScript: String? by lazy {
        runCatching { context.assets.open("reader.js").bufferedReader().readText() }.getOrNull()
    }

    init {
        network.engine.guardVideoPlayer { tabs.any { mayUseProxy(it) } || privateTabs.any { mayUseProxy(it) } }
        removeLeftoverPrivateProfiles()
        Thread { loadPhishingList() }.start()
        if (!restoreSession()) newDefaultTab()
    }

    /** Checks for new lists and switches, once a day, off the main thread. Call each time the app comes on screen. */
    fun checkLists() {
        // Wait for the engine, since list downloads go through it.
        network.engine.whenReady {
            Thread {
                val changes = lists.updateIfDue()
                if (changes.lists) {
                    loadPhishingList()
                    blocker.load(context)
                }
                if (changes.switches) main.post { applyPageScriptSettings() }
            }.start()
        }
    }

    /** Runs [block] once pages go through the network engine and ads can be blocked. */
    private fun whenReady(block: () -> Unit) = network.engine.whenReady {
        if (settings.blockTrackers) blocker.whenReady(block) else block()
    }

    private fun loadPhishingList() {
        val file = lists.file("common/phishing.bin") ?: return
        phishing = app.privacybrowser.blocking.PhishingList(runCatching { file.readBytes() }.getOrNull())
    }

    /** True if the page shouldn't open before a warning; sets the tab's warning. */
    private fun dangerous(tab: BrowserTab, url: String): Boolean {
        if (!settings.warnDangerousSites || !lists.switches.isOn(RemoteSwitches.PHISHING_WARNINGS)) return false
        val host = Uri.parse(url).host?.lowercase() ?: return false
        if (host in tab.dangerAllowed || !phishing.contains(host)) return false
        tab.dangerWarning = url
        return true
    }

    fun continueToDangerousSite(tab: BrowserTab) {
        val url = tab.dangerWarning ?: return
        Uri.parse(url).host?.lowercase()?.let(tab.dangerAllowed::add)
        tab.dangerWarning = null
        load(tab, url, stays = true)
    }

    fun leaveDangerousSite(tab: BrowserTab) {
        tab.dangerWarning = null
        if (tab.webView.url == null) tab.url = null
    }

    // region Saving tabs between launches

    /** Saves the normal tabs, so they're back after the app closes. Private tabs are never saved. */
    fun saveSession() {
        if (settings.clearOnExit) {
            sessionPrefs.edit().remove(K_SESSION).apply()
            return
        }
        val saved = tabs.mapNotNull { tab ->
            tab.url?.takeIf { it.startsWith("https://") || it.startsWith("http://") }
                ?.let { SavedTab(it, tab.title, tab.countryId, tab.groupId, tab.ruleId, tab.waitsForTap) to tab }
        }
        if (!settings.restoreTabs || saved.isEmpty()) {
            sessionPrefs.edit().remove(K_SESSION).apply()
            return
        }
        val selectedIndex = saved.indexOfFirst { it.second.id == selectedId }.takeIf { it >= 0 }
        sessionPrefs.edit().putString(K_SESSION, SavedSession(saved.map { it.first }, selectedIndex).encode()).apply()
    }

    /**
     * Opens the tabs saved at the last close. Only the one on screen loads;
     * the others load when they're opened. Returns false if none were saved.
     */
    private fun restoreSession(): Boolean {
        if (!settings.restoreTabs) return false
        val session = SavedSession.decode(sessionPrefs.getString(K_SESSION, null)) ?: return false
        val restored = session.tabs.map { saved ->
            val rule = network.ruleAfter(Uri.parse(saved.url).host, saved.ruleId, saved.countryId, saved.groupId, stays = true)
            newTab(countryId = saved.countryId, groupId = saved.groupId, ruleId = rule).also {
                it.url = saved.url
                it.title = saved.title
                it.pendingLoad = true
                // Its rule or country is gone, or it was waiting already: the page would see the real address.
                val gone = saved.waits || saved.ruleId != null || saved.countryId != null && it.countryId == null || saved.groupId != null && it.groupId == null
                if (gone && !routeOf(it).usesProxy) waitForTap(it, null)
            }
        }
        select(restored[session.selected ?: restored.lastIndex])
        if (settings.alwaysPrivate) newTab(isPrivate = true)
        return true
    }

    // endregion

    val selected: BrowserTab?
        get() = selectedId?.let { id -> tabs.firstOrNull { it.id == id } ?: privateTabs.firstOrNull { it.id == id } }

    fun newTab(
        url: String? = null,
        isPrivate: Boolean = false,
        sharedProfile: String? = null,
        countryId: String? = null,
        groupId: String? = null,
        ruleId: String? = null,
    ): BrowserTab {
        val group = network.profiles.group(groupId)?.takeIf { privateTabsIsolated && !isPrivate }
        val country = if (group != null) null else network.countryId(countryId)
        val profile = group?.webViewProfile ?: webViewProfileFor(isPrivate, country, sharedProfile)
        val store = BrowserTab.profileNameFor(profile, isPrivate, group?.id, ruleId)
        val tab = BrowserTab(nextId++, isPrivate, profile, createWebView(store, isPrivate), country, group?.id, ruleId)
        attachClients(tab)
        updateWebRtcGuard(tab)
        updatePageScripts(tab, null)
        if (isPrivate) privateTabs.add(tab) else tabs.add(tab)
        selectedId = tab.id
        url?.let { address ->
            tab.url = address
            whenReady { load(tab, address) }
        }
        return tab
    }

    /**
     * The WebView profile for a tab. Private tabs get their own; normal tabs
     * with their own country share one per country, so a site stays signed in
     * per country; normal tabs that follow the default use the main one.
     */
    private fun webViewProfileFor(isPrivate: Boolean, countryId: String?, shared: String?): String? = when {
        isPrivate && privateTabsIsolated -> shared ?: "$PRIVATE_PREFIX${UUID.randomUUID()}"
        !isPrivate && countryId != null && privateTabsIsolated -> "$COUNTRY_PREFIX$countryId"
        else -> null
    }

    /** A new tab of the kind chosen in settings: private, or normal. */
    fun newDefaultTab(url: String? = null): BrowserTab = newTab(url, isPrivate = settings.alwaysPrivate)

    /** Goes up when another app sends a link, so the interface shows its page. */
    var linksOpened by mutableIntStateOf(0)
        private set

    fun openFromOtherApp(url: String) {
        newDefaultTab(url)
        linksOpened += 1
    }

    // region Tab groups

    /** Groups need WebView profiles to keep their cookies apart. */
    val groupsSupported: Boolean get() = privateTabsIsolated

    fun tabsIn(group: TabGroup): List<BrowserTab> = tabs.filter { it.groupId == group.id }

    /** Makes a group and opens its first tab. */
    fun createGroup(name: String, colour: GroupColour, profileId: String?): TabGroup {
        val group = TabGroup(
            name = name.trim().ifEmpty { "Group ${network.profiles.groups.size + 1}" },
            colour = colour,
            profileId = profileId,
        )
        network.profiles.addGroup(group)
        network.profiles.turnTorOnFor(profileId)
        network.apply()
        newTab(groupId = group.id)
        return group
    }

    /** Saves a renamed or re-coloured group, or one with a new country. */
    fun updateGroup(group: TabGroup) {
        val before = network.profiles.group(group.id) ?: return
        network.profiles.updateGroup(group)
        // Not for a new name: Tor may be off on purpose.
        if (before.profileId != group.profileId) network.profiles.turnTorOnFor(group.profileId)
        network.apply()
        if (before.profileId != group.profileId) {
            // Open connections keep their old route, so the group's tabs start afresh.
            tabsIn(group).forEach { tab ->
                tab.crossings.clear()
                tab.ruleId = ruleAfter(tab, tab.host, stays = true)
                rebuildWebView(tab)
            }
        }
    }

    /** Closes a group's tabs and deletes its cookies and logins. */
    fun deleteGroup(group: TabGroup) {
        tabsIn(group).forEach(::close)
        network.profiles.deleteGroup(group.id)
        network.apply()
        deleteProfiles(group.webViewProfile)
    }

    /** Moves a tab into a group, or out of one (null). The page opens again with the new cookies. */
    fun move(tab: BrowserTab, group: TabGroup?) {
        if (tab.isPrivate || tab.groupId == group?.id) return
        val url = tab.url
        val moved = newTab(url, groupId = group?.id)
        close(tab)
        selectedId = moved.id
    }

    // endregion

    /** Moves a tab to another country profile, or back to the default (null), and reloads it. */
    fun switchCountry(tab: BrowserTab, countryId: String?, reopen: Boolean = true) =
        switchCountry(tab, countryId, reopen, stays = false)

    /** With [stays], the tab stays where a site rule put it (AppNetwork.ruleAfter). */
    private fun switchCountry(tab: BrowserTab, countryId: String?, reopen: Boolean, stays: Boolean) {
        if (network.perTabProfiles && CountryProfile.torCountry(countryId) != null && !network.profiles.torEnabled) {
            network.profiles.turnTorOnFor(countryId)
            network.apply()
        }
        val country = network.countryId(countryId)
        val rule = network.ruleAfter(tab.host, tab.ruleId, country, tab.groupId, stays)
        if (country == tab.countryId && rule == tab.ruleId) return
        val oldProfile = tab.baseProfileName
        tab.countryId = country
        tab.ruleId = rule
        tab.crossings.clear()
        // A private tab gets a fresh profile, since the old one is signed in to the old route.
        tab.baseProfileName = webViewProfileFor(tab.isPrivate, country, shared = null)
        rebuildWebView(tab, reopen)
        if (oldProfile != null && oldProfile.startsWith(PRIVATE_PREFIX) &&
            privateTabs.none { it.baseProfileName == oldProfile }
        ) deleteProfiles(oldProfile)
    }

    /**
     * Call after profiles, private DNS or Tor change. Tabs whose country
     * profile was deleted go back to the default. A page opened through one
     * profile doesn't live on in another: its tab starts afresh.
     */
    fun applyNetworkChange() {
        // First those that would go out directly now, before the engine hears
        // of it: their open pages could go on there.
        val (exposed, others) = (tabs + privateTabs).partition { tab ->
            val rule = ruleAfter(tab, tab.host, stays = true)
            tab.route?.usesProxy == true && !network.effectiveProfile(tab.countryId, tab.groupId, rule).usesProxy
        }
        followNetworkChange(exposed)
        network.apply()
        followNetworkChange(others)
        removeUnusedCountryProfiles()
    }

    private fun followNetworkChange(changed: List<BrowserTab>) {
        changed.forEach { tab ->
            discardBlockedPopup(tab)
            val before = tab.route
            val ruleBefore = tab.ruleId
            // The pages Back would open may have a rule now, or no longer.
            tab.crossings.clear()
            tab.updateNavigation()
            tab.ruleId = ruleAfter(tab, tab.host, stays = true)
            val now = routeOf(tab)
            // Going from a server or Tor to Direct shows sites the real address,
            // so the page waits for a tap instead of opening by itself.
            val exposed = before?.usesProxy == true && !now.usesProxy
            if (tab.countryId != null && network.countryId(tab.countryId) == null) {
                switchCountry(tab, null, reopen = !exposed, stays = true)
            } else if (before != null && !before.sameRoute(now) || ruleBefore != tab.ruleId || routeUnavailable(tab) != tab.routeBlocked) {
                rebuildWebView(tab, reopen = !exposed)
            } else {
                // A site rule may have come or gone.
                updateWebRtcGuard(tab)
            }
        }
    }

    /** The phone's text size changed. New WebViews follow it by themselves; open ones need to be told. */
    fun setTextSize(fontScale: Float) {
        (tabs + privateTabs).forEach { it.webView.settings.textZoom = (100 * fontScale).roundToInt() }
    }

    /** Request Desktop Website: on or off for this tab, remembered for the site unless the tab is private. */
    fun toggleDesktop(tab: BrowserTab) {
        val on = !tab.showsDesktop
        tab.desktopChoice = on
        if (!tab.isPrivate) tab.host?.let { network.profiles.setDesktop(on, it) }
        applyDesktop(tab, tab.host)
        reload(tab)
    }

    /** Sets the user agent for [host]. Returns true if it changed. */
    private fun applyDesktop(tab: BrowserTab, host: String?): Boolean {
        val want = tab.desktopChoice ?: network.profiles.wantsDesktop(host)
        if (want == tab.showsDesktop) return false
        tab.showsDesktop = want
        tab.webView.settings.userAgentString = if (want) DesktopMode.userAgent(context) else null
        return true
    }

    fun select(tab: BrowserTab) {
        selected?.lastActive = System.currentTimeMillis()
        selectedId = tab.id
        tab.lastActive = System.currentTimeMillis()
        tab.sleepingState?.let { state ->
            // Wake: the page and its back and forward history come back.
            tab.sleepingState = null
            tab.pendingLoad = tab.webView.restoreState(state) == null
            if (!tab.pendingLoad) tab.updateNavigation()
        }
        if (tab.pendingLoad) {
            tab.pendingLoad = false
            tab.url?.let { url -> whenReady { load(tab, url, stays = true) } }
        }
    }

    fun close(tab: BrowserTab) {
        val wasSelected = tab.id == selectedId
        discardBlockedPopup(tab)
        if (tab.isPrivate) privateTabs.remove(tab) else tabs.remove(tab)
        if (privateTabs.isEmpty()) settings.forgetPrivateChoices()
        destroy(tab.webView, tab.isPrivate)
        // Country and group profiles stay: they hold logins that outlive the tab.
        tab.baseProfileName?.takeIf { tab.isPrivate }?.let { name ->
            if (privateTabs.none { it.baseProfileName == name }) deleteProfiles(name)
        }
        if (!wasSelected) return
        val sameKind = if (tab.isPrivate) privateTabs else tabs
        val next = sameKind.lastOrNull() ?: tabs.lastOrNull()
        if (next != null) select(next) else newDefaultTab()
    }

    fun closeAll(isPrivate: Boolean) {
        if (isPrivate) privateLocked = false
        (if (isPrivate) privateTabs.toList() else tabs.toList()).forEach(::close)
    }

    /**
     * Ends every page when the screen that shows them goes away, so nothing
     * runs on unseen and private data goes. Save the session first.
     */
    fun shutDown() {
        val all = tabs + privateTabs
        all.forEach(::discardBlockedPopup)
        tabs.clear()
        privateTabs.clear()
        settings.forgetPrivateChoices()
        all.forEach { destroy(it.webView, it.isPrivate) }
        all.filter { it.isPrivate }.mapNotNull { it.baseProfileName }.distinct().forEach(::deleteProfiles)
    }

    fun tabFor(webView: WebView): BrowserTab? =
        (tabs + privateTabs).firstOrNull { it.webView === webView }

    /** Opens what the user typed: a web address, or a search. */
    fun open(input: String, tab: BrowserTab) {
        tab.appsRefused.clear()
        // Nothing loads until WebViews go through the network engine.
        AddressParser.urlFor(input, settings.searchEngine)?.let { whenReady { load(tab, it) } }
    }

    /** Opens [url]. With [stays], the tab stays where a site rule put it (AppNetwork.ruleAfter). */
    fun load(tab: BrowserTab, url: String, stays: Boolean = false) {
        if (routeUnavailable(tab)) return refuseLoad(tab)
        if (dangerous(tab, url)) return
        val rule = ruleAfter(tab, Uri.parse(url).host, stays)
        tab.waitsForTap = false
        if (rule != tab.ruleId) cross(tab, rule, leaving(tab))
        updatePageScripts(tab, Uri.parse(url).host)
        tab.loadError = null
        tab.insecureFallback = null
        val address = rewrite(tab, url) ?: url
        applyDesktop(tab, Uri.parse(address).host)
        tab.webView.loadUrl(address)
    }

    fun reload(tab: BrowserTab) {
        if (routeUnavailable(tab)) return refuseLoad(tab)
        tab.loadError = null
        tab.appsRefused.clear()
        val url = tab.url
        if (tab.webView.url == null && url != null) load(tab, url, stays = true) else tab.webView.reload()
    }

    // region Site rules

    /** The profile this tab's pages go out through now. */
    fun routeOf(tab: BrowserTab) = network.effectiveProfile(tab.countryId, tab.groupId, tab.ruleId)

    private fun ruleAfter(tab: BrowserTab, host: String?, stays: Boolean) =
        network.ruleAfter(host, tab.ruleId, tab.countryId, tab.groupId, stays)

    /** The page a tab is about to leave for another WebView, if it's one to go back to. */
    private fun leaving(tab: BrowserTab): Crossing? {
        val page = tab.pageUrl?.takeIf { it.startsWith("https://") || it.startsWith("http://") } ?: return null
        val state = android.os.Bundle()
        if (tab.isReader || tab.webView.saveState(state) == null) return null
        return Crossing(page, tab.ruleId, state)
    }

    /**
     * Gives the tab a WebView on the profile a site rule asks for, or its own
     * again. A WebView can't change its cookies or its sign-in to the engine,
     * so this is the only way to take everything a page loads along.
     */
    private fun cross(tab: BrowserTab, ruleId: String?, from: Crossing?) {
        if (from != null) tab.crossings.addLast(from)
        if (tab.crossings.size > MAX_CROSSINGS) tab.crossings.removeFirst()
        tab.ruleId = ruleId
        tab.sleepingState = null
        destroy(renewWebView(tab), tab.isPrivate)
        tab.updateNavigation()
    }

    /** Back, also to a page from before a site rule moved the tab. */
    fun goBack(tab: BrowserTab) {
        if (tab.webView.canGoBack()) return tab.webView.goBack()
        val from = tab.crossings.removeLastOrNull() ?: return
        cross(tab, from.ruleId, from = null)
        tab.url = from.url
        tab.loadError = null
        if (from.state == null || tab.webView.restoreState(from.state) == null) load(tab, from.url, stays = true)
        tab.updateNavigation()
    }

    // endregion

    fun continueInsecure(tab: BrowserTab) {
        val fallback = tab.insecureFallback ?: return
        Uri.parse(fallback).host?.let { tab.insecureHostsAllowed.add(it.lowercase()) }
        load(tab, fallback, stays = true)
    }

    fun setShields(up: Boolean, tab: BrowserTab) {
        val host = tab.host ?: return
        settings.setShields(up, host, tab.isPrivate)
        (if (tab.isPrivate) privateTabs.toList() else tabs + privateTabs)
            .filter { it.host?.let(Site::normalized) == Site.normalized(host) && (it === tab || !it.waitsForTap) }
            .forEach {
                updatePageScripts(it, it.host)
                reload(it)
            }
    }

    fun applyPopupSetting() {
        (tabs + privateTabs).forEach {
            it.webView.settings.javaScriptCanOpenWindowsAutomatically = !settings.popupsBlocked(it.host, it.isPrivate)
        }
    }

    fun setPopupsAllowed(allowed: Boolean, tab: BrowserTab) {
        val host = tab.host ?: return
        settings.setPopupsAllowed(allowed, host, tab.isPrivate)
        applyPopupSetting()
    }

    fun capturePreview(tab: BrowserTab) {
        val view = tab.webView
        if (!view.isLaidOut || view.width == 0 || view.height == 0) return
        runCatching {
            val bitmap = view.drawToBitmap(Bitmap.Config.RGB_565)
            val width = 360
            val height = (bitmap.height * width.toFloat() / bitmap.width).toInt().coerceAtLeast(1)
            tab.preview = bitmap.scale(width, height).asImageBitmap()
        }
    }

    // region Tab sleep

    /**
     * Puts idle tabs to sleep: each gives up its page (keeping its history)
     * and gets an empty WebView, so idle tabs use little memory. With [all],
     * every tab but the one on screen sleeps, as when Android says memory is
     * low. Private tabs never sleep, since their cookies would be lost.
     */
    fun sleepIdleTabs(all: Boolean = false, now: Long = System.currentTimeMillis()) {
        tabs.filter { it.id != selectedId && it.sleepingState == null && !it.pendingLoad && !it.isLoading }
            .filter { all || now - it.lastActive > SLEEP_AFTER_MS }
            .forEach { tab ->
                val state = android.os.Bundle()
                if (tab.webView.saveState(state) == null) return@forEach
                capturePreview(tab)
                destroy(renewWebView(tab), isPrivate = false)
                tab.sleepingState = state
            }
    }

    // endregion

    // region Private tab lock

    /** Private tabs are hidden until fingerprint, face or screen lock. */
    var privateLocked by mutableStateOf(false)
        private set

    /** Called when the app is left. */
    fun lockPrivateTabsIfWanted() {
        if (settings.lockPrivateTabs && privateTabs.isNotEmpty()) privateLocked = true
    }

    fun unlockPrivateTabs() {
        privateLocked = false
    }

    // endregion

    // region Reader View, Find on Page, Fire button

    /**
     * Shows the page as plain text and pictures. Calls [onResult] with false
     * if the page has no article. Back returns to the page.
     */
    fun showReader(tab: BrowserTab, onResult: (Boolean) -> Unit) {
        val script = readerScript
        val pageUrl = tab.url
        if (script == null || pageUrl == null) return onResult(false)
        tab.webView.evaluateJavascript(script) { result ->
            val html = runCatching { org.json.JSONArray("[$result]").optString(0, "") }.getOrDefault("")
            if (result == null || result == "null" || html.isBlank()) return@evaluateJavascript onResult(false)
            tab.readerPending = true
            tab.webView.loadDataWithBaseURL(pageUrl, html, "text/html", "utf-8", pageUrl)
            onResult(true)
        }
    }

    fun find(tab: BrowserTab, text: String) {
        tab.findText = text
        tab.webView.setFindListener { active, count, _ ->
            tab.findActive = active
            tab.findCount = count
        }
        if (text.isEmpty()) tab.webView.clearMatches() else tab.webView.findAllAsync(text)
    }

    fun findNext(tab: BrowserTab, forward: Boolean) = tab.webView.findNext(forward)

    fun endFind(tab: BrowserTab) {
        tab.webView.clearMatches()
        tab.findText = null
        tab.findCount = 0
    }

    /**
     * Closes every tab and forgets everything: cookies, site data and cache
     * for every country and group, history and the saved tabs. Bookmarks,
     * settings and downloaded files stay.
     */
    @SuppressLint("RequiresFeature")
    fun burnEverything() {
        (tabs + privateTabs).toList().forEach { tab ->
            discardBlockedPopup(tab)
            if (tab.isPrivate) privateTabs.remove(tab) else tabs.remove(tab)
            destroy(tab.webView, isPrivate = true)
        }
        privateLocked = false
        settings.forgetPrivateChoices()
        clearBrowsingData()
        removeLeftoverPrivateProfiles()
        library.clearHistory()
        sessionPrefs.edit().remove(K_SESSION).apply()
        // The cache can only be cleared through a WebView.
        destroy(createWebView(profile = null, isPrivate = false), isPrivate = true)
        newDefaultTab()
    }

    // endregion

    /** Clears cookies, cache and site data for normal tabs, every country and group included. */
    @SuppressLint("RequiresFeature")
    fun clearBrowsingData() {
        CookieManager.getInstance().removeAllCookies(null)
        android.webkit.WebStorage.getInstance().deleteAllData()
        if (privateTabsIsolated) runCatching {
            ProfileStore.getInstance().allProfileNames
                .filter { it.startsWith(COUNTRY_PREFIX) || it.startsWith(GROUP_PREFIX) }
                .forEach(::deleteProfile)
        }
        tabs.forEach {
            it.webView.clearCache(true)
            it.webView.clearHistory()
            it.crossings.clear()
        }
    }

    /**
     * Cleans tracking links and upgrades http to https. Returns the address
     * to load instead, or null to load the original.
     */
    fun rewrite(tab: BrowserTab, url: String): String? {
        var result: String? = null
        if (settings.cleanTrackingLinks) result = LinkCleaner.clean(url)
        val current = result ?: url
        val uri = Uri.parse(current)
        val host = uri.host?.lowercase()
        if (settings.httpsOnly && uri.scheme.equals("http", ignoreCase = true) && host != null &&
            !Site.isLocal(host) && host !in tab.insecureHostsAllowed
        ) {
            val builder = uri.buildUpon().scheme("https")
            if (uri.port == 80) builder.encodedAuthority(uri.encodedAuthority?.removeSuffix(":80"))
            tab.upgradedHost = host
            result = builder.build().toString()
        }
        return result
    }

    /** Goes back to the tab that opened a stopped pop-up. The pop-up closes, or waits there if it's on [offer]. */
    private fun stopPopup(popup: BrowserTab, offer: String?) {
        if (popup !in tabs && popup !in privateTabs) return
        val opener = (tabs + privateTabs).firstOrNull { it.id == popup.openerId } ?: return close(popup)
        select(opener)
        if (offer == null) {
            close(popup)
        } else {
            discardBlockedPopup(opener)
            if (popup.isPrivate) privateTabs.remove(popup) else tabs.remove(popup)
            opener.blockedPopup = BlockedPopup(offer, popup)
        }
        opener.blockedCount += 1
        settings.addBlocked(1)
    }

    /**
     * Opens a pop-up the person asked for from the "Pop-up blocked" snackbar.
     * It's the window the page opened, so a sign-in can report back to that
     * page, and it has the same country, group and private cookies.
     */
    fun openBlockedPopup(opener: BrowserTab) {
        val popup = opener.blockedPopup ?: return
        opener.blockedPopup = null
        val tab = popup.tab
        tab.held = false
        tab.forgetHeldPage = true
        if (tab.isPrivate) privateTabs.add(tab) else tabs.add(tab)
        select(tab)
        whenReady { load(tab, popup.url, stays = true) }
    }

    /** Closes a tab's stopped pop-up: it wasn't wanted, or the page that opened it is gone. */
    fun discardBlockedPopup(opener: BrowserTab) {
        val popup = opener.blockedPopup ?: return
        opener.blockedPopup = null
        destroy(popup.tab.webView, popup.tab.isPrivate)
    }

    private fun discardBlockedPopup(window: WebView) {
        (tabs + privateTabs).firstOrNull { it.blockedPopup?.tab?.webView === window }?.let(::discardBlockedPopup)
    }

    /**
     * Hides ad boxes: a script that runs as each page starts asks for the
     * page's style sheet, so hiding is in place before the page shows.
     * Older WebViews get it when the page first draws instead.
     */
    @SuppressLint("RequiresFeature")
    private fun installElementHiding(webView: WebView, isPrivate: Boolean) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) ||
            !WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)
        ) return
        WebViewCompat.addWebMessageListener(webView, HIDING_BRIDGE, setOf("*")) { _, message, _, isMainFrame, reply ->
            if (!isMainFrame) return@addWebMessageListener
            val pageUrl = message.data ?: return@addWebMessageListener
            reply.postMessage(styleSheetFor(pageUrl, isPrivate))
        }
        WebViewCompat.addDocumentStartJavaScript(webView, HIDING_SCRIPT, setOf("*"))
    }

    private fun styleSheetFor(pageUrl: String, isPrivate: Boolean): String {
        val host = Uri.parse(pageUrl).host ?: return ""
        if (!settings.blockTrackersNow || !settings.shieldsUpNow(host, isPrivate)) return ""
        return blocker.styleSheet(pageUrl, host)
    }

    private val elementHidingAtStart: Boolean by lazy {
        WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) &&
            WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)
    }

    // region WebViews

    @SuppressLint("SetJavaScriptEnabled", "RequiresFeature")
    private fun createWebView(profile: String?, isPrivate: Boolean): WebView {
        val webView = WebView(context)
        if (profile != null) {
            ProfileStore.getInstance().getOrCreateProfile(profile)
            WebViewCompat.setProfile(webView, profile)
        }
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = !settings.blockPopups
            allowFileAccess = false
            allowContentAccess = false
            // Sites ask first; see onGeolocationPermissionsShowPrompt.
            setGeolocationEnabled(true)
            mediaPlaybackRequiresUserGesture = true
            loadWithOverviewMode = true
            useWideViewPort = true
            builtInZoomControls = true
            displayZoomControls = false
            if (isPrivate && profile == null) cacheMode = WebSettings.LOAD_NO_CACHE
        }
        cookieManagerFor(profile).setAcceptThirdPartyCookies(webView, false)
        installElementHiding(webView, isPrivate)
        watchServiceWorkers(profile)
        return webView
    }

    /** Gives a tab an empty WebView for its cookies and route. Returns the old one, to destroy. */
    private fun renewWebView(tab: BrowserTab): WebView {
        discardBlockedPopup(tab)
        tab.appQuestion = null
        val old = tab.webView
        tab.webRtcGuard = null
        tab.scriptsOffForLeak = false
        tab.pageScripts.clear()
        tab.pageScriptsShieldsUp = null
        tab.showsDesktop = false
        tab.webView = createWebView(tab.profileName, tab.isPrivate)
        attachClients(tab)
        updateWebRtcGuard(tab)
        updatePageScripts(tab, tab.host)
        applyDesktop(tab, tab.host)
        return old
    }

    /** Replaces a tab's WebView, after its country changed, and reopens its page. */
    private fun rebuildWebView(tab: BrowserTab, reopen: Boolean = true) {
        val before = tab.route
        destroy(renewWebView(tab), isPrivate = tab.isPrivate)
        tab.sleepingState = null
        tab.isLoading = false
        tab.updateNavigation()
        val url = tab.url ?: return
        when {
            !reopen -> waitForTap(tab, before?.name)
            // Tabs in the background open their page when they're next shown.
            tab.id != selectedId -> tab.pendingLoad = true
            else -> whenReady { load(tab, url, stays = true) }
        }
    }

    /** The page would see the real address now, so it opens only when the person asks. */
    private fun waitForTap(tab: BrowserTab, before: String?) {
        tab.pendingLoad = false
        tab.waitsForTap = true
        tab.loadError = "This tab went through ${before ?: "another profile"}, which it no longer uses. Try again to open the page directly, with your own address."
    }

    /**
     * Turns WebRTC off in tabs that go through a proxy, server or Tor, where
     * it could show a site the real address. A site rule that sends any site
     * there turns it off in every tab, since that site can be in a frame of
     * any page. Applies from the next page.
     * If this phone's WebView can't run the guard before a page's own
     * scripts, JavaScript is turned off in the tab instead (WebRTC needs it),
     * so the real address can never leak; the tab says why.
     */
    @SuppressLint("RequiresFeature", "SetJavaScriptEnabled")
    private fun updateWebRtcGuard(tab: BrowserTab) {
        tab.route = routeOf(tab)
        tab.routeBlocked = routeUnavailable(tab)
        val wanted = mayUseProxy(tab)
        val current = tab.webRtcGuard
        if (wanted && current == null) {
            tab.webRtcGuard = if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) runCatching {
                WebViewCompat.addDocumentStartJavaScript(tab.webView, WEBRTC_GUARD + HLS_GUARD, setOf("*"))
            }.getOrNull() else null
        } else if (!wanted && current != null) {
            current.remove()
            tab.webRtcGuard = null
        }
        val unprotected = wanted && tab.webRtcGuard == null
        if (unprotected != tab.scriptsOffForLeak) {
            tab.scriptsOffForLeak = unprotected
            tab.webView.settings.javaScriptEnabled = !unprotected
        }
    }

    @SuppressLint("RequiresFeature")
    private fun removeUnusedCountryProfiles() {
        if (!privateTabsIsolated) return
        val known = network.profiles.profiles.map { "$COUNTRY_PREFIX${it.id}" }.toSet() +
            network.profiles.groups.map { it.webViewProfile }
        runCatching {
            ProfileStore.getInstance().allProfileNames
                .filter { it.startsWith(COUNTRY_PREFIX) || it.startsWith(GROUP_PREFIX) }
                .filter { name ->
                    val (own, rule) = name.substringBefore(BrowserTab.RULE_INFIX) to name.substringAfter(BrowserTab.RULE_INFIX, "")
                    // Tor's cookies stay while it's off: its tabs do too.
                    val tor = own.removePrefix(COUNTRY_PREFIX).let { it == CountryProfile.TOR_ID || CountryProfile.torCountry(it) != null }
                    own !in known && !tor || rule.isNotEmpty() && network.profiles.profile(rule) == null
                }
                .forEach(::deleteProfile)
        }
    }

    @SuppressLint("RequiresFeature")
    private fun cookieManagerFor(profile: String?): CookieManager =
        if (profile != null) ProfileStore.getInstance().getOrCreateProfile(profile).cookieManager
        else CookieManager.getInstance()

    private fun attachClients(tab: BrowserTab) {
        tab.webView.webViewClient = Client(tab)
        tab.webView.webChromeClient = ChromeClient(tab)
        tab.webView.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
            if (!url.startsWith("https://") && !url.startsWith("http://")) {
                host?.toast("This kind of download isn't supported yet.")
                return@setDownloadListener
            }
            val cookie = runCatching { cookieManagerFor(tab.profileName).getCookie(url) }.getOrNull()
            downloads.start(
                url, userAgent, contentDisposition, mimeType, cookie, tab.url,
                network.proxyUser(tab.countryId, tab.groupId, tab.ruleId),
            )
            // A site rule opened a new WebView for what turned out to be a file: show the page again.
            if (tab.crossings.isNotEmpty() && tab.webView.copyBackForwardList().size == 0) goBack(tab)
            host?.toast("Downloading ${android.webkit.URLUtil.guessFileName(url, contentDisposition, mimeType)}")
        }
    }

    /** Whether pages in this tab, or on [sites] in it, go through a proxy, server or Tor. */
    private fun mayUseProxy(tab: BrowserTab, sites: List<String>? = null) =
        network.mayUseProxy(tab.countryId, tab.groupId, sites, tab.ruleId)

    /**
     * True when this phone's WebView can't be pointed at the network engine
     * but the tab should go through a proxy, server, Tor or private DNS.
     * Such a tab loads nothing, so it never goes out directly.
     */
    private fun routeUnavailable(tab: BrowserTab): Boolean =
        !network.engine.proxySupported &&
            (mayUseProxy(tab) || network.profiles.dnsMode != app.privacybrowser.network.DnsMode.System)

    /**
     * Puts the privacy page scripts in place (cookie pop-ups, fingerprint,
     * video ads) while the site's Shields are up, and takes them away for
     * sites where they're down. Takes effect from the next page.
     */
    @SuppressLint("RequiresFeature")
    private fun updatePageScripts(tab: BrowserTab, host: String?, force: Boolean = false) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return
        val up = host == null || settings.shieldsUp(host, tab.isPrivate)
        if (!force && tab.pageScriptsShieldsUp == up) return
        tab.pageScripts.forEach { runCatching { it.remove() } }
        tab.pageScripts.clear()
        if (up) {
            fun add(source: String?, origins: Set<String>) {
                source ?: return
                runCatching { WebViewCompat.addDocumentStartJavaScript(tab.webView, source, origins) }
                    .getOrNull()?.let(tab.pageScripts::add)
            }
            // A remote switch can turn a script off for everyone if it starts breaking sites.
            val on = lists.switches::isOn
            if (settings.rejectCookieBanners && on(RemoteSwitches.COOKIE_BANNERS)) add(cookieScript, setOf("*"))
            if (settings.fingerprintProtection && on(RemoteSwitches.FINGERPRINT)) add(fingerprintScript, setOf("*"))
            if (settings.blockVideoAds && on(RemoteSwitches.VIDEO_ADS)) add(videoAdsScript, setOf("*"))
            if (settings.blockVideoAds && settings.strongerVideoAds && on(RemoteSwitches.YOUTUBE)) add(youTubeScript, setOf("https://*.youtube.com", "https://youtube.com", "https://*.youtube-nocookie.com"))
        }
        tab.pageScriptsShieldsUp = up
    }

    /** Call after a page-script setting or a remote switch changes. */
    fun applyPageScriptSettings() {
        (tabs + privateTabs).forEach { updatePageScripts(it, it.host, force = true) }
    }

    private fun refuseLoad(tab: BrowserTab) {
        tab.loadError = "This phone's Android System WebView is too old to send pages through your country, Tor, site rule or private DNS settings, so nothing was opened. Update Android System WebView from Google Play, or go back to Direct without site rules."
    }

    private fun destroy(webView: WebView, isPrivate: Boolean) {
        webView.stopLoading()
        if (isPrivate) {
            webView.clearCache(true)
            webView.clearHistory()
            webView.clearFormData()
        }
        (webView.parent as? android.view.ViewGroup)?.removeView(webView)
        webView.destroy()
    }

    /**
     * Android stopped the page's renderer: swap in a new WebView and reload,
     * but not again and again for a page that always stops it.
     */
    private fun replaceWebView(tab: BrowserTab) {
        destroy(renewWebView(tab), isPrivate = false)
        tab.isLoading = false
        // A sleeping or restored tab opens its page when it's next shown.
        if (tab.sleepingState != null || tab.pendingLoad || tab.waitsForTap) return
        val url = tab.url ?: return
        // Tabs share a renderer, so another tab's page may have stopped it.
        if (tab.id != selectedId) {
            tab.pendingLoad = true
            return
        }
        val now = System.currentTimeMillis()
        val again = now - tab.lastCrash < CRASH_AGAIN_MS
        tab.lastCrash = now
        if (again) tab.loadError = "This page stopped working twice, so One Browser stopped reloading it." else load(tab, url, stays = true)
    }

    /**
     * Deletes a WebView profile. Android refuses for one that was used since
     * the app started, so then its cookies and site data are cleared, and a
     * private one is deleted at the next launch.
     */
    @SuppressLint("RequiresFeature")
    private fun deleteProfile(name: String) {
        runCatching {
            val store = ProfileStore.getInstance()
            runCatching { store.deleteProfile(name) }.onFailure {
                store.getProfile(name)?.let {
                    it.cookieManager.removeAllCookies(null)
                    it.webStorage.deleteAllData()
                }
            }
        }
    }

    /** Deletes a private tab's or group's WebView profile, and those it used by site rules. */
    @SuppressLint("RequiresFeature")
    private fun deleteProfiles(name: String) {
        runCatching {
            ProfileStore.getInstance().allProfileNames
                .filter { it.startsWith(name + BrowserTab.RULE_INFIX) }
                .forEach(::deleteProfile)
        }
        deleteProfile(name)
    }

    @SuppressLint("RequiresFeature")
    private fun removeLeftoverPrivateProfiles() {
        if (!privateTabsIsolated) return
        runCatching {
            ProfileStore.getInstance().allProfileNames
                .filter { it.startsWith(PRIVATE_PREFIX) || it.startsWith(OLD_PRIVATE_PREFIX) }
                .forEach(::deleteProfile)
        }
    }

    private fun openExternal(tab: BrowserTab, uri: Uri) {
        val intent = if (uri.scheme == "intent") {
            runCatching { Intent.parseUri(uri.toString(), Intent.URI_INTENT_SCHEME) }.getOrNull()?.apply {
                // Only let the link open an app, never a specific hidden component.
                component = null
                selector = null
                // Flags in the link could hand another app access to files.
                flags = 0
            }
        } else {
            Intent(Intent.ACTION_VIEW, uri)
        } ?: return
        if (intent.data?.scheme?.lowercase() in NEVER_EXTERNAL) return
        // A web page wrapped as an app link stays in this tab: another browser
        // wouldn't use this tab's country, Tor or private cookies.
        val web = intent.data?.takeIf { it.scheme == "https" || it.scheme == "http" }
        if (web != null && (intent.`package` == null || mayUseProxy(tab, listOfNotNull(web.host)))) {
            // A script can open such an address too, so the tab stays on its rule's profile.
            return load(tab, web.toString(), stays = true)
        }
        intent.addCategory(Intent.CATEGORY_BROWSABLE)
        if (tab.isPrivate || mayUseProxy(tab)) askToOpenApp(tab, intent) else openApp(tab, intent)
    }

    /**
     * Private tabs, and tabs that can go through a proxy, server or Tor, ask
     * before another app opens, since that app makes its own connections. A
     * page can't pile up questions: there is one at a time, for the tab on
     * screen only, and a no counts until the person reloads.
     */
    private fun askToOpenApp(tab: BrowserTab, intent: Intent) {
        // A window without a page of its own asks for the page that opened it.
        val site = (tab.pageHost ?: tab.openerHost)?.let(Site::normalized) ?: "This page"
        if (tab.id != selectedId || tab.appQuestion != null || site in tab.appsRefused) return
        tab.appQuestion = AppQuestion(site, AppQuestion.linkKind(intent.data?.scheme), intent)
    }

    fun answerAppQuestion(tab: BrowserTab, open: Boolean) {
        val question = tab.appQuestion ?: return
        tab.appQuestion = null
        if (open) openApp(tab, question.intent) else tab.appsRefused.add(question.site)
    }

    private fun openApp(tab: BrowserTab, intent: Intent) {
        // No app for it, or the link asked for something Android refuses.
        val opened = try {
            context.startActivity(intent)
            true
        } catch (_: RuntimeException) {
            false
        }
        val fallback = intent.getStringExtra("browser_fallback_url")
        if (!opened && fallback != null && (fallback.startsWith("https://") || fallback.startsWith("http://"))) {
            load(tab, fallback, stays = true)
        }
    }

    /** Blocks ads that a site's service worker loads too, since those requests don't go to [Client]. */
    @SuppressLint("RequiresFeature")
    private fun watchServiceWorkers(profile: String?) {
        runCatching {
            val workers = if (profile == null) ServiceWorkerController.getInstance()
            else ProfileStore.getInstance().getOrCreateProfile(profile).serviceWorkerController
            workers.setServiceWorkerClient(WorkerClient(this, profile))
        }
    }

    /** WebView keeps this for as long as the app runs, so it must not keep a closed screen. */
    private class WorkerClient(manager: TabManager, private val profile: String?) : ServiceWorkerClient() {
        private val manager = WeakReference(manager)

        override fun shouldInterceptRequest(request: WebResourceRequest): WebResourceResponse? =
            manager.get()?.checkWorkerRequest(profile, request)
    }

    /**
     * A service worker's request comes without a tab. It belongs to the open
     * tab with the same cookies that shows the worker's site, or, for a
     * worker in a frame, to one of the others. Runs on the network thread.
     */
    private fun checkWorkerRequest(profile: String?, request: WebResourceRequest): WebResourceResponse? {
        val open = (tabs.toList() + privateTabs.toList()).filter { it.profileName == profile }
        if (open.any { it.routeBlocked }) return emptyResponse()
        val host = request.url.host ?: return null
        val headers = request.requestHeaders.orEmpty()
        val from = headers.entries.firstOrNull { it.key.equals("Referer", ignoreCase = true) }
            ?: headers.entries.firstOrNull { it.key.equals("Origin", ignoreCase = true) }
        val workerHost = from?.let { Uri.parse(it.value).host }
        val showing = open.filter { tab -> workerHost != null && tab.pageHost?.let(Site::base) == Site.base(workerHost) }
        val tab = showing.firstOrNull { it.id == selectedId } ?: showing.firstOrNull() ?: open.singleOrNull()
        val page = tab?.pageHost ?: workerHost ?: return null
        // When it isn't clear whose request it is, Shields down in any of the tabs lets it through.
        val shieldsUp = settings.shieldsUpNow(page, tab?.isPrivate == true) && showing.ifEmpty { open }
            .all { other -> other.pageHost?.let { settings.shieldsUpNow(it, other.isPrivate) } != false }
        if (!settings.blockTrackersNow || !shieldsUp) return null
        val url = request.url.toString()
        // A worker passes on the page itself, and blocking that would leave the
        // tab blank. The Referer can be the page before, so it doesn't tell.
        if (RequestType.infer(url, headers, isMainFrame = false) == RequestType.SUBDOCUMENT) return null
        if (!blocker.shouldBlock(url, host, headers, tab?.pageUrl, page)) return null
        countBlocked(tab, host)
        return emptyResponse()
    }

    /** Counts a blocked request, for its tab if that's known. Safe to call from any thread. */
    private fun countBlocked(tab: BrowserTab?, host: String) {
        main.post {
            settings.addBlocked(1)
            tab ?: return@post
            tab.blockedCount += 1
            tab.blockedHosts[host.lowercase()] = (tab.blockedHosts[host.lowercase()] ?: 0) + 1
        }
    }

    private fun emptyResponse() = WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))

    /** Whether the last tap was on a link, and on one to [target] if given. For a link on a picture Android doesn't say where it goes. */
    private fun onLink(view: WebView, target: Uri? = null): Boolean = view.hitTestResult.let {
        it.type == WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE ||
            it.type == WebView.HitTestResult.SRC_ANCHOR_TYPE && (target == null || it.extra == target.toString())
    }

    private inner class Client(private val tab: BrowserTab) : WebViewClient() {
        private var proxySignIns = 0

        /** The network engine asks each tab to sign in, so it knows which country to use. */
        override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String, realm: String) {
            // Only the engine gets the token. WebView gives its address with or without the port.
            val isEngine = host == "127.0.0.1" || host == "127.0.0.1:${network.engine.port}"
            if (!isEngine || realm != NetworkEngine.REALM) {
                super.onReceivedHttpAuthRequest(view, handler, host, realm)
                return
            }
            // A wrong answer would make the engine ask forever.
            if (proxySignIns++ > 20) {
                handler.cancel()
                return
            }
            handler.proceed(network.proxyUser(tab.countryId, tab.groupId, tab.ruleId), network.engine.token)
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            // Also stops a page that was already open, Back, and a sleeping page that wakes.
            if (tab.routeBlocked || tab.held) return emptyResponse()
            if (request.isForMainFrame) {
                tab.openingUrl = request.url.toString()
                return checkPopup(request) ?: checkRule(view, request)
            }
            val host = request.url.host ?: return null
            // In a new tab the page can ask for its first ads before onPageStarted says which page it is.
            val pageUrl = tab.pageUrl ?: tab.openingUrl
            val page = tab.pageHost ?: tab.openingUrl?.let { Uri.parse(it).host } ?: return null
            if (!settings.blockTrackersNow || !settings.shieldsUpNow(page, tab.isPrivate)) return null
            val url = request.url.toString()
            if (!blocker.shouldBlock(url, host, request.requestHeaders.orEmpty(), pageUrl, page)) return null
            countBlocked(tab, host)
            return emptyResponse()
        }

        /**
         * The last check before a page goes out: stops one whose site rule
         * asks for another profile, and opens it there. Most were moved
         * before (shouldOverrideUrlLoading); a form that is sent, a pop-up's
         * first page and Back only come by here. A sent form is lost then.
         */
        private fun checkRule(view: WebView, request: WebResourceRequest): WebResourceResponse? =
            if (moveForRule(view, request.url.toString())) emptyResponse() else null

        /** Opens [url] in another WebView if its site rule asks for one; false if this one is right. */
        private fun moveForRule(view: WebView, url: String): Boolean {
            val rule = ruleAfter(tab, Uri.parse(url).host, stays = true)
            if (rule == tab.ruleId) return false
            val page = tab.pageUrl?.takeIf { it != url && (it.startsWith("https://") || it.startsWith("http://")) }
            main.post {
                if (view !== tab.webView || tabFor(view) == null) return@post
                cross(tab, rule, page?.let { Crossing(it, tab.ruleId, state = null) })
                load(tab, url, stays = true)
            }
            return true
        }

        /** The first page a pop-up opens: PopupPolicy says whether it may. */
        private fun checkPopup(request: WebResourceRequest): WebResourceResponse? {
            val openerHost = tab.openerHost ?: return null
            if (tab.popupChecked) return null
            tab.popupChecked = true
            val host = request.url.host ?: return null
            if (!settings.blockTrackersNow || !settings.shieldsUpNow(openerHost, tab.isPrivate)) return null
            val url = request.url.toString()
            val decision = PopupPolicy.decide(
                host = host,
                openerHost = openerHost,
                listed = blocker.shouldBlockPopup(url, host, tab.openerUrl, openerHost),
                popupsBlocked = settings.popupsBlocked(openerHost, tab.isPrivate),
                onLink = !tab.openedWithoutLink,
                userGesture = tab.openedByGesture,
            )
            if (decision == PopupPolicy.Decision.Allow) return null
            tab.held = true
            // Not view.post: that waits until the pop-up is on screen.
            main.post { stopPopup(tab, offer = if (decision == PopupPolicy.Decision.Offer) url else null) }
            return emptyResponse()
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val uri = request.url
            val scheme = uri.scheme?.lowercase() ?: return true
            if (tab.held) return true
            if (scheme != "http" && scheme != "https") {
                if (scheme == "about" || scheme == "data" || scheme == "blob") return false
                // Apps open only when the person tapped a link, never by themselves.
                if (request.hasGesture()) openExternal(tab, uri)
                return true
            }
            if (!request.isForMainFrame) return false
            if (routeUnavailable(tab)) {
                refuseLoad(tab)
                return true
            }
            if (dangerous(tab, uri.toString())) return true
            // A pop-up stays, because it can talk to the page that opened it.
            // A gesture alone isn't the person leaving: a script has one too
            // for a while after any tap, as a sign-in or payment button does.
            val stays = tab.openerId != null || request.isRedirect || !request.hasGesture() || !onLink(view, uri) ||
                uri.host?.let(Site::base) == tab.pageHost?.let(Site::base)
            if (ruleAfter(tab, uri.host, stays) != tab.ruleId) {
                // Not now: this WebView is still in use, and it goes away.
                main.post { if (view === tab.webView && tabFor(view) != null) load(tab, uri.toString(), stays) }
                return true
            }
            updatePageScripts(tab, uri.host)
            val replacement = rewrite(tab, uri.toString())
            val target = replacement ?: uri.toString()
            // Desktop mode changes the user agent, which only applies to a new load.
            if (!applyDesktop(tab, Uri.parse(target).host) && replacement == null) return false
            view.loadUrl(target)
            return true
        }

        override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
            // A sent form that the server sends on to a site with a rule comes by nowhere else.
            if (!tab.held && view === tab.webView && (url.startsWith("https://") || url.startsWith("http://")) &&
                moveForRule(view, url)
            ) view.stopLoading()
            // Its page is gone, so the pop-up can't report back to it any more.
            discardBlockedPopup(tab)
            tab.appQuestion = null
            tab.isReader = tab.readerPending
            tab.readerPending = false
            tab.url = url
            // What a new tab has counted by now belongs to this page.
            val firstPage = tab.pageHost == null
            tab.pageHost = Uri.parse(url).host
            tab.pageUrl = url
            view.settings.javaScriptCanOpenWindowsAutomatically = !settings.popupsBlocked(tab.pageHost, tab.isPrivate)
            tab.isLoading = true
            tab.loadError = null
            if (!firstPage) {
                tab.blockedCount = 0
                tab.blockedHosts.clear()
            }
            tab.updateNavigation()
        }

        override fun onPageCommitVisible(view: WebView, url: String) {
            if (elementHidingAtStart) return
            val css = styleSheetFor(url, tab.isPrivate)
            if (css.isNotEmpty()) view.evaluateJavascript(CosmeticFilter.injectionScript(css), null)
        }

        override fun onPageFinished(view: WebView, url: String) {
            if (!tab.isPrivate && !tab.isReader && !tab.held && view === tab.webView) library.recordVisit(url, view.title.orEmpty())
            if (tab.forgetHeldPage && url != "about:blank") {
                // Back would go to the empty page the pop-up had while it was stopped.
                tab.forgetHeldPage = false
                view.clearHistory()
            }
            tab.isLoading = false
            tab.upgradedHost = null
            tab.finishedLoads += 1
            tab.updateNavigation()
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
            tab.url = url
            tab.pageHost = Uri.parse(url).host
            tab.pageUrl = url
            tab.updateNavigation()
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (!request.isForMainFrame) return
            if (fellBackToHttp(request.url)) return
            tab.loadError = if (!network.profiles.torEnabled && routeOf(tab).kind == ProfileKind.Tor) {
                "This tab uses Tor, and Tor is off, so nothing was opened. Turn Tor on in Settings, or choose another country for the tab."
            } else {
                error.description?.toString() ?: "The page couldn't be opened."
            }
        }

        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
            handler.cancel()
            val uri = Uri.parse(error.url)
            if (fellBackToHttp(uri)) return
            if (uri.host == tab.pageHost) {
                tab.loadError = "This site's security certificate isn't valid, so One Browser stopped loading it."
            }
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            if (view !== tab.webView) return true
            if (tabFor(view) != null) replaceWebView(tab) else discardBlockedPopup(view)
            return true
        }

        private fun fellBackToHttp(uri: Uri): Boolean {
            val host = uri.host?.lowercase() ?: return false
            if (tab.upgradedHost != host) return false
            tab.upgradedHost = null
            tab.insecureFallback = uri.buildUpon().scheme("http").build().toString()
            tab.isLoading = false
            return true
        }
    }

    private inner class ChromeClient(private val tab: BrowserTab) : WebChromeClient() {
        override fun onProgressChanged(view: WebView, newProgress: Int) {
            tab.progress = newProgress
        }

        override fun onReceivedTitle(view: WebView, title: String?) {
            tab.title = title.orEmpty()
        }

        override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message): Boolean {
            // Pop-ups a page opens without a tap are blocked when the setting is on.
            if (settings.popupsBlocked(tab.pageHost, tab.isPrivate) && !isUserGesture) return false
            if (routeUnavailable(tab)) return false
            val transport = resultMsg.obj as? WebView.WebViewTransport ?: return false
            val onLink = onLink(view)
            // A tab opened from a group joins the group.
            val newTab = newTab(
                isPrivate = tab.isPrivate, sharedProfile = tab.baseProfileName, countryId = tab.countryId,
                groupId = tab.groupId, ruleId = tab.ruleId,
            )
            newTab.openerId = tab.id
            newTab.openerUrl = tab.pageUrl
            newTab.openerHost = tab.pageHost
            newTab.openedWithoutLink = !onLink
            newTab.openedByGesture = isUserGesture
            newTab.appsRefused = tab.appsRefused
            transport.webView = newTab.webView
            resultMsg.sendToTarget()
            return true
        }

        override fun onCloseWindow(window: WebView) {
            tabFor(window)?.let(::close) ?: discardBlockedPopup(window)
        }

        override fun onShowFileChooser(
            webView: WebView,
            filePathCallback: ValueCallback<Array<Uri>?>,
            fileChooserParams: FileChooserParams,
        ): Boolean = host?.chooseFiles(fileChooserParams, filePathCallback) ?: false

        override fun onShowCustomView(view: View, callback: CustomViewCallback) {
            val host = host ?: return callback.onCustomViewHidden()
            host.showFullScreen(view) { callback.onCustomViewHidden() }
        }

        override fun onHideCustomView() {
            host?.hideFullScreen()
        }

        /**
         * Camera and microphone: the person is asked, naming the site. Tabs
         * that go through a proxy or Tor say no, since calls there would need
         * WebRTC, which is off (updateWebRtcGuard).
         */
        override fun onPermissionRequest(request: PermissionRequest) {
            val wanted = request.resources.filter {
                it == PermissionRequest.RESOURCE_VIDEO_CAPTURE || it == PermissionRequest.RESOURCE_AUDIO_CAPTURE
            }
            val host = host
            if (wanted.isEmpty() || host == null || mayUseProxy(tab)) {
                request.deny()
                return
            }
            val camera = PermissionRequest.RESOURCE_VIDEO_CAPTURE in wanted
            val mic = PermissionRequest.RESOURCE_AUDIO_CAPTURE in wanted
            val what = when {
                camera && mic -> "your camera and microphone"
                camera -> "your camera"
                else -> "your microphone"
            }
            val androidPermissions = buildList {
                if (camera) add(Manifest.permission.CAMERA)
                if (mic) add(Manifest.permission.RECORD_AUDIO)
            }
            host.askSitePermission(Site.normalized(request.origin.host ?: "this site"), what, androidPermissions) { allowed ->
                if (allowed) request.grant(wanted.toTypedArray()) else request.deny()
            }
        }

        /**
         * Location: asked each time, never remembered. Tabs, and sites with a
         * rule, that go through a proxy or Tor say no, so a site can't learn
         * where you really are.
         */
        override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) {
            val host = host
            if (host == null || mayUseProxy(tab, listOfNotNull(Uri.parse(origin).host, tab.pageHost))) {
                callback.invoke(origin, false, false)
                return
            }
            val site = Site.normalized(Uri.parse(origin).host ?: origin)
            host.askSitePermission(
                site, "your location",
                listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
            ) { allowed -> callback.invoke(origin, allowed, false) }
        }
    }

    // endregion

    private companion object {
        const val PRIVATE_PREFIX = "private-"
        /** What private profiles were called before; cleaned up at launch too. */
        const val OLD_PRIVATE_PREFIX = "coral-private-"
        const val COUNTRY_PREFIX = BrowserTab.COUNTRY_PREFIX
        const val MAX_CROSSINGS = 10
        const val K_SESSION = "session"
        const val SLEEP_AFTER_MS = 30 * 60 * 1000L
        const val CRASH_AGAIN_MS = 5 * 60 * 1000L
        /** Links to these never open another app: files and data of this app, or a script. */
        val NEVER_EXTERNAL = setOf("file", "content", "javascript", "data")
        const val GROUP_PREFIX = "group-"
        const val HIDING_BRIDGE = "oneBrowserHiding"

        /**
         * Says no when a page asks if Android can play HLS streams, so sites
         * with their own player use that, through the proxy. The stream itself
         * is stopped by NetworkEngine.guardVideoPlayer.
         */
        const val HLS_GUARD = """
(() => {
  const media = HTMLMediaElement.prototype, ask = media.canPlayType;
  media.canPlayType = function canPlayType(type) { return /mpegurl/i.test(type) ? '' : Reflect.apply(ask, this, arguments); };
})();"""

        /** Hides WebRTC from pages, so it can't reveal the real address around the proxy. */
        const val WEBRTC_GUARD = """(() => {
  const names = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection', 'RTCDataChannel',
                 'RTCRtpSender', 'RTCRtpReceiver', 'RTCRtpTransceiver', 'RTCIceCandidate',
                 'RTCIceTransport', 'RTCDtlsTransport', 'RTCSctpTransport', 'RTCSessionDescription', 'WebTransport'];
  // False in the iPhone, iPad and Mac app's tabs with a proxy or Tor.
  const passkeys = true;
  if (!passkeys) names.push('PublicKeyCredential');
  // Kept from the start, because the page can replace them later.
  const { apply, defineProperty, getOwnPropertyDescriptor } = Reflect;
  const { has, add } = WeakSet.prototype;
  const listen = EventTarget.prototype.addEventListener;
  const windowOf = getOwnPropertyDescriptor(Document.prototype, 'defaultView').get;
  const guarded = new WeakSet();
  const foreign = new WeakSet();
  const insertions = [
    ['Node', ['appendChild', 'insertBefore', 'replaceChild']],
    ['Element', ['append', 'prepend', 'after', 'before', 'replaceWith', 'replaceChildren', 'moveBefore',
                 'insertAdjacentElement', 'insertAdjacentHTML', 'setHTML', 'setHTMLUnsafe']],
    ['CharacterData', ['after', 'before', 'replaceWith']],
    ['DocumentType', ['after', 'before', 'replaceWith']],
    ['DocumentFragment', ['append', 'prepend', 'replaceChildren', 'moveBefore']],
    ['ShadowRoot', ['setHTML', 'setHTMLUnsafe']],
    ['Document', ['append', 'prepend', 'replaceChildren', 'moveBefore', 'execCommand']],
    ['Range', ['insertNode', 'surroundContents']],
  ];
  // Guards a window's frames, and theirs. By number, which a page can't fake.
  // Another site's frame is out of the page's reach. Asking is slow, so that's
  // only asked again when a page has loaded somewhere.
  const guardFrames = (w, again) => {
    for (let i = 0; ; i++) {
      const f = w[i];
      if (!f) return;
      if (!again && apply(has, foreign, [f])) continue;
      try { guard(f); guardFrames(f, again); } catch (e) { apply(add, foreign, [f]); }
    }
  };
  const guardAll = (w, again) => {
    try { guardFrames(window, again); if (w !== window) guardFrames(w, again); } catch (e) {}
  };
  // An empty frame's load event runs while it's being added; be first.
  const onLoad = function () { guardAll(apply(windowOf, this, []), true); };
  const watch = (doc) => { try { apply(listen, doc, ['load', onLoad, true]); } catch (e) {} };
  // Takes WebRTC out of a window. A page can make an empty frame and use its
  // window before any script runs there, or borrow its functions, so every
  // way to reach or add a frame is watched in that window too.
  const guard = (w) => {
    const doc = w && w.document;
    if (!doc || apply(has, guarded, [doc])) return;
    apply(add, guarded, [doc]);
    for (let i = 0; i < names.length; i++) {
      try { defineProperty(w, names[i], { __proto__: null, value: undefined, writable: false, configurable: false }); } catch (e) {}
    }
    if (!passkeys) {
      try { defineProperty(w.Navigator.prototype, 'credentials', { __proto__: null, value: undefined, writable: false, configurable: false }); } catch (e) {}
    }
    const clean = () => guardAll(w, false);
    const getter = (type, prop, toWindow) => {
      try {
        const proto = w[type].prototype;
        const desc = getOwnPropertyDescriptor(proto, prop);
        defineProperty(proto, prop, {
          __proto__: null, configurable: false, enumerable: desc.enumerable,
          get() { const v = apply(desc.get, this, []); try { guard(toWindow(v)); } catch (e) {} return v; }
        });
      } catch (e) {}
    };
    const holders = ['HTMLIFrameElement', 'HTMLFrameElement', 'HTMLObjectElement'];
    for (let i = 0; i < holders.length; i++) {
      getter(holders[i], 'contentWindow', (v) => v);
      getter(holders[i], 'contentDocument', (v) => v && apply(windowOf, v, []));
    }
    // The same for the empty window that window.open hands back.
    const open = w.open;
    w.open = function (...args) { const v = apply(open, this, args); try { guard(v); } catch (e) {} return v; };
    const wrap = (type, name, after) => {
      const proto = w[type] && w[type].prototype;
      const original = proto && proto[name];
      if (typeof original !== 'function') return;
      proto[name] = function (...args) {
        let v;
        try { v = apply(original, this, args); } finally { after(this, v); }
        return v;
      };
    };
    for (let i = 0; i < insertions.length; i++) {
      for (let j = 0; j < insertions[i][1].length; j++) wrap(insertions[i][0], insertions[i][1][j], clean);
    }
    // These can start the document again, which drops its listeners, and
    // document.open can open a window too.
    const restarted = (d, v) => { watch(d); clean(); try { if (v !== d) guard(v); } catch (e) {} };
    const writers = ['open', 'write', 'writeln'];
    for (let i = 0; i < writers.length; i++) wrap('Document', writers[i], restarted);
    const setter = (type, prop) => {
      try {
        const proto = w[type].prototype;
        const desc = getOwnPropertyDescriptor(proto, prop);
        defineProperty(proto, prop, {
          __proto__: null, configurable: false, enumerable: desc.enumerable, get: desc.get,
          set(v) { try { apply(desc.set, this, [v]); } finally { clean(); } }
        });
      } catch (e) {}
    };
    setter('Element', 'innerHTML');
    setter('Element', 'outerHTML');
    setter('ShadowRoot', 'innerHTML');
    try { new w.MutationObserver(clean).observe(doc, { __proto__: null, childList: true, subtree: true }); } catch (e) {}
    watch(doc);
  };
  guard(window);
})();"""

        /** Runs as each page starts, in the top frame only. */
        val HIDING_SCRIPT = """
            (function () {
              if (window.top !== window) return;
              var bridge = window.$HIDING_BRIDGE;
              if (!bridge) return;
              bridge.onmessage = function (event) {
                if (!event.data || document.getElementById('ob-hide')) return;
                var style = document.createElement('style');
                style.id = 'ob-hide';
                style.textContent = event.data;
                (document.head || document.documentElement).appendChild(style);
              };
              bridge.postMessage(location.href);
            })();
        """.trimIndent()
    }
}
