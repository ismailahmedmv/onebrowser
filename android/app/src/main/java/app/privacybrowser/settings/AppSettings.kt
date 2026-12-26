package app.privacybrowser.settings

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.privacybrowser.blocking.Site
import java.io.File
import kotlin.properties.ReadWriteProperty
import kotlin.reflect.KProperty

enum class SearchEngine(val key: String, val displayName: String, private val base: String) {
    DuckDuckGo("duckduckgo", "DuckDuckGo", "https://duckduckgo.com/"),
    Startpage("startpage", "Startpage", "https://www.startpage.com/sp/search"),
    BraveSearch("brave", "Brave Search", "https://search.brave.com/search"),
    Ecosia("ecosia", "Ecosia", "https://www.ecosia.org/search"),
    Google("google", "Google", "https://www.google.com/search");

    fun searchUrl(query: String): String =
        Uri.parse(base).buildUpon().appendQueryParameter("q", query).build().toString()

    companion object {
        fun fromKey(key: String?) = entries.firstOrNull { it.key == key } ?: DuckDuckGo
    }
}

/** Choices for sites, made in private tabs: site to on or off. Never saved. */
private class PrivateChoices {
    private var shown by mutableStateOf(emptyMap<String, Boolean>())
    /** The same, for the network thread. */
    @Volatile var now: Map<String, Boolean> = emptyMap()
        private set

    operator fun get(site: String): Boolean? = shown[site]
    operator fun set(site: String, on: Boolean) = replace(now + (site to on))
    fun clear() = replace(emptyMap())

    private fun replace(next: Map<String, Boolean>) {
        shown = next
        now = next
    }
}

/**
 * The user's settings, kept in SharedPreferences. Values the network
 * thread reads are also kept in @Volatile fields.
 */
class AppSettings(context: Context) {
    // The file keeps its early name so settings survive updates.
    private val prefs = context.getSharedPreferences("coral_settings", Context.MODE_PRIVATE)

    init {
        // Earlier versions could send crash reports. The choice goes, and what the reports left on the phone.
        if (prefs.contains(K_OLD_CRASH_REPORTS)) {
            prefs.edit().remove(K_OLD_CRASH_REPORTS).apply()
            File(context.filesDir, "INSTALLATION").delete()
            File(context.cacheDir, "sentry").deleteRecursively()
        }
    }

    private var engineState by mutableStateOf(SearchEngine.fromKey(prefs.getString(K_ENGINE, null)))
    var searchEngine: SearchEngine
        get() = engineState
        set(value) {
            engineState = value
            prefs.edit().putString(K_ENGINE, value.key).apply()
        }

    private var blockTrackersState by mutableStateOf(prefs.getBoolean(K_TRACKERS, true))
    @Volatile var blockTrackersNow: Boolean = blockTrackersState
        private set
    var blockTrackers: Boolean
        get() = blockTrackersState
        set(value) {
            blockTrackersState = value
            blockTrackersNow = value
            prefs.edit().putBoolean(K_TRACKERS, value).apply()
        }

    @Volatile private var blockPopupsNow = prefs.getBoolean(K_POPUPS, true)
    private var blockPopupsState by mutableStateOf(blockPopupsNow)
    var blockPopups: Boolean
        get() = blockPopupsState
        set(value) {
            blockPopupsState = value
            blockPopupsNow = value
            prefs.edit().putBoolean(K_POPUPS, value).apply()
        }

    private var alwaysPrivateState by mutableStateOf(prefs.getBoolean(K_ALWAYS_PRIVATE, false))
    /** New tabs open as private tabs, each sealed off from every other tab. */
    var alwaysPrivate: Boolean
        get() = alwaysPrivateState
        set(value) {
            alwaysPrivateState = value
            prefs.edit().putBoolean(K_ALWAYS_PRIVATE, value).apply()
        }

    private var cleanLinksState by mutableStateOf(prefs.getBoolean(K_CLEAN, true))
    var cleanTrackingLinks: Boolean
        get() = cleanLinksState
        set(value) {
            cleanLinksState = value
            prefs.edit().putBoolean(K_CLEAN, value).apply()
        }

    private var httpsOnlyState by mutableStateOf(prefs.getBoolean(K_HTTPS, true))
    var httpsOnly: Boolean
        get() = httpsOnlyState
        set(value) {
            httpsOnlyState = value
            prefs.edit().putBoolean(K_HTTPS, value).apply()
        }

    /** Normal tabs come back after the app closes. */
    var restoreTabs by BoolPref(K_RESTORE_TABS, true)
    /** Closes every tab and clears all site data when the app is left. */
    var clearOnExit by BoolPref(K_CLEAR_ON_EXIT, false)
    /** Fingerprint, face or screen lock opens private tabs after the app was left. */
    var lockPrivateTabs by BoolPref(K_LOCK_PRIVATE, false)
    /** Cookie pop-ups are answered with "reject" and hidden. */
    var rejectCookieBanners by BoolPref(K_COOKIE_BANNERS, true)
    /** Sites get less detail about the device, so they can't recognise it. */
    var fingerprintProtection by BoolPref(K_FINGERPRINT, true)
    /** Ads in video players, with a script for every site. */
    var blockVideoAds by BoolPref(K_VIDEO_ADS, prefs.getBoolean(K_OLD_YOUTUBE, true))
    /** Also ads in YouTube's own player. Off until the person turns it on, and only while [blockVideoAds] is on. */
    var strongerVideoAds by BoolPref(K_STRONGER_VIDEO_ADS, false)
    /** Known phishing and malware sites show a warning first. */
    var warnDangerousSites by BoolPref(K_DANGEROUS, true)

