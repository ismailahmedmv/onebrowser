package app.privacybrowser.network

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.privacybrowser.blocking.Site
import java.security.KeyStore
import java.util.Locale
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONArray
import org.json.JSONObject

/** How a profile reaches the internet. Keys match the network engine. */
enum class ProfileKind(val key: String, val displayName: String, val defaultPort: Int) {
    Direct("direct", "Direct", 0),
    Socks5("socks5", "SOCKS5 proxy", 1080),
    Http("http", "HTTP proxy", 8080),
    Https("https", "HTTPS proxy", 443),
    Ssh("ssh", "SSH server", 22),
    Vless("vless", "VLESS / Reality", 443),
    Tor("tor", "Tor", 0);

    companion object {
        fun fromKey(key: String?) = entries.firstOrNull { it.key == key } ?: Direct
        /** Kinds the user can add by hand. Direct and Tor always exist. */
        val addable = listOf(Socks5, Http, Https, Ssh, Vless)
    }
}

/**
 * One way out to the internet: straight out, the user's own server, or Tor.
 * Kept as the engine's JSON so every field round-trips, VLESS settings included.
 */
data class CountryProfile(val json: JSONObject) {
    val id: String get() = json.optString("id")
    val name: String get() = json.optString("name").ifBlank { kind.displayName }
    val country: String? get() = json.optString("country").takeIf { it.length == 2 }
    val kind: ProfileKind get() = ProfileKind.fromKey(json.optString("kind"))
    val host: String? get() = json.optString("host").ifBlank { null }
    val port: Int? get() = json.optInt("port").takeIf { it > 0 }
    val usesProxy: Boolean get() = kind != ProfileKind.Direct
    val flag: String get() = flag(country)

    val subtitle: String
        get() = when (kind) {
            ProfileKind.Direct -> "No proxy"
            ProfileKind.Tor -> if (country == null) "The Tor network" else "The Tor network, leaving in this country only"
            else -> if (host != null && port != null) "${kind.displayName} · $host:$port" else kind.displayName
        }

    /** True when traffic leaves the same way through both; a new name or flag doesn't matter. */
    fun sameRoute(other: CountryProfile): Boolean {
        fun strip(p: CountryProfile) = p.copyWith { remove("name"); remove("country") }
        return strip(this) == strip(other)
    }

    fun copyWith(edit: JSONObject.() -> Unit): CountryProfile =
        CountryProfile(JSONObject(json.toString()).apply(edit))

    override fun equals(other: Any?) = other is CountryProfile && other.json.toString() == json.toString()
    override fun hashCode() = json.toString().hashCode()

    companion object {
        const val DIRECT_ID = "direct"
        const val TOR_ID = "tor"

        val direct = CountryProfile(JSONObject().put("id", DIRECT_ID).put("name", "Direct").put("kind", "direct"))
        val tor = CountryProfile(JSONObject().put("id", TOR_ID).put("name", "Tor").put("kind", "tor"))

        /**
         * Tor leaving in one country, "tor-de" for Germany. Not saved anywhere:
         * the id says it all, and the network engine knows every one of them
         * (netcore/tor_countries.go). Several work at the same time.
         */
        fun tor(code: String): CountryProfile {
            val upper = code.uppercase(Locale.ROOT)
            return CountryProfile(
                JSONObject().put("id", "$TOR_ID-${code.lowercase(Locale.ROOT)}")
                    .put("name", "Tor: ${countryName(upper)}").put("country", upper).put("kind", "tor"),
            )
        }

        /** The profile for an id such as "tor-de", null for any other. */
        fun torCountry(id: String?): CountryProfile? =
            id?.takeIf(TOR_COUNTRY::matches)?.let { tor(it.substringAfter('-')) }

        private val TOR_COUNTRY = Regex("$TOR_ID-[a-z]{2}")

        fun countryName(code: String): String =
            Locale.Builder().setRegion(code.uppercase(Locale.ROOT)).build().getDisplayCountry(Locale.getDefault()).ifBlank { code }

        fun new(kind: ProfileKind, name: String = "", host: String? = null, port: Int? = null) = CountryProfile(
            JSONObject()
                .put("id", UUID.randomUUID().toString())
                .put("name", name)
                .put("kind", kind.key)
                .apply {
                    host?.let { put("host", it) }
                    port?.let { put("port", it) }
                },
        )

        /** The emoji flag for a two-letter country code, or a globe. */
        fun flag(country: String?): String {
            val code = country?.uppercase(Locale.ROOT) ?: return "🌐"
            if (code.length != 2 || !code.all { it in 'A'..'Z' }) return "🌐"
            return code.map { String(Character.toChars(0x1F1E6 + (it - 'A'))) }.joinToString("")
        }
    }
}

