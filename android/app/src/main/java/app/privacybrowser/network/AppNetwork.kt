package app.privacybrowser.network

import android.content.Context
import androidx.webkit.WebViewFeature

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
) {
    /**
     * True when each country profile gets its own WebView profile (cookies,
     * storage and proxy sign-in). Without it every tab shares one sign-in, so
     * tabs follow the default profile and per-tab choices are hidden.
     * Tabs without their own country sign in as "app", the default profile.
     */
    val perTabProfiles: Boolean = runCatching { WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) }.getOrDefault(false)

    init {
        tor.onSocksPortChange = { apply() }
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

    /** The user name a tab signs in to the engine with. */
    fun proxyUser(countryId: String?, groupId: String? = null): String =
        profiles.group(groupId)?.engineUser ?: countryId(countryId) ?: NetworkEngine.APP_USER

    /** The profile a tab goes out through: its group's, its own, or the default. */
    fun effectiveProfile(countryId: String?, groupId: String?): CountryProfile =
        profiles.group(groupId)?.let(profiles::profileFor) ?: effectiveProfile(countryId)

    /** The tab's own country profile if it still exists and tabs can have one. */
    fun countryId(wanted: String?): String? =
        if (perTabProfiles) profiles.profile(wanted)?.id else null

    /** The profile a tab with this choice goes out through. */
    fun effectiveProfile(countryId: String?): CountryProfile =
        profiles.profile(countryId(countryId)) ?: profiles.defaultProfile

    /**
     * True when a tab with this choice can send pages through a proxy, server
     * or Tor: all of them, by its own profile, or the sites that a site rule
     * sends there, which the engine puts first. With [sites], only the rules
     * for those sites count.
     */
    fun mayUseProxy(countryId: String?, groupId: String?, sites: List<String>? = null): Boolean =
        effectiveProfile(countryId, groupId).usesProxy || profiles.rules.any { rule ->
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
        else -> TorAssets.builtinBridges(context, profiles.bridgeMode.key, profiles.fetchedBridges.ifEmpty { null })
            .ifEmpty { throw NoBridges("There are no built-in bridges of this type yet. Tap Get newer bridges, or paste your own.") }
    }

    /** Asks Tor's Moat service for fresh bridges. Call off the main thread. */
    fun refreshBridges(): Boolean = runCatching {
        profiles.fetchedBridges = onecore.Onecore.builtinBridges()
        true
    }.getOrDefault(false)
}