    /** A Boolean setting that Compose watches and SharedPreferences keeps. */
    private inner class BoolPref(private val key: String, default: Boolean) : ReadWriteProperty<Any?, Boolean> {
        private var state by mutableStateOf(prefs.getBoolean(key, default))
        override fun getValue(thisRef: Any?, property: KProperty<*>): Boolean = state
        override fun setValue(thisRef: Any?, property: KProperty<*>, value: Boolean) {
            state = value
            prefs.edit().putBoolean(key, value).apply()
        }
    }

    /** Sites where the user allowed pop-ups although "Block pop-ups" is on. */
    private var popupsAllowedState by mutableStateOf(prefs.getStringSet(K_POPUPS_ALLOWED, emptySet())!!.toSet())
    @Volatile private var popupsAllowedNow: Set<String> = popupsAllowedState
    private val popupsAllowedInPrivate = PrivateChoices()

    /** Whether the user allowed pop-ups on this site, for the interface. */
    fun popupsAllowed(host: String, isPrivate: Boolean): Boolean {
        val site = Site.normalized(host)
        return (if (isPrivate) popupsAllowedInPrivate[site] else null) ?: (site in popupsAllowedState)
    }

    /** Whether pop-ups are blocked on this site. Safe to call from any thread. */
    fun popupsBlocked(host: String?, isPrivate: Boolean): Boolean {
        if (!blockPopupsNow || host == null) return blockPopupsNow
        val site = Site.normalized(host)
        return !((if (isPrivate) popupsAllowedInPrivate.now[site] else null) ?: (site in popupsAllowedNow))
    }

    /** Saved, except from a private tab: then only private tabs follow it, until the last one closes. */
    fun setPopupsAllowed(allowed: Boolean, host: String, isPrivate: Boolean) {
        val site = Site.normalized(host)
        if (isPrivate) {
            popupsAllowedInPrivate[site] = allowed
            return
        }
        val next = if (allowed) popupsAllowedState + site else popupsAllowedState - site
        popupsAllowedState = next
        popupsAllowedNow = next
        prefs.edit().putStringSet(K_POPUPS_ALLOWED, next).apply()
    }

    /** Sites where the user turned Shields off, as hosts without "www.". */
    private var shieldsDownState by mutableStateOf(prefs.getStringSet(K_SHIELDS_DOWN, emptySet())!!.toSet())
    @Volatile private var shieldsDownNow: Set<String> = shieldsDownState
    val shieldsDownSites: List<String> get() = shieldsDownState.sorted()

    private val shieldsInPrivate = PrivateChoices()

    private var totalBlockedState by mutableIntStateOf(prefs.getInt(K_TOTAL, 0))
    val totalBlocked: Int get() = totalBlockedState

    /** Safe to call from any thread. */
    fun shieldsUpNow(host: String, isPrivate: Boolean): Boolean {
        val site = Site.normalized(host)
        return (if (isPrivate) shieldsInPrivate.now[site] else null) ?: (site !in shieldsDownNow)
    }

    fun shieldsUp(host: String?, isPrivate: Boolean): Boolean {
        val site = Site.normalized(host ?: return true)
        return (if (isPrivate) shieldsInPrivate[site] else null) ?: (site !in shieldsDownState)
    }

    /** Saved, except from a private tab: then only private tabs follow it, until the last one closes. */
    fun setShields(up: Boolean, host: String, isPrivate: Boolean) {
        val site = Site.normalized(host)
        if (isPrivate) {
            shieldsInPrivate[site] = up
            return
        }
        val next = if (up) shieldsDownState - site else shieldsDownState + site
        shieldsDownState = next
        shieldsDownNow = next
        prefs.edit().putStringSet(K_SHIELDS_DOWN, next).apply()
    }

    /** Call when the last private tab closes. */
    fun forgetPrivateChoices() {
        shieldsInPrivate.clear()
        popupsAllowedInPrivate.clear()
    }

    /** Call on the main thread. */
    fun addBlocked(count: Int) {
        totalBlockedState += count
        prefs.edit().putInt(K_TOTAL, totalBlockedState).apply()
    }

    private companion object {
        const val K_ENGINE = "searchEngine"
        const val K_TRACKERS = "blockTrackers"
        const val K_POPUPS = "blockPopups"
        const val K_ALWAYS_PRIVATE = "alwaysPrivate"
        const val K_CLEAN = "cleanTrackingLinks"
        const val K_HTTPS = "httpsOnly"
        const val K_SHIELDS_DOWN = "shieldsDownSites"
        const val K_POPUPS_ALLOWED = "popupsAllowedSites"
        const val K_TOTAL = "totalBlocked"
        const val K_RESTORE_TABS = "restoreTabs"
        const val K_CLEAR_ON_EXIT = "clearOnExit"
        const val K_LOCK_PRIVATE = "lockPrivateTabs"
        const val K_COOKIE_BANNERS = "rejectCookieBanners"
        const val K_FINGERPRINT = "fingerprintProtection"
        const val K_VIDEO_ADS = "blockVideoAds"
        const val K_STRONGER_VIDEO_ADS = "strongerVideoAds"
        /** The setting before it covered every site; its value is the first one of [blockVideoAds]. */
        const val K_OLD_YOUTUBE = "blockYouTubeAds"
        const val K_DANGEROUS = "warnDangerousSites"
        const val K_OLD_CRASH_REPORTS = "sendCrashReports"
    }
}