/** A country to leave Tor from. [exits] is null while Tor hasn't said how many it has there. */
data class TorCountry(val code: String, val name: String, val exits: Int?) {
    val detail: String?
        get() = when {
            exits == null -> null
            exits >= 50 -> "Many exits"
            exits >= 10 -> "Some exits"
            else -> "Few, may be slow"
        }

    companion object {
        /** The countries in the engine's answer by name, or all countries without one. */
        fun list(json: String): List<TorCountry> {
            val known = runCatching {
                val array = JSONArray(json)
                (0 until array.length()).map { i ->
                    val o = array.getJSONObject(i)
                    val code = o.getString("code").uppercase(Locale.ROOT)
                    TorCountry(code, CountryProfile.countryName(code), o.getInt("exits"))
                }
            }.getOrDefault(emptyList())
            val all = known.ifEmpty { Locale.getISOCountries().map { TorCountry(it, CountryProfile.countryName(it), null) } }
            return all.sortedWith(compareBy(java.text.Collator.getInstance()) { it.name })
        }
    }
}

data class SiteRule(val site: String, val profileId: String) {
    /** The site itself and everything under it, as the engine matches it (netcore matchSite). */
    fun covers(host: String): Boolean {
        val clean = host.lowercase().removeSuffix(".")
        val own = site.removePrefix("*.")
        return clean == own || clean.endsWith(".$own")
    }
}

/**
 * Tabs that share cookies, logins and site data with each other only,
 * optionally through a country profile ([profileId] null follows the default).
 */
data class TabGroup(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val colour: GroupColour = GroupColour.Teal,
    val profileId: String? = null,
) {
    /** The name its WebViews sign in to the engine with; it survives a change of country. */
    val engineUser: String get() = "group-$id"
    /** Its WebView profile, which holds the group's cookies and storage. */
    val webViewProfile: String get() = "group-$id"

    fun toJson(): JSONObject = JSONObject().put("id", id).put("name", name).put("colour", colour.key)
        .apply { profileId?.let { put("profileId", it) } }

    companion object {
        fun fromJson(o: JSONObject) = TabGroup(
            id = o.getString("id"),
            name = o.optString("name"),
            colour = GroupColour.fromKey(o.optString("colour")),
            profileId = o.optString("profileId").ifBlank { null },
        )
    }
}

enum class GroupColour(val key: String, val argb: Long) {
    Teal("teal", 0xFF0B6E77), Blue("blue", 0xFF2F6FDE), Purple("purple", 0xFF7A4DD8),
    Pink("pink", 0xFFD0457E), Orange("orange", 0xFFE07A1F), Green("green", 0xFF2E8B4E);

    companion object {
        fun fromKey(key: String?) = entries.firstOrNull { it.key == key } ?: Teal
    }
}

enum class DnsMode(val key: String) { System("system"), Preset("preset"), Custom("custom") }

enum class BridgeMode(val key: String, val displayName: String) {
    None("none", "No bridges"),
    Snowflake("snowflake", "Snowflake (built-in)"),
    WebTunnel("webtunnel", "WebTunnel (built-in)"),
    Custom("custom", "My own bridges");

    companion object {
        /** obfs4 was a choice in earlier test builds; those people still need a bridge. */
        fun fromKey(key: String?) = if (key == "obfs4") Snowflake else entries.firstOrNull { it.key == key } ?: None
    }
}

