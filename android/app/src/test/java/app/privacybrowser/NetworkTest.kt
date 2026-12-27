package app.privacybrowser

import android.content.Context
import androidx.test.core.app.ApplicationProvider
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
        // A rule to Tor counts only while Tor is on, as in the engine's config.
        store.setRule("bbc.co.uk", CountryProfile.TOR_ID)
        assertFalse(network.mayUseProxy(null, null))
        store.torEnabled = true
        assertTrue(network.mayUseProxy(null, null))
        store.torEnabled = false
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

    /** Through jtorctl itself, which fails on a name without a value. */
    @Test fun torTakesSettingsWithoutAValue() {
        val sent = java.io.ByteArrayOutputStream()
        val answer = java.io.PipedOutputStream()
        val input = java.io.PipedInputStream(answer)
        val output = object : java.io.OutputStream() {
            override fun write(b: Int) {
                sent.write(b)
                if (b == '\n'.code) {
                    answer.write("250 OK\r\n".toByteArray())
                    answer.flush()
                }
            }
        }
        val tor = net.freehaven.tor.control.TorControlConnection(input, output)
        tor.launchThread(true)
        tor.setConf(TorManager.confLines(listOf("ExitNodes" to "", "UseBridges" to "0")))
        assertEquals("SETCONF ExitNodes=\"\" UseBridges=\"0\"", sent.toString().trim())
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
