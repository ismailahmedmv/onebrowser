package app.privacybrowser.network

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.webkit.WebViewFeature
import app.privacybrowser.BuildConfig

/** A Tor bridge is wanted, but there is none to use. */
class NoBridges(message: String) : Exception(message)

/**
 * Ties the country profiles, the network engine and Tor together. Every
 * change to a profile, private DNS or Tor goes through [apply], which hands
 * the engine a fresh config without dropping open pages.
 */
class AppNetwork(
    private val context: Context,
    val profiles: CountryProfiles = CountryProfiles(context),
    val engine: NetworkEngine = NetworkEngine(),
    val tor: TorManager = TorManager(context),
    /** Gets the bridges by Tor's SOCKS port, or openly when that is null. */
    private val fetchBridges: (Int?) -> String = { torPort ->
        if (torPort == null) onecore.Onecore.builtinBridges() else onecore.Onecore.builtinBridgesThroughTor(torPort.toLong())
    },
    /**
     * True when each country profile gets its own WebView profile (cookies,
     * storage and proxy sign-in). Without it every tab shares one sign-in, so
     * tabs follow the default profile and per-tab choices are hidden, and a
     * site rule covers only the site's own addresses.
     * Tabs without their own country sign in as "app", the default profile.
     */
    val perTabProfiles: Boolean = runCatching { WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) }.getOrDefault(false),
) {
    init {
        tor.onSocksPortChange = {
            apply()
            keepBridgesFresh()
        }
        tor.onReady = {
            keepBridgesFresh()
            loadTorCountries()
        }
        tor.onRouteChange = { engine.closeConnections(CountryProfile.TOR_ID) }
    }

    /** Applies the current settings. Call on the main thread. */
    fun apply() {
        if (profiles.unreadable) {
            engine.refuse("Your saved servers couldn't be read. Restart the app, or choose the default for new tabs again to go on without them.")
            return
        }
        // Tabs that follow the default sign in as "app", so changing the
        // default moves them without a new sign-in.
        engine.apply(profiles.engineConfig(engine.token, tor.socksPort, engine.dnsPresets, profiles.defaultProfileId))
        tor.apply(profiles.torEnabled, profiles.torExitCountry, ::bridgeLines)
    }

    /** The user name a tab signs in to the engine with. [ruleId] as in [ruleAfter]. */
    fun proxyUser(countryId: String?, groupId: String? = null, ruleId: String? = null): String =
        ruleId ?: profiles.group(groupId)?.engineUser ?: countryId(countryId) ?: NetworkEngine.APP_USER

    /** The profile a tab goes out through: a site rule's, its group's, its own, or the default. */
    fun effectiveProfile(countryId: String?, groupId: String?, ruleId: String? = null): CountryProfile =
        profiles.profile(ruleId) ?: profiles.group(groupId)?.let(profiles::profileFor) ?: effectiveProfile(countryId)

    /** The tab's own country profile if it still exists and tabs can have one. */
    fun countryId(wanted: String?): String? =
        if (perTabProfiles) profiles.profile(wanted)?.id else null

    /** The profile a tab with this choice goes out through. */
    fun effectiveProfile(countryId: String?): CountryProfile =
        profiles.profile(countryId(countryId)) ?: profiles.defaultProfile

    /**
     * The profile a site rule puts a tab on when it opens a page on [host],
     * or null if the tab goes its own way. The whole page goes through it,
     * not only what comes from the site itself, so nothing on the page sees
     * the real address. [current] is what the tab is on now by a rule. With
     * [stays] it keeps that on sites without a rule: while the page itself
     * leads there (a sign-in, a payment, a redirect), not the person.
     * A rule to Direct covers the site's own addresses only, as the engine
     * does by itself: the rest of the page would lose its protection.
     */
    fun ruleAfter(host: String?, current: String?, countryId: String?, groupId: String?, stays: Boolean): String? {
        if (!perTabProfiles) return null
        if (profiles.unreadable) return current
        val rule = profiles.ruleProfile(host)?.takeIf { it.usesProxy }
        if (rule != null) return rule.id.takeIf { it != effectiveProfile(countryId, groupId).id }
        return current?.takeIf { stays && profiles.profile(it) != null && profiles.rules.any { r -> r.profileId == it } }
    }

    /**
     * True when a tab with this choice can send pages through a proxy, server
     * or Tor: all of them, by its own profile, or the sites that a site rule
     * sends there, which the engine puts first. With [sites], only the rules
     * for those sites count.
     */
    fun mayUseProxy(countryId: String?, groupId: String?, sites: List<String>? = null, ruleId: String? = null): Boolean =
        effectiveProfile(countryId, groupId, ruleId).usesProxy || profiles.rules.any { rule ->
            profiles.profile(rule.profileId)?.usesProxy == true && (sites == null || sites.any(rule::covers))
        }

    /**
     * The bridge lines for the chosen bridge setting. When a bridge is wanted
     * and there is none, Tor must not start without it: [NoBridges].
     */
    fun bridgeLines(): List<String> = when (profiles.bridgeMode) {
        BridgeMode.None -> emptyList()
        BridgeMode.Custom -> profiles.customBridges.lines().map(String::trim).filter(String::isNotEmpty)
            .ifEmpty { throw NoBridges("Paste your own bridges first, or pick another choice under Bridges.") }
        else -> TorAssets.builtinBridges(
            context, profiles.bridgeMode.key, profiles.fetchedBridges,
            newer = profiles.fetchedBridgesVersion == BuildConfig.VERSION_CODE,
        ).ifEmpty { throw NoBridges("There are no built-in bridges of this type yet. Tap Get newer bridges, or paste your own.") }
    }

    /**
     * Asks the Tor Project for fresh bridges, over Tor when its port is given.
     * Without one the network sees the question, so only do that when the
     * person asks for it. Call off the main thread.
     */
    fun refreshBridges(torPort: Int? = null): Boolean = runCatching {
        profiles.bridgesAskedAt = System.currentTimeMillis()
        profiles.fetchedBridges = fetchBridges(torPort)
        profiles.fetchedBridgesVersion = BuildConfig.VERSION_CODE
        true
    }.getOrDefault(false)

    /** Asks Tor where it has exits, at most once an hour. Call on the main thread. */
    private fun loadTorCountries() {
        val now = SystemClock.elapsedRealtime()
        if (countriesAskedAt != 0L && now - countriesAskedAt < COUNTRIES_INTERVAL_MS) return
        countriesAskedAt = now
        Thread({
            val json = runCatching { onecore.Onecore.torExitCountriesJSON() }.getOrNull()
            Handler(Looper.getMainLooper()).post {
                if (json != null && json != "[]") profiles.torCountriesJson = json else countriesAskedAt = 0L
            }
        }, "onebrowser-tor-countries").start()
    }

    private var countriesAskedAt = 0L

    /** Asks for fresh bridges if that's due and Tor is connected. Call on the main thread, as often as you like. */
    fun keepBridgesFresh() {
        if (tor.state is TorManager.State.Ready && tor.socksPort != 0) refreshBridgesIfDue(tor.socksPort)
    }

    /**
     * Asks for fresh bridges over Tor if it uses the built-in ones and the last
     * time was a day or more ago. Tor is connected, so it keeps the bridges it
     * has and takes the new ones the next time it's set up.
     */
    fun refreshBridgesIfDue(torPort: Int) {
        val builtin = profiles.bridgeMode != BridgeMode.None && profiles.bridgeMode != BridgeMode.Custom
        if (!profiles.torEnabled || !builtin) return
        // A time in the future comes from a clock that was wrong then.
        if (System.currentTimeMillis() - profiles.bridgesAskedAt in 0 until BRIDGES_INTERVAL_MS) return
        profiles.bridgesAskedAt = System.currentTimeMillis()
        Thread({ refreshBridges(torPort) }, "onebrowser-bridges").start()
    }

    private companion object {
        const val COUNTRIES_INTERVAL_MS = 3_600_000L
        const val BRIDGES_INTERVAL_MS = 86_400_000L
    }
}