/** A private DNS service from the network engine's list. */
data class DnsPreset(
    val id: String,
    val name: String,
    val detail: String,
    val url: String,
    val bootstrap: List<String>,
    val needsId: Boolean,
) {
    companion object {
        /**
         * The service to use for a saved choice. Mullvad closed its public DNS
         * in November 2026 and points people to Quad9; its ad blocking one
         * becomes AdGuard's.
         */
        fun replacement(id: String) = when (id) {
            "mullvad" -> "quad9"
            "mullvad-adblock" -> "adguard"
            else -> id
        }

        fun parseList(json: String): List<DnsPreset> = runCatching {
            val array = JSONArray(json)
            (0 until array.length()).map { i ->
                val o = array.getJSONObject(i)
                val boot = o.optJSONArray("bootstrap") ?: JSONArray()
                DnsPreset(
                    id = o.getString("id"),
                    name = o.getString("name"),
                    detail = o.optString("detail"),
                    url = o.getString("url"),
                    bootstrap = (0 until boot.length()).map(boot::getString),
                    needsId = o.optBoolean("needsId"),
                )
            }
        }.getOrDefault(emptyList())
    }
}

/** Encrypts the profiles (they hold passwords and keys) before they're saved. */
interface Sealer {
    fun seal(plain: String): String
    fun open(sealed: String): String?
}

/** AES-GCM with a key that never leaves the Android Keystore. */
class KeystoreSealer(private val alias: String = "onebrowser-profiles") : Sealer {
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    override fun seal(plain: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val out = cipher.iv + cipher.doFinal(plain.toByteArray())
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    override fun open(sealed: String): String? = runCatching {
        val data = Base64.decode(sealed, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, data, 0, 12))
        String(cipher.doFinal(data, 12, data.size - 12))
    }.getOrNull()
}

/**
 * Profiles, per-site rules, private DNS, Tor and desktop-site choices.
 * Profiles are encrypted with [sealer]; the rest is in SharedPreferences.
 */
class CountryProfiles(context: Context, private val sealer: Sealer = KeystoreSealer(), prefsName: String = "onebrowser_network") {
    private val prefs: SharedPreferences = context.getSharedPreferences(prefsName, Context.MODE_PRIVATE)

    /**
     * True when there are saved profiles but the Keystore couldn't open them.
     * Nothing may load then, since tabs that use a server would go out
     * directly. Choosing a default again, or saving profiles, clears it.
     */
    var unreadable = false
        private set

    /** The user's own servers and accounts, not Direct or Tor. */
    val customProfiles = mutableStateListOf<CountryProfile>().apply { addAll(loadProfiles()) }

    var defaultProfileId: String
        get() = defaultId
        set(value) {
            defaultId = value
            unreadable = false
        }
    private var defaultId by stringPref(K_DEFAULT, CountryProfile.DIRECT_ID)
    var dnsMode: DnsMode
        get() = DnsMode.entries.firstOrNull { it.key == dnsModeKey } ?: DnsMode.System
        set(value) { dnsModeKey = value.key }
    private var dnsModeKey by stringPref(K_DNS_MODE, DnsMode.System.key)
    var dnsPresetId by stringPref(K_DNS_PRESET, "quad9") { DnsPreset.replacement(it) }
    var dnsCustomUrl by stringPref(K_DNS_CUSTOM, "")
    var nextDnsId by stringPref(K_NEXTDNS, "")

