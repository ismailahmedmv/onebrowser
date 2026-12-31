package app.privacybrowser.browser

import android.content.Intent
import android.net.Uri
import android.webkit.WebView
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import app.privacybrowser.blocking.Site

/** A stopped pop-up, kept aside with its window so its page can still talk to the one that opened it. */
class BlockedPopup(val url: String, val tab: BrowserTab)

/** Another app that a page wants to open, until the person answers. [kind] is the link in words, like "an email link". */
class AppQuestion(val site: String, val kind: String, internal val intent: Intent) {
    companion object {
        /** A link's scheme in words. A page can put any text there, so only a real scheme is shown. */
        fun linkKind(scheme: String?): String = when (val name = scheme?.lowercase()) {
            "tel" -> "a phone link"
            "mailto" -> "an email link"
            "sms", "smsto", "mms", "mmsto" -> "a text message link"
            "geo" -> "a map link"
            "market" -> "an app store link"
            "http", "https" -> "a web link"
            else -> if (name != null && Regex("[a-z][a-z0-9+.-]{0,30}").matches(name)) "a “$name:” link" else "a link"
        }
    }
}

/**
 * A page the tab left when a site rule took it to another WebView, for Back.
 * [state] is the old WebView's history, or null to open [url] afresh.
 */
internal class Crossing(val url: String, val ruleId: String?, val state: android.os.Bundle?)

