package app.privacybrowser

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.DesktopMode
import app.privacybrowser.network.AppNetwork
import app.privacybrowser.network.BridgeMode
import app.privacybrowser.network.CountryProfile
import app.privacybrowser.network.CountryProfiles
import app.privacybrowser.network.DnsMode
import app.privacybrowser.network.DnsPreset
import app.privacybrowser.network.GroupColour
import app.privacybrowser.network.NoBridges
import app.privacybrowser.network.TabGroup
import app.privacybrowser.network.TorAssets
import app.privacybrowser.network.TorCountry
import app.privacybrowser.network.TorManager
import app.privacybrowser.network.ProfileKind
import app.privacybrowser.network.Sealer
import app.privacybrowser.network.SiteRule
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Stands in for the Android Keystore, which Robolectric doesn't have. */
private class PlainSealer : Sealer {
    override fun seal(plain: String) = "plain:$plain"
    override fun open(sealed: String) = sealed.removePrefix("plain:").takeIf { sealed.startsWith("plain:") }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class CountryProfilesTest {
    private val context get() = ApplicationProvider.getApplicationContext<android.content.Context>()
    private lateinit var store: CountryProfiles

    private val presets = listOf(
        DnsPreset("quad9", "Quad9", "", "https://dns.quad9.net/dns-query", listOf("9.9.9.9"), needsId = false),
        DnsPreset("nextdns", "NextDNS", "", "https://dns.nextdns.io/", emptyList(), needsId = true),
    )

    @Before fun setUp() {
        context.getSharedPreferences("test_network", 0).edit().clear().commit()
        store = CountryProfiles(context, PlainSealer(), "test_network")
    }

    private fun socks(country: String = "GB") =
        CountryProfile.new(ProfileKind.Socks5, "London", "proxy.example", 1080).copyWith {
            put("country", country)
            put("username", "me")
            put("password", "secret")
        }

    @Test fun startsWithDirectOnly() {
        assertEquals(listOf(CountryProfile.DIRECT_ID), store.profiles.map { it.id })
        assertEquals(CountryProfile.DIRECT_ID, store.defaultProfile.id)
    }

    @Test fun torAppearsOnlyWhenOn() {
        store.torEnabled = true
        assertTrue(store.profiles.any { it.id == CountryProfile.TOR_ID })
        store.torEnabled = false
        assertFalse(store.profiles.any { it.id == CountryProfile.TOR_ID })
    }

    /** What was put on Tor must never go out through the default instead. */
    @Test fun turningTorOffKeepsEverythingOnTor() {
        store.torEnabled = true
        store.defaultProfileId = CountryProfile.TOR_ID
        val group = TabGroup(name = "Onion", profileId = CountryProfile.TOR_ID)
        store.addGroup(group)
        store.setRule("bank.example", CountryProfile.TOR_ID)
        store.torEnabled = false

        val again = CountryProfiles(context, PlainSealer(), "test_network")
        assertEquals("the default mustn't drop to Direct", "tor", again.defaultProfile.id)
        assertEquals("tor", again.profileFor(group).id)
        assertEquals("tor", again.ruleProfile("www.bank.example")?.id)
        assertEquals("it's what is chosen", listOf("direct", "tor"), again.choices("tor").map { it.id })
        val o = JSONObject(again.engineConfig("tok", 9150, presets, again.defaultProfileId))
        assertEquals("so the engine refuses it", 0, o.getInt("torSocksPort"))
        assertEquals("tor", o.getString("appProfile"))
        assertEquals("tor", o.getJSONObject("aliases").getString(group.engineUser))
        assertEquals("tor", o.getJSONArray("rules").getJSONObject(0).getString("profileId"))
        val network = AppNetwork(context, again, perTabProfiles = true)
        assertEquals("tor", network.proxyUser("tor"))
        assertEquals("tor", network.ruleAfter("bank.example", null, "direct", null, stays = false))
    }

    @Test fun profilesSurviveARestartAndAreSealed() {
        val p = socks()
        store.add(listOf(p))
        store.defaultProfileId = p.id
        val raw = context.getSharedPreferences("test_network", 0).all.values.joinToString()
        assertTrue("stored sealed", raw.contains("plain:"))

        val again = CountryProfiles(context, PlainSealer(), "test_network")
        assertEquals(p, again.profile(p.id))
        assertEquals(p.id, again.defaultProfileId)
        assertEquals("🇬🇧", again.profile(p.id)!!.flag)
    }

    @Test fun aServerTestedBeforeItIsSavedIsKeptOnce() {
        val p = socks()
        store.save(p)
        store.save(p.copyWith { put("name", "Renamed") })
        assertEquals(listOf("Renamed"), store.profiles.filter { it.id == p.id }.map { it.name })
        // The engine turns down a list that has the same id twice, and then no page loads.
        val sent = JSONObject(store.engineConfig("tok", 0, presets, p.id)).getJSONArray("profiles")
        assertEquals(1, (0 until sent.length()).count { sent.getJSONObject(it).getString("id") == p.id })
    }

    @Test fun unreadableProfilesStopEverythingUntilADefaultIsChosen() {
        val p = socks()
        store.add(listOf(p))
        store.defaultProfileId = p.id
        val broken = object : Sealer {
            override fun seal(plain: String) = "plain:$plain"
            override fun open(sealed: String): String? = null
        }
        val again = CountryProfiles(context, broken, "test_network")
        assertTrue(again.unreadable)
        // Still London, so a restart that can open the Keystore puts it right.
        assertEquals(p.id, CountryProfiles(context, PlainSealer(), "test_network").defaultProfileId)
        again.defaultProfileId = CountryProfile.DIRECT_ID
        assertFalse(again.unreadable)
    }

    @Test fun sameRouteIgnoresOnlyNameAndCountry() {
        val p = socks()
        assertTrue(p.sameRoute(p.copyWith { put("name", "Home"); put("country", "FR") }))
        assertFalse(p.sameRoute(p.copyWith { put("host", "other.example") }))
        assertFalse(p.sameRoute(CountryProfile.direct))
        assertFalse(CountryProfile.tor.sameRoute(CountryProfile.direct))
    }

    @Test fun deletingAProfileResetsTheDefaultAndItsRules() {
        val p = socks()
        store.add(listOf(p))
        store.defaultProfileId = p.id
        store.setRule("www.BBC.co.uk", p.id)
        assertEquals("bbc.co.uk", store.rules.single().site)
        store.delete(p.id)
        assertEquals(CountryProfile.DIRECT_ID, store.defaultProfileId)
        assertTrue(store.rules.isEmpty())
        assertNull(store.profile(p.id))
    }

    @Test fun siteRulesCoverTheSameHostsAsTheEngine() {
        // The same cases as matchSite in netcore.
        val rule = SiteRule("bbc.co.uk", "p")
        assertTrue(rule.covers("bbc.co.uk"))
        assertTrue(rule.covers("WWW.bbc.co.uk."))
        assertFalse(rule.covers("notbbc.co.uk"))
        assertFalse(rule.covers("bbc.co.uk.example"))
        assertTrue(SiteRule("*.example.com", "p").covers("a.example.com"))
    }

    @Test fun aSiteRuleMovesTheWholeTab() {
        val nl = socks()
        val uk = CountryProfile.new(ProfileKind.Socks5, "UK", "uk.example", 1080)
        store.add(listOf(nl, uk))
        val network = AppNetwork(context, store, perTabProfiles = true)
        fun after(host: String?, current: String? = null, country: String? = null, stays: Boolean = false) =
            network.ruleAfter(host, current, country, null, stays)
        assertNull(after("bbc.co.uk"))
        store.setRule("bbc.co.uk", uk.id)
        store.setRule("bank.example", CountryProfile.DIRECT_ID)
        assertEquals(uk.id, after("www.bbc.co.uk"))
        assertEquals(uk.id, after("bbc.co.uk", country = nl.id))
        assertNull("the tab is on it already", after("bbc.co.uk", country = uk.id))
        assertNull("the rest of the page keeps its protection", after("bank.example", country = nl.id))
        // The page leads away: it stays. The person does: it doesn't.
        assertEquals(uk.id, after("login.example", uk.id, stays = true))
        assertNull(after("login.example", uk.id))
        assertEquals(uk.id, network.proxyUser(null, null, uk.id))
        assertEquals("UK", network.effectiveProfile(null, null, uk.id).name)
        store.delete(uk.id)
        assertNull("its rule is gone", after("login.example", uk.id, stays = true))
        assertNull("an old WebView can't", AppNetwork(context, store, perTabProfiles = false).ruleAfter("bbc.co.uk", null, null, null, false))
    }

    @Test fun aSiteRuleKeepsPrivateAndGroupCookiesApart() {
        assertEquals("country-uk", BrowserTab.profileNameFor(null, false, null, "uk"))
        assertEquals("country-nl", BrowserTab.profileNameFor("country-nl", false, null, null))
        assertEquals("private-1-rule-uk", BrowserTab.profileNameFor("private-1", true, null, "uk"))
        assertEquals("group-1-rule-uk", BrowserTab.profileNameFor("group-1", false, "1", "uk"))
    }

    @Test fun siteRulesCountAsAProxy() {
        val p = socks()
        store.add(listOf(p))
        val network = AppNetwork(context, store)
        assertFalse(network.mayUseProxy(null, null))
        store.setRule("bank.example", CountryProfile.DIRECT_ID)
        assertFalse("a rule to Direct hides nothing", network.mayUseProxy(null, null))
        store.setRule("bbc.co.uk", p.id)
        assertTrue(network.mayUseProxy(null, null))
        assertTrue(network.mayUseProxy(null, null, listOf("news.example", "www.bbc.co.uk")))
        assertFalse(network.mayUseProxy(null, null, listOf("news.example")))
        // A rule to Tor counts while Tor is off too: its site opens nothing then.
        store.setRule("bbc.co.uk", CountryProfile.TOR_ID)
        assertTrue(network.mayUseProxy(null, null))
        store.defaultProfileId = p.id
        assertTrue(network.mayUseProxy(null, null, listOf("bank.example")))
    }

    @Test fun desktopSitesMatchSubdomains() {
        store.setDesktop(true, "www.example.com")
        assertTrue(store.wantsDesktop("example.com"))
        assertTrue(store.wantsDesktop("news.example.com"))
        assertFalse(store.wantsDesktop("example.org"))
        store.setDesktop(false, "example.com")
        assertFalse(store.wantsDesktop("example.com"))
    }

    @Test fun engineConfigCarriesProfilesRulesDnsAndTor() {
        val p = socks()
        store.add(listOf(p))
        store.setRule("bbc.co.uk", p.id)
        store.dnsMode = DnsMode.Preset
        store.dnsPresetId = "quad9"
        store.torEnabled = true
        val o = JSONObject(store.engineConfig("tok", 9150, presets, p.id))
        assertEquals("tok", o.getString("token"))
        assertEquals(p.id, o.getString("appProfile"))
        assertEquals(9150, o.getInt("torSocksPort"))
        assertEquals("doh", o.getJSONObject("dns").getString("mode"))
        assertEquals("https://dns.quad9.net/dns-query", o.getJSONObject("dns").getString("url"))
        assertEquals("bbc.co.uk", o.getJSONArray("rules").getJSONObject(0).getString("site"))
        val ids = (0 until o.getJSONArray("profiles").length()).map { o.getJSONArray("profiles").getJSONObject(it).getString("id") }
        assertEquals(listOf(CountryProfile.DIRECT_ID, CountryProfile.TOR_ID, p.id), ids)
    }

    @Test fun torPortIsZeroWhenTorIsOffAndUnknownAppProfileIsLeftOut() {
        val o = JSONObject(store.engineConfig("tok", 9150, presets, "gone"))
        assertEquals(0, o.getInt("torSocksPort"))
        assertFalse(o.has("appProfile"))
        assertEquals("system", o.getJSONObject("dns").getString("mode"))
    }

    @Test fun torCountriesWorkPerGroupAndNeverFallBack() {
        val germany = CountryProfile.tor("DE")
        assertEquals("tor-de", germany.id)
        assertEquals(germany, CountryProfile.torCountry("tor-de"))
        listOf("tor", "tor-", "tor-d", "tor-deu", "tor-D1", "direct", null).forEach { assertNull(CountryProfile.torCountry(it)) }

        val shops = TabGroup(name = "Shops", profileId = "tor-de")
        val news = TabGroup(name = "News", profileId = "tor-nl")
        store.addGroup(shops)
        store.addGroup(news)
        // With Tor off too: a group mustn't fall back to the default.
        assertFalse(store.torEnabled)
        assertEquals("tor-de", store.profileFor(shops).id)
        val o = JSONObject(store.engineConfig("tok", 9150, presets, "direct"))
        assertEquals("tor-de", o.getJSONObject("aliases").getString(shops.engineUser))
        assertEquals("tor-nl", o.getJSONObject("aliases").getString(news.engineUser))
        assertEquals(0, o.getInt("torSocksPort"))

        assertEquals(listOf("direct", "tor-de"), store.choices("tor-de").map { it.id })
        store.turnTorOnFor("direct")
        assertFalse(store.torEnabled)
        store.turnTorOnFor("tor-de")
        assertTrue(store.torEnabled)

        // The country for all of Tor.
        for ((setting, country) in listOf("" to "", "se" to "SE", "1" to "")) {
            store.torExitCountry = setting
            val all = JSONObject(store.engineConfig("tok", 9150, presets, "direct")).getJSONArray("profiles")
            val tor = (0 until all.length()).map(all::getJSONObject).first { it.getString("id") == "tor" }
            assertEquals(country, tor.optString("country"))
        }
    }

    @Test fun torCountryListComesFromTheEngine() {
        val known = TorCountry.list("""[{"code":"de","exits":600},{"code":"at","exits":20},{"code":"fi","exits":3}]""")
        assertEquals(listOf("AT", "DE", "FI"), known.map { it.code }.sorted())
        assertEquals("Many exits", known.first { it.code == "DE" }.detail)
        assertEquals("Few, may be slow", known.first { it.code == "FI" }.detail)
        assertTrue(TorCountry.list("").size > 150)
    }

    @Test fun nextDnsNeedsAValidId() {
        store.dnsMode = DnsMode.Preset
        store.dnsPresetId = "nextdns"
        assertNull(store.doh(presets))
        store.nextDnsId = "ab-12"
        assertNull(store.doh(presets))
        store.nextDnsId = "abc123"
        assertEquals("https://dns.nextdns.io/abc123", store.doh(presets)!!.first)
    }

    @Test fun customDnsMustBeHttps() {
        store.dnsMode = DnsMode.Custom
        store.dnsCustomUrl = "http://dns.example/dns-query"
        assertNull(store.doh(presets))
        store.dnsCustomUrl = "https://dns.example/dns-query"
        assertEquals("https://dns.example/dns-query", store.doh(presets)!!.first)
    }

    @Test fun bridgeModeRoundTrips() {
        store.bridgeMode = BridgeMode.Snowflake
        assertEquals(BridgeMode.Snowflake, CountryProfiles(context, PlainSealer(), "test_network").bridgeMode)
    }

    @Test fun savedObfs4BecomesSnowflake() {
        context.getSharedPreferences("test_network", Context.MODE_PRIVATE).edit().putString("torBridgeMode", "obfs4").commit()
        assertEquals(BridgeMode.Snowflake, CountryProfiles(context, PlainSealer(), "test_network").bridgeMode)
        assertEquals(BridgeMode.None, BridgeMode.fromKey("unknown"))
    }

    @Test fun missingBridgesAreAnErrorNotNoBridges() {
        val network = AppNetwork(context, store)
        assertEquals(emptyList<String>(), network.bridgeLines())
        store.bridgeMode = BridgeMode.Custom
        assertThrows(NoBridges::class.java) { network.bridgeLines() }
        store.customBridges = "snowflake 192.0.2.3:80 FP url=https://x/\n"
        assertEquals(listOf("snowflake 192.0.2.3:80 FP url=https://x/"), network.bridgeLines())
    }

    @Test fun fetchedBridgesAreKept() {
        store.bridgeMode = BridgeMode.Snowflake
        store.fetchedBridges = """{"snowflake":["snowflake 192.0.2.3:80 FP url=https://x/"]}"""
        store.fetchedBridgesVersion = BuildConfig.VERSION_CODE
        val later = CountryProfiles(context, PlainSealer(), "test_network")
        assertEquals(listOf("snowflake 192.0.2.3:80 FP url=https://x/"), AppNetwork(context, later).bridgeLines())
    }

    private fun bridge(n: Int) = "snowflake 192.0.2.$n:80 FP url=https://x/"
    private fun list(n: Int) = """{"snowflake":["${bridge(n)}"]}"""

    @Test fun bridgesInANewerAppBeatOldFetchedOnes() {
        store.bridgeMode = BridgeMode.Snowflake
        val network = AppNetwork(context, store, fetchBridges = { list(3) })
        assertTrue(network.refreshBridges())
        assertEquals(listOf(bridge(3)), network.bridgeLines())
        // The next version of the app: its own list, or the old one if it came without any.
        store.fetchedBridgesVersion = BuildConfig.VERSION_CODE - 1
        val own = TorAssets.builtinBridges(context, "snowflake", "", newer = false)
        assertEquals(own.ifEmpty { listOf(bridge(3)) }, network.bridgeLines())
    }

    /** Tor connects, on this port. Returns how often the app asked for bridges. */
    private fun connected(answer: () -> String): Int {
        val ports = mutableListOf<Int?>()
        AppNetwork(context, store, fetchBridges = { ports += it; answer() }).refreshBridgesIfDue(9150)
        Thread.getAllStackTraces().keys.filter { it.name == "onebrowser-bridges" }.forEach { it.join(5_000) }
        assertTrue("only over Tor", ports.all { it == 9150 })
        return ports.size
    }

    @Test fun builtInBridgesRefreshOnceADayWhileInUse() {
        assertEquals("Tor is off", 0, connected { list(3) })
        store.torEnabled = true
        assertEquals("no bridges", 0, connected { list(3) })
        store.bridgeMode = BridgeMode.Custom
        assertEquals("their own", 0, connected { list(3) })
        store.bridgeMode = BridgeMode.Snowflake
        assertEquals(1, connected { list(3) })
        assertEquals(list(3), store.fetchedBridges)
        assertEquals("not twice a day", 0, connected { list(4) })
        store.bridgesAskedAt -= 86_400_000
        assertEquals(1, connected { error("offline") })
        assertEquals("the old ones stay", list(3), store.fetchedBridges)
        assertEquals("also after no answer", 0, connected { list(4) })
        store.bridgesAskedAt = System.currentTimeMillis() + 90 * 86_400_000L
        assertEquals("the clock was wrong", 1, connected { list(4) })
        assertEquals(list(4), store.fetchedBridges)
    }

    @Test fun nothingIsAskedBeforeTorConnects() {
        store.torEnabled = true
        store.bridgeMode = BridgeMode.Snowflake
        AppNetwork(context, store, fetchBridges = { error("asked") }).keepBridgesFresh()
        assertEquals(0L, store.bridgesAskedAt)
    }

    @Test fun groupsAreSavedAndBecomeEngineAliases() {
        val p = socks()
        store.add(listOf(p))
        val uk = TabGroup(name = "UK Streaming", colour = GroupColour.Pink, profileId = p.id)
        val work = TabGroup(name = "Work")
        store.addGroup(uk)
        store.addGroup(work)

        val again = CountryProfiles(context, PlainSealer(), "test_network")
        assertEquals(listOf(uk, work), again.groups.toList())
        assertEquals(p.id, again.profileFor(uk).id)
        assertEquals(CountryProfile.DIRECT_ID, again.profileFor(work).id)

        val aliases = JSONObject(again.engineConfig("tok", 0, presets, again.defaultProfileId)).getJSONObject("aliases")
        assertEquals(p.id, aliases.getString(uk.engineUser))
        assertEquals("app", aliases.getString(work.engineUser))
        assertEquals("group-${uk.id}", uk.engineUser)
    }

    @Test fun deletingAProfileMovesItsGroupsToTheDefault() {
        val p = socks()
        store.add(listOf(p))
        val g = TabGroup(name = "UK", profileId = p.id)
        store.addGroup(g)
        store.delete(p.id)
        assertNull(store.group(g.id)!!.profileId)
        store.updateGroup(store.group(g.id)!!.copy(name = "Renamed"))
        assertEquals("Renamed", store.group(g.id)!!.name)
        store.deleteGroup(g.id)
        assertTrue(store.groups.isEmpty())
        assertFalse(JSONObject(store.engineConfig("tok", 0, presets, null)).has("aliases"))
    }

    @Test fun aClosedDnsServiceIsReplaced() {
        store.dnsPresetId = "mullvad"
        assertEquals("quad9", CountryProfiles(context, PlainSealer(), "test_network").dnsPresetId)
        store.dnsPresetId = "mullvad-adblock"
        assertEquals("adguard", CountryProfiles(context, PlainSealer(), "test_network").dnsPresetId)
    }

    /** jtorctl cuts each line at its space and fails on one without. */
    @Test fun torSettingsWithoutAValueKeepTheirSpace() {
        assertEquals(listOf("ExitNodes ", "UseBridges 0"), TorManager.confLines(listOf("ExitNodes" to "", "UseBridges" to "0")))
    }

    @Test fun flags() {
        assertEquals("🇺🇸", CountryProfile.flag("us"))
        assertEquals("🌐", CountryProfile.flag(null))
        assertEquals("🌐", CountryProfile.flag("1A"))
    }
}

class DesktopModeTest {
    @Test fun turnsTheMobileUserAgentIntoADesktopOne() {
        val mobile = "Mozilla/5.0 (Linux; Android 15; Pixel 8 Build/AP3A; wv) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Version/4.0 Chrome/131.0.6778.135 Mobile Safari/537.36"
        val desktop = DesktopMode.desktopUserAgent(mobile)
        assertEquals(
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            desktop,
        )
        assertFalse(desktop.contains("Mobile"))
        assertFalse(desktop.contains("Android"))
        assertFalse(desktop.contains("wv"))
        assertNotEquals(mobile, desktop)
    }
}