    var torEnabled by boolPref(K_TOR, false)
    /** Two-letter code, or "" for any country. */
    var torExitCountry by stringPref(K_TOR_EXIT, "")
    var bridgeMode: BridgeMode
        get() = BridgeMode.fromKey(bridgeModeKey)
        set(value) { bridgeModeKey = value.key }
    private var bridgeModeKey by stringPref(K_BRIDGES, BridgeMode.None.key)
    var customBridges by stringPref(K_CUSTOM_BRIDGES, "")
    /** The Tor Project's built-in bridges as last fetched; "" before that. */
    var fetchedBridges by stringPref(K_FETCHED_BRIDGES, "")
    /** The app version that fetched them. A later version comes with newer ones of its own. */
    var fetchedBridgesVersion: Int
        get() = prefs.getInt(K_FETCHED_BRIDGES_VERSION, 0)
        set(value) = prefs.edit().putInt(K_FETCHED_BRIDGES_VERSION, value).apply()
    /** When the app last asked for them, also if no answer came. */
    var bridgesAskedAt: Long
        get() = prefs.getLong(K_BRIDGES_ASKED, 0)
        set(value) = prefs.edit().putLong(K_BRIDGES_ASKED, value).apply()

    private var rulesState by mutableStateOf(loadRules())
    val rules: List<SiteRule> get() = rulesState

    /** Tab groups, kept between launches with their cookies. */
    val groups = mutableStateListOf<TabGroup>().apply { addAll(loadGroups()) }

    private var desktopState by mutableStateOf(prefs.getStringSet(K_DESKTOP, emptySet())!!.toSet())
    val desktopSites: List<String> get() = desktopState.sorted()

    init {
        if (!unreadable && profile(defaultProfileId) == null) defaultProfileId = CountryProfile.DIRECT_ID
    }

    /** Every profile a tab can use: Direct, Tor when on, then the user's own. */
    val profiles: List<CountryProfile>
        get() = buildList {
            add(CountryProfile.direct)
            if (torEnabled) add(CountryProfile.tor)
            addAll(customProfiles)
        }

    /**
     * A profile by id. Tor and its countries are found while Tor is off too:
     * their pages then stay closed, rather than going out through the default.
     */
    fun profile(id: String?): CountryProfile? =
        if (id == CountryProfile.TOR_ID) CountryProfile.tor
        else id?.let { wanted -> CountryProfile.torCountry(wanted) ?: profiles.firstOrNull { it.id == wanted } }

    /**
     * The profiles to offer where [id] is chosen now. A Tor country, or Tor
     * while it's off, is only among them once it's chosen; the full list of
     * countries is TorCountryDialog.
     */
    fun choices(id: String?): List<CountryProfile> {
        val chosen = profile(id)?.takeIf { p -> profiles.none { it.id == p.id } } ?: return profiles
        val (builtin, own) = profiles.partition { it.kind == ProfileKind.Direct || it.kind == ProfileKind.Tor }
        return builtin + chosen + own
    }

    /** The countries Tor has exits in with how many, as last heard from Tor, in the engine's JSON; "" before that. */
    var torCountriesJson by stringPref(K_TOR_COUNTRIES, "")

    val torCountries: List<TorCountry> get() = TorCountry.list(torCountriesJson)

    /** Choosing a Tor country is asking for Tor. */
    fun turnTorOnFor(id: String?) {
        if (CountryProfile.torCountry(id) != null) torEnabled = true
    }

    val defaultProfile: CountryProfile get() = profile(defaultProfileId) ?: CountryProfile.direct

    fun add(new: List<CountryProfile>) {
        customProfiles.addAll(new)
        saveProfiles()
    }

    /** Adds the profile, or replaces the one with its id: a new server is saved by its Test button and again by Save. */
    fun save(profile: CountryProfile) {
        if (customProfiles.any { it.id == profile.id }) update(profile) else add(listOf(profile))
    }

    fun update(profile: CountryProfile) {
        val index = customProfiles.indexOfFirst { it.id == profile.id }
        if (index < 0) return
        customProfiles[index] = profile
        saveProfiles()
    }

    fun delete(id: String) {
        customProfiles.removeAll { it.id == id }
        setRules(rulesState.filter { it.profileId != id })
        if (defaultProfileId == id) defaultProfileId = CountryProfile.DIRECT_ID
        groups.toList().forEachIndexed { i, g -> if (g.profileId == id) groups[i] = g.copy(profileId = null) }
        saveGroups()
        saveProfiles()
    }

    fun group(id: String?): TabGroup? = id?.let { wanted -> groups.firstOrNull { it.id == wanted } }