/** One tab: its WebView and what the interface shows about it. */
class BrowserTab(
    val id: Long,
    val isPrivate: Boolean,
    /** The WebView profile that keeps this tab's data apart, if the device supports it, while no site rule moves the tab. */
    baseProfileName: String?,
    webView: WebView,
    /** The country profile this tab goes out through, or null for the default one. */
    countryId: String? = null,
    /** The tab group whose cookies and logins this tab shares, if any. */
    val groupId: String? = null,
    ruleId: String? = null,
) {
    /** [profileName] without a site rule. Changes with the country. */
    var baseProfileName: String? = baseProfileName
        internal set
    /** The country profile a site rule put this tab on, or null (AppNetwork.ruleAfter). Read by the network thread too. */
    var ruleId by mutableStateOf(ruleId)
        internal set
    /** The WebView profile that holds this tab's cookies and storage now. */
    val profileName: String? get() = profileNameFor(baseProfileName, isPrivate, groupId, ruleId)
    /** Where Back goes when this WebView has no page before this one. */
    internal val crossings = ArrayDeque<Crossing>()
    var countryId by mutableStateOf(countryId)
    /** null follows the per-site setting; true or false is this tab's own choice. */
    var desktopChoice by mutableStateOf<Boolean?>(null)
    var showsDesktop by mutableStateOf(false)
    /** The WebRTC guard script, while this tab goes through a proxy. */
    internal var webRtcGuard: androidx.webkit.ScriptHandler? = null
    /** The profile this tab's page was opened through. */
    internal var route: app.privacybrowser.network.CountryProfile? = null
    /** True when this tab must not load anything (TabManager.routeUnavailable); read by the network thread. */
    @Volatile internal var routeBlocked = false
    /**
     * True when this tab goes through a proxy but the WebView can't run the
     * WebRTC guard, so JavaScript is off to keep the real address hidden.
     */
    var scriptsOffForLeak by mutableStateOf(false)
        internal set

    /** Replaced if Android stops the page's renderer. */
    var webView by mutableStateOf(webView)

    var title by mutableStateOf("")
    var url by mutableStateOf<String?>(null)
    var progress by mutableIntStateOf(0)
    var isLoading by mutableStateOf(false)
    var canGoBack by mutableStateOf(false)
    var canGoForward by mutableStateOf(false)
    /** Trackers and ads blocked on the page that is open now. */
    var blockedCount by mutableIntStateOf(0)
    /** What was blocked on the open page, by host, for the privacy report. */
    val blockedHosts = androidx.compose.runtime.mutableStateMapOf<String, Int>()
    /** Goes up each time a page finishes, so the interface can react. */
    var finishedLoads by mutableIntStateOf(0)
    var loadError by mutableStateOf<String?>(null)
    /** Set when HTTPS Only couldn't reach a site securely; holds the http address. */
    var insecureFallback by mutableStateOf<String?>(null)
    var preview by mutableStateOf<ImageBitmap?>(null)
    /** The privacy page scripts in this WebView, and the Shields state they're for. */
    internal val pageScripts = mutableListOf<androidx.webkit.ScriptHandler>()
    internal var pageScriptsShieldsUp: Boolean? = null
    /** The page shows as Reader View now. */
    var isReader by mutableStateOf(false)
        internal set
    internal var readerPending = false
    /** Find on Page: the text looked for (null when the bar is closed), and matches. */
    var findText by mutableStateOf<String?>(null)
    var findCount by mutableIntStateOf(0)
    var findActive by mutableIntStateOf(0)
    /** A page on the phishing and malware list, not opened yet. */
    var dangerWarning by mutableStateOf<String?>(null)
    internal val dangerAllowed = mutableSetOf<String>()
    /** The page wants to open another app, and this tab asks first. */
    var appQuestion by mutableStateOf<AppQuestion?>(null)
        internal set
    /** Sites the person said no to, until they reload. Shared with the windows this tab's pages open. */
    internal var appsRefused = mutableSetOf<String>()
    /** When the tab was last on screen. */
    var lastActive = System.currentTimeMillis()
    /** The saved page of a sleeping tab; it wakes when shown. */
    internal var sleepingState: android.os.Bundle? = null
    /** A restored tab whose page loads when it's first shown. */
    var pendingLoad = false
    /** True while the page waits for a tap, because it would see the real address now (TabManager.waitForTap). */
    internal var waitsForTap = false

    /** Host and address of the page that is open, read by the network thread. */
    @Volatile var pageHost: String? = null
    @Volatile var pageUrl: String? = null
    /** The last page address this tab asked for. Until the first page starts, it's all the network thread has to go by. */
    @Volatile internal var openingUrl: String? = null

    /** For a tab a page opened (a pop-up): the tab that opened it. */
    var openerId: Long? = null
    /** The opener's page, read by the network thread to check the pop-up. */
    @Volatile var openerUrl: String? = null
    @Volatile var openerHost: String? = null
    /** True when the page opened this window without a tap on a link. */
    @Volatile var openedWithoutLink = false
    /** True when the person tapped something as the page opened this window. */
    @Volatile var openedByGesture = false
    /** Set once the pop-up's first address has been checked. */
    @Volatile var popupChecked = false
    /** A pop-up this tab's page opened that was stopped, offered in a snackbar. */
    var blockedPopup by mutableStateOf<BlockedPopup?>(null)
        internal set
    /** True in a pop-up that was stopped: it loads nothing until it's opened. Read by the network thread. */
    @Volatile internal var held = false
    /** True in a pop-up that was stopped and then opened, until its page has loaded. */
    internal var forgetHeldPage = false
    /** When Android last stopped this page's renderer. */
    internal var lastCrash = 0L
    var upgradedHost: String? = null
    val insecureHostsAllowed = mutableSetOf<String>()

    val host: String? get() = url?.let { Uri.parse(it).host }

    val isSecure: Boolean get() = url?.startsWith("https://") == true

    val displayAddress: String get() = host?.let(Site::normalized) ?: ""

    val displayTitle: String
        get() = title.ifBlank { host?.let(Site::normalized) ?: if (isPrivate) "Private tab" else "New tab" }

    fun updateNavigation() {
        canGoBack = webView.canGoBack() || crossings.isNotEmpty()
        canGoForward = webView.canGoForward()
    }

    companion object {
        const val COUNTRY_PREFIX = "country-"
        /** Between a private tab's or group's own WebView profile and the country a site rule took it to. */
        const val RULE_INFIX = "-rule-"

        /**
         * The WebView profile for a tab on a site rule: the country's own for
         * normal tabs, and one that belongs to the private tab or the group,
         * so those keep their cookies to themselves.
         */
        fun profileNameFor(base: String?, isPrivate: Boolean, groupId: String?, ruleId: String?): String? = when {
            ruleId == null -> base
            isPrivate || groupId != null -> "$base$RULE_INFIX$ruleId"
            else -> "$COUNTRY_PREFIX$ruleId"
        }
    }
}