    /** The profile a group's tabs go out through. */
    fun profileFor(group: TabGroup): CountryProfile = profile(group.profileId) ?: defaultProfile

    fun addGroup(group: TabGroup) {
        groups.add(group)
        saveGroups()
    }

    fun updateGroup(group: TabGroup) {
        val index = groups.indexOfFirst { it.id == group.id }
        if (index < 0) return
        groups[index] = group
        saveGroups()
    }

    fun deleteGroup(id: String) {
        groups.removeAll { it.id == id }
        saveGroups()
    }

    fun setRule(site: String, profileId: String?) {
        val clean = Site.normalized(site.trim())
        if (clean.isEmpty()) return
        val next = rulesState.filter { it.site != clean }.toMutableList()
        if (profileId != null) next.add(SiteRule(clean, profileId))
        setRules(next.sortedBy { it.site })
    }

    /** The profile a site always uses, if it has a rule. The first rule wins, as in the engine (pickRoute). */
    fun ruleProfile(host: String?): CountryProfile? =
        host?.let { h -> rules.firstNotNullOfOrNull { rule -> if (rule.covers(h)) profile(rule.profileId) else null } }

    fun wantsDesktop(host: String?): Boolean {
        val site = host?.let(Site::normalized) ?: return false
        return desktopState.any { site == it || site.endsWith(".$it") }
    }

    fun setDesktop(on: Boolean, host: String) {
        val site = Site.normalized(host)
        desktopState = if (on) desktopState + site else desktopState - site
        prefs.edit().putStringSet(K_DESKTOP, desktopState).apply()
    }

    /** The DoH address in use and its server addresses, or null for the network's DNS. */
    fun doh(presets: List<DnsPreset>): Pair<String, List<String>>? = when (dnsMode) {
        DnsMode.System -> null
        DnsMode.Custom -> dnsCustomUrl.trim().takeIf { it.startsWith("https://") }?.let { it to emptyList() }
        DnsMode.Preset -> presets.firstOrNull { it.id == dnsPresetId }?.let { preset ->
            if (preset.needsId) {
                val id = nextDnsId.trim()
                if (id.isEmpty() || !id.all(Char::isLetterOrDigit)) null else (preset.url + id) to preset.bootstrap
            } else {
                preset.url to preset.bootstrap
            }
        }
    }

    /** The JSON the network engine runs on. */
    fun engineConfig(token: String, torSocksPort: Int, presets: List<DnsPreset>, appProfile: String?): String {
        val dns = JSONObject()
        val doh = doh(presets)
        if (doh == null) {
            dns.put("mode", "system")
        } else {
            dns.put("mode", "doh").put("url", doh.first)
            if (doh.second.isNotEmpty()) dns.put("bootstrap", JSONArray(doh.second))
        }
        // Tor is always listed: while it's off its port is 0, and the engine
        // refuses what asks for it.
        val profiles = if (torEnabled) profiles else listOf(CountryProfile.direct, CountryProfile.tor) + customProfiles
        val ids = profiles.map { it.id }.toSet()
        // The engine has the Tor countries without being told.
        fun known(id: String) = id in ids || CountryProfile.torCountry(id) != null
        val rules = JSONArray()
        rulesState.filter { known(it.profileId) }.forEach {
            rules.put(JSONObject().put("site", it.site).put("profileId", it.profileId))
        }
        return JSONObject()
            .put("token", token)
            .put("profiles", JSONArray(profiles.map(::forEngine)))
            .put("dns", dns)
            .put("rules", rules)
            .put("torSocksPort", if (torEnabled) torSocksPort else 0)
            .apply { if (appProfile != null && known(appProfile)) put("appProfile", appProfile) }
            .apply {
                if (groups.isNotEmpty()) {
                    val aliases = JSONObject()
                    // A group on the default signs in as "app", so it follows the default.
                    groups.forEach { aliases.put(it.engineUser, it.profileId?.takeIf(::known) ?: NetworkEngine.APP_USER) }
                    put("aliases", aliases)
                }
            }
            .toString()
    }

    /**
     * With an exit country for all of Tor the engine makes sure of it: Tor
     * itself goes on using circuits of the country before.
     */
    private fun forEngine(profile: CountryProfile): JSONObject {
        val code = torExitCountry.trim()
        if (profile.id != CountryProfile.TOR_ID || !EXIT_CODE.matches(code)) return profile.json
        return JSONObject(profile.json.toString()).put("country", code.uppercase(Locale.ROOT))
    }

    // region Saving

    private fun loadProfiles(): List<CountryProfile> {
        val sealed = prefs.getString(K_PROFILES, null) ?: return emptyList()
        val plain = sealer.open(sealed)
        if (plain == null) {
            unreadable = true
            return emptyList()
        }
        return runCatching {
            val array = JSONArray(plain)
            (0 until array.length()).map { CountryProfile(array.getJSONObject(it)) }
        }.getOrDefault(emptyList())
    }

    private fun saveProfiles() {
        val plain = JSONArray(customProfiles.map { it.json }).toString()
        prefs.edit().putString(K_PROFILES, sealer.seal(plain)).apply()
        unreadable = false
    }

    private fun loadGroups(): List<TabGroup> = runCatching {
        val array = JSONArray(prefs.getString(K_GROUPS, "[]"))
        (0 until array.length()).map { TabGroup.fromJson(array.getJSONObject(it)) }
    }.getOrDefault(emptyList())

    private fun saveGroups() {
        prefs.edit().putString(K_GROUPS, JSONArray(groups.map { it.toJson() }).toString()).apply()
    }

    private fun loadRules(): List<SiteRule> = runCatching {
        val array = JSONArray(prefs.getString(K_RULES, "[]"))
        (0 until array.length()).map {
            val o = array.getJSONObject(it)
            SiteRule(o.getString("site"), o.getString("profileId"))
        }
    }.getOrDefault(emptyList())

    private fun setRules(next: List<SiteRule>) {
        rulesState = next
        val array = JSONArray()
        next.forEach { array.put(JSONObject().put("site", it.site).put("profileId", it.profileId)) }
        prefs.edit().putString(K_RULES, array.toString()).apply()
    }

    private fun stringPref(key: String, default: String, read: (String) -> String = { it }) = object : kotlin.properties.ReadWriteProperty<Any?, String> {
        var state = mutableStateOf(read(prefs.getString(key, default) ?: default))
        override fun getValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>) = state.value
        override fun setValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>, value: String) {
            state.value = value
            prefs.edit().putString(key, value).apply()
        }
    }

    private fun boolPref(key: String, default: Boolean) = object : kotlin.properties.ReadWriteProperty<Any?, Boolean> {
        var state = mutableStateOf(prefs.getBoolean(key, default))
        override fun getValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>) = state.value
        override fun setValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>, value: Boolean) {
            state.value = value
            prefs.edit().putBoolean(key, value).apply()
        }
    }

    // endregion

    private companion object {
        const val K_PROFILES = "profiles"
        const val K_DEFAULT = "defaultProfile"
        const val K_RULES = "siteRules"
        const val K_DNS_MODE = "dnsMode"
        const val K_DNS_PRESET = "dnsPreset"
        const val K_DNS_CUSTOM = "dnsCustomUrl"
        const val K_NEXTDNS = "nextDnsId"
        const val K_TOR = "torEnabled"
        const val K_TOR_COUNTRIES = "torExitCountries"
        const val K_TOR_EXIT = "torExitCountry"
        val EXIT_CODE = Regex("[A-Za-z]{2}")
        const val K_BRIDGES = "torBridgeMode"
        const val K_CUSTOM_BRIDGES = "torCustomBridges"
        const val K_FETCHED_BRIDGES = "torBuiltinBridges"
        const val K_FETCHED_BRIDGES_VERSION = "torBuiltinBridgesVersion"
        const val K_BRIDGES_ASKED = "torBridgesAskedAt"
        const val K_DESKTOP = "desktopSites"
        const val K_GROUPS = "tabGroups"
    }
}
