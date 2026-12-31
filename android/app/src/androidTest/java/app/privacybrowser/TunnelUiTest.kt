package app.privacybrowser

import android.util.Log
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.DownloadEntry
import app.privacybrowser.browser.TabManager
import java.net.HttpURLConnection
import java.net.URL
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Country profiles, Tor and private DNS in the real app, against the servers
 * in netcore/lab_test.go. tools/tunnels/android.sh starts those, prepares the
 * emulator and runs these one by one; without them the tests are skipped.
 *
 * The proof is what the servers saw, not what the app says: every connection
 * to a lab.test name is written down with the way it came. The profiles are
 * added and chosen through the app's own screens.
 */
@RunWith(AndroidJUnit4::class)
class TunnelUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    private class Seen(val kind: String, val exit: String, val host: String, val path: String, val note: String)
    private class Exit(val name: String, val country: String, val link: String, val key: String)

    private val problems = mutableListOf<String>()
    private lateinit var exits: List<Exit>

    @Before fun findTheLab() {
        assumeTrue("started by tools/tunnels/android.sh", InstrumentationRegistry.getArguments().getString("lab") != null)
        val array = JSONArray(control("/exits"))
        exits = (0 until array.length()).map(array::getJSONObject)
            .map { Exit(it.getString("name"), it.getString("country"), it.getString("link"), it.optString("key")) }
    }

    @After fun sayProblems() {
        if (problems.isNotEmpty()) throw AssertionError(problems.joinToString("\n", prefix = "\n"))
    }

    // region The lab

    private fun control(path: String): String {
        val c = URL("http://10.0.2.2:8900$path").openConnection(java.net.Proxy.NO_PROXY) as HttpURLConnection
        c.connectTimeout = 10_000
        c.readTimeout = 10_000
        return c.inputStream.bufferedReader().use { it.readText() }
    }

    private fun events(after: Int = 0): List<Seen> {
        val array = JSONArray(control("/events?after=$after"))
        return (0 until array.length()).map(array::getJSONObject).map {
            Seen(it.getString("kind"), it.optString("exit"), it.optString("host"), it.optString("path"), it.optString("note"))
        }
    }

    private fun now() = events().size

    private fun exit(name: String) = exits.first { it.name == name }

    private fun say(line: String) = Log.i("Tunnels", line)

    private fun check(ok: Boolean, what: String) {
        say((if (ok) "OK    " else "WRONG ") + what)
        if (!ok) problems += what
    }

    /** Everything that reached the lab for these names came through [through], and nobody asked the network's DNS. */
    private fun checkOnlyThrough(through: String?, after: Int, mark: String, what: String) {
        val seen = events(after)
        // WebView has no switch for names a page asks to look up ahead of time: a known gap in docs/plan.md.
        val (known, around) = seen.filter { mark in it.host && it.exit != through && it.kind != "doh" }
            .partition { it.kind == "dns" && it.host.startsWith("dnsprefetch-") }
        if (known.isNotEmpty()) say("KNOWN $what: the network's DNS is asked for ${known.first().host}, a name the page wants looked up ahead of time")
        check(around.isEmpty(), "$what: nothing goes around the profile" +
            around.distinctBy { it.kind + it.host }.joinToString("") { "\n        ${it.kind} ${it.exit} ${it.host} ${it.note}" })
        val udp = seen.filter { it.kind == "udp" }
        check(udp.isEmpty(), "$what: no WebRTC or QUIC packets" + udp.joinToString("") { " ${it.host}" })
    }

    private fun waitFor(seconds: Int, ok: () -> Boolean): Boolean {
        val end = System.currentTimeMillis() + seconds * 1000L
        while (System.currentTimeMillis() < end) {
            compose.waitForIdle()
            if (ok()) return true
            Thread.sleep(300)
        }
        return false
    }

    // endregion

    // region The app

    private val manager: TabManager
        get() {
            var found: TabManager? = null
            compose.activityRule.scenario.onActivity { activity ->
                found = MainActivity::class.java.getDeclaredField("tabs").apply { isAccessible = true }.get(activity) as TabManager
            }
            return found!!
        }

    private fun <T> onTab(read: (BrowserTab) -> T): T {
        val manager = manager
        var out: Result<T>? = null
        compose.runOnUiThread { out = Result.success(read(manager.selected!!)) }
        return out!!.getOrThrow()
    }

    private fun there(text: String, substring: Boolean = true) =
        compose.onAllNodesWithText(text, substring = substring).fetchSemanticsNodes().isNotEmpty()

    private fun tap(text: String, substring: Boolean = false) =
        compose.onAllNodesWithText(text, substring = substring).onFirst().performClick()

    private fun back() {
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private fun openMenu() = compose.onNodeWithContentDescription("Menu and settings").performClick()

    private fun openNetworkSettings() {
        openMenu()
        tap("Settings")
        compose.onNodeWithText("Country profiles, Tor and private DNS").performScrollTo().performClick()
        compose.waitForIdle()
    }

    private fun closeNetworkSettings() {
        back()
        back()
    }

    private fun field(label: String) = compose.onNode(hasSetTextAction() and hasText(label, substring = true))

    /** Pastes a link and saves it. With [test], first taps Test, which also shows an SSH server's key. */
    private fun addProfile(exit: Exit, test: Boolean) {
        compose.onNodeWithTag("addFromLink").performScrollTo().performClick()
        compose.onNodeWithTag("linkField").performTextInput(exit.link)
        tap("Next")
        compose.waitForIdle()
        if (exit.key.isNotEmpty()) field("Private key").performScrollTo().performTextInput(exit.key)
        if (test) {
            val works = "Works: 203.0.113.7 in "
            compose.onNodeWithText("Test").performScrollTo().performClick()
            waitFor(25) { there(works) || there("Trust this key") || there("server", true) && there("couldn't") }
            if (there("Trust this key")) {
                compose.onNodeWithText("Trust this key").performScrollTo().performClick()
                compose.waitForIdle()
                compose.onNodeWithText("Test").performScrollTo().performClick()
                waitFor(25) { there(works) }
            }
            check(there(works) && there(exit.country), "${exit.name}: Test says it works and is in ${exit.country}")
            if (!there(works)) say("      On screen: " + compose.onAllNodes(androidx.compose.ui.test.hasText("", substring = true)).fetchSemanticsNodes()
                .flatMap { it.config.getOrElseNullable(androidx.compose.ui.semantics.SemanticsProperties.Text) { null }.orEmpty() }.takeLast(12).joinToString(" | "))
        }
        compose.onNodeWithTag("saveProfile").performScrollTo().performClick()
        compose.waitForIdle()
    }

    private fun addProfiles(vararg names: String) {
        openNetworkSettings()
        names.forEach { addProfile(exit(it), test = false) }
        closeNetworkSettings()
    }

    private fun chooseProfile(name: String) {
        openMenu()
        tap("Country: ", substring = true)
        // The menu may still show the old name; the list comes last, and
        // under it the button for Tor countries.
        val nodes = compose.onAllNodes(
            androidx.compose.ui.test.hasText(name, substring = true) and !androidx.compose.ui.test.hasTestTag("chooseTorCountry"),
        )
        nodes[nodes.fetchSemanticsNodes().size - 1].performScrollTo().performClick()
        compose.waitForIdle()
    }

    private fun newTab() {
        openMenu()
        tap("New tab")
        compose.waitForIdle()
    }

    /** Types an address, as a person would. */
    private fun type(url: String) {
        val address = compose.onNode(hasSetTextAction())
        address.performClick()
        address.performTextReplacement(url)
        address.performImeAction()
        compose.waitForIdle()
    }

    private fun sawPage(host: String, after: Int) = events(after).firstOrNull { it.kind == "http" && it.host == host }

    private fun checkVisit(through: String, host: String, what: String, path: String = "/") {
        val start = now()
        type("https://$host$path")
        waitFor(20) { sawPage(host, start) != null || onTab { it.loadError } != null }
        val seen = sawPage(host, start)
        check(seen?.exit == through, "$what: the site is visited through $through" +
            if (seen?.exit == through) "" else ", not ${seen?.exit} (${onTab { it.loadError }})")
        if (through != "direct") checkOnlyThrough(through, start, host, what)
    }

    private fun checkRefused(host: String, what: String) {
        val start = now()
        type("https://$host/")
        val failed = waitFor(40) { onTab { it.loadError } != null }
        check(failed, "$what: the tab says the page can't be opened")
        val seen = events(start).filter { host in it.host }
        check(seen.isEmpty(), "$what: nothing reaches the site" + seen.joinToString("") { "\n        ${it.kind} ${it.exit} ${it.host}" })
    }

    // endregion

    /** Each kind of server, added from its link, tested with the app's button and used by a tab. */
    @Test fun t01_everyKindOfServer() {
        for (exit in exits) {
            runCatching {
                openNetworkSettings()
                addProfile(exit, test = true)
                closeNetworkSettings()
                chooseProfile(exit.name)
                checkVisit(exit.name, "shop-${exit.name}.lab.test", exit.name)
            }.onFailure {
                check(false, "${exit.name}: ${it.message?.lines()?.take(4)?.joinToString(" ")}")
                // Back to the page, for the next one.
                repeat(4) { if (compose.onAllNodesWithText("Default for new tabs").fetchSemanticsNodes().isNotEmpty() || there("Shields and privacy") || there("Port")) back() }
            }
        }
    }

    /** A server typed in by hand. */
    @Test fun t02_serverAddedByHand() {
        val uri = java.net.URI(exit("lab-socks5").link)
        openNetworkSettings()
        compose.onNodeWithText("Add server").performScrollTo().performClick()
        tap("SOCKS5 proxy")
        compose.onAllNodesWithText("Name").onFirst().performTextInput("By hand")
        field("Server address").performTextInput(uri.host)
        field("Port").performTextReplacement(uri.port.toString())
        field("User name").performTextInput("alice")
        field("Password").performTextInput("made-up-secret")
        compose.onNodeWithTag("saveProfile").performScrollTo().performClick()
        closeNetworkSettings()
        chooseProfile("By hand")
        checkVisit("lab-socks5", "byhand.lab.test", "A server typed in by hand")
    }

    /** Two tabs, two countries; switching; a site rule; then the tabs are left for the next test. */
    @Test fun t03_tabsSitesAndSwitching() {
        addProfiles("lab-socks5", "lab-tcp-reality", "lab-http")
        checkVisit("direct", "first.lab.test", "A tab without a profile")
        newTab()
        chooseProfile("lab-socks5")
        checkVisit("lab-socks5", "tabone.lab.test", "Tab one")
        newTab()
        chooseProfile("lab-tcp-reality")
        checkVisit("lab-tcp-reality", "tabtwo.lab.test", "Tab two")

        var start = now()
        chooseProfile("lab-http")
        waitFor(20) { sawPage("tabtwo.lab.test", start) != null }
        check(sawPage("tabtwo.lab.test", start)?.exit == "lab-http", "Switching reopens the page through the new profile")
        checkOnlyThrough("lab-http", start, "tabtwo", "Switching")

        openNetworkSettings()
        compose.onNodeWithText("Add site rule").performScrollTo().performClick()
        field("Site, like").performTextInput("ruled.lab.test")
        tap("Choose profile")
        compose.waitForIdle()
        val rows = compose.onAllNodesWithText("lab-tcp-reality", substring = true)
        rows[rows.fetchSemanticsNodes().size - 1].performClick()
        closeNetworkSettings()
        checkVisit("lab-tcp-reality", "ruled.lab.test", "A site with its own profile, in a tab with another")
        checkVisit("lab-http", "unruled.lab.test", "Another site in the same tab")
        newTab()
        checkVisit("lab-tcp-reality", "ruled.lab.test", "A site with its own profile, in a tab without one", "/again")
        start = now()
        checkVisit("lab-tcp-reality", "ruled.lab.test", "WebRTC on a site with its own profile", "/probe?id=ruleprobe")
        waitFor(20) { events(start).any { it.note == "finished" } }
        check(events(start).any { it.note == "rtc page is off" }, "WebRTC is off on a site with its own profile")
    }

    /** After the app was stopped: profiles, rules and the tabs' countries are still there. */
    @Test fun t04_afterARestart() {
        val tabs = manager.tabs.map { "${it.url} ${it.countryId?.let(manager.network.profiles::profile)?.name}" }
        say("Tabs after the restart: $tabs")
        check(tabs.any { "tabone" in it && "lab-socks5" in it }, "The first tab is back on its profile")
        check(manager.network.profiles.rules.any { it.site == "ruled.lab.test" }, "The site rule is still there")
        val early = events().filter { it.kind != "udp" && it.exit == "direct" && (it.host.startsWith("tabone") || it.host.startsWith("tabtwo") || it.host.startsWith("ruled")) }
        check(early.isEmpty(), "No restored tab opened its page directly")
        val index = manager.tabs.indexOfFirst { it.url?.contains("tabone") == true }
        if (index >= 0) {
            val start = now()
            compose.runOnUiThread { manager.select(manager.tabs[index]) }
            waitFor(20) { sawPage("tabone.lab.test", start) != null }
            check(sawPage("tabone.lab.test", start)?.exit == "lab-socks5", "Its page opens through its profile again")
        }
        newTab()
        chooseProfile("lab-http")
        checkVisit("lab-http", "restarted.lab.test", "A new tab after the restart")
    }

    /** Deleting a profile a tab is using. */
    @Test fun t05_deletingAProfile() {
        addProfiles("lab-socks5")
        chooseProfile("lab-socks5")
        checkVisit("lab-socks5", "deleted.lab.test", "Before deleting")
        val start = now()
        openNetworkSettings()
        compose.onNodeWithText("lab-socks5", substring = true).performScrollTo().performClick()
        compose.onNodeWithText("Delete profile").performScrollTo().performClick()
        closeNetworkSettings()
        Thread.sleep(5000)
        check(events(start).none { "deleted" in it.host }, "The open page doesn't load again with the real address by itself")
        check(onTab { it.loadError }?.contains("your own address") == true, "The tab says why: ${onTab { it.loadError }}")
    }

    private fun openProbe(id: String, through: String): Int {
        val start = now()
        type("https://probe-$id.lab.test/probe?id=$id")
        val finished = waitFor(45) { events(start).any { it.note == "finished" } }
        check(finished, "The page with every kind of request ran through $through")
        Thread.sleep(6000)
        val arrived = events(start).filter { it.kind == "http" && it.exit == through && "-$id." in it.host }.map { it.host.substringBefore("-") }.distinct()
        say("Arrived through $through: ${arrived.sorted()}")
        events(start).filter { it.note.startsWith("rtc") || "threw" in it.note }.map { it.note }.distinct().forEach { say("      $it") }
        return start
    }

    /** First without a profile, to show that the lab notices a leak; then with one. */
    @Test fun t06_leaks() {
        val open = openProbe("open", "direct")
        val seen = events(open)
        check(seen.any { it.kind == "dns" && it.host == "fetch-open.lab.test" }, "Without a profile, the lab sees DNS questions")
        check(seen.any { it.kind == "udp" && it.host == "stun" }, "Without a profile, the lab sees WebRTC")
        say("Seen directly: " + seen.filter { it.kind != "http" }.map { "${it.kind} ${it.host.substringBefore("-")}" }.distinct())

        // Its WebRTC would go on asking while the next tabs are tested.
        type("https://quiet.lab.test/")
        Thread.sleep(5_000)
        addProfiles("lab-socks5", "lab-tcp-reality")
        for (name in listOf("lab-socks5", "lab-tcp-reality")) {
            newTab()
            chooseProfile(name)
            val id = name.removePrefix("lab-").replace("-", "")
            val start = openProbe(id, name)
            checkOnlyThrough(name, start, "-$id.lab.test", "Every kind of request in a $name tab")
            check(events(start).any { it.note == "rtc page is off" } && events(start).any { it.note == "rtc frame is off" }, "$name: WebRTC is off in the page and in a new frame")
        }

        // A private tab with a profile.
        openMenu()
        tap("New private tab")
        chooseProfile("lab-socks5")
        val start = openProbe("private", "lab-socks5")
        checkOnlyThrough("lab-socks5", start, "-private.lab.test", "Every kind of request in a private tab")
    }

    private fun setRule(site: String, profile: String?) {
        val manager = manager
        compose.runOnUiThread {
            manager.network.profiles.setRule(site, manager.network.profiles.profiles.firstOrNull { it.name == profile }?.id)
            manager.applyNetworkChange()
        }
    }

    /** What a page does by itself, without a tap. */
    private fun script(js: String) {
        val manager = manager
        compose.runOnUiThread { manager.selected!!.webView.evaluateJavascript(js, null) }
    }

    /** A site with a rule takes its whole page along, however the tab got there. */
    @Test fun t12_aSiteRuleCoversThePage() {
        val through = "lab-tcp-reality"
        addProfiles("lab-socks5", through)
        for (site in listOf("probe-ruled", "probe-ruledprivate", "probe-ruledgroup", "gate-ruledjs", "gate-ruledform", "gate-ruledpost", "gate-ruledto")) setRule("$site.lab.test", through)
        checkVisit("direct", "first.lab.test", "A tab without a profile")
        var start = openProbe("ruled", through)
        checkOnlyThrough(through, start, "-ruled.lab.test", "Every kind of request of a site with a rule")
        check(events(start).none { it.note == "rtc page is on" || it.note == "rtc frame is on" }, "WebRTC is off there")

        start = now()
        script("location.href = 'https://signin-ruled.lab.test/'")
        waitFor(20) { sawPage("signin-ruled.lab.test", start) != null }
        checkOnlyThrough(through, start, "-ruled.lab.test", "The page sends the tab to a sign-in")
        check(sawPage("signin-ruled.lab.test", start)?.exit == through, "The sign-in page opens")

        compose.runOnUiThread { manager.goBack(manager.selected!!) }
        waitFor(10) { onTab { it.url }?.contains("probe-ruled") == true }
        compose.runOnUiThread { manager.goBack(manager.selected!!) }
        val back = waitFor(20) { onTab { it.url }?.contains("first.lab.test") == true && onTab { it.ruleId } == null }
        check(back, "Back goes to the page before the rule (${onTab { it.url }})")

        // The other ways to a site with a rule, from a tab without a profile.
        val ways = mapOf(
            "ruledjs" to "location.href = 'https://gate-ruledjs.lab.test/'",
            "ruledform" to "const f = document.createElement('form'); f.method = 'post'; f.action = 'https://gate-ruledform.lab.test/'; document.documentElement.append(f); f.submit()",
            "ruledpost" to "const f = document.createElement('form'); f.method = 'post'; f.action = 'https://hop.lab.test/redirect?post&to=' + encodeURIComponent('https://gate-ruledpost.lab.test/'); document.documentElement.append(f); f.submit()",
            "ruledto" to "location.href = 'https://hop.lab.test/redirect?to=' + encodeURIComponent('https://gate-ruledto.lab.test/')",
        )
        for ((id, way) in ways) {
            checkVisit("direct", "from-$id-start.lab.test", "Before $id")
            // The lab sees the page before the tab shows it, and a script would run in the one before.
            waitFor(10) { !onTab { it.isLoading } && onTab { it.pageUrl }?.contains("from-$id") == true }
            start = now()
            script(way)
            if (!waitFor(20) { sawPage("gate-$id.lab.test", start) != null }) say("      $id: at ${onTab { "${it.url}, rule ${it.ruleId}, ${it.loadError}" }}")
            check(sawPage("gate-$id.lab.test", start)?.exit == through && onTab { it.ruleId } != null, "$id: the tab moves to the rule's profile")
            checkOnlyThrough(through, start, "gate-$id.lab.test", id)
        }

        openMenu()
        tap("New private tab")
        checkVisit("direct", "private-start.lab.test", "A private tab without a profile")
        start = openProbe("ruledprivate", through)
        checkOnlyThrough(through, start, "-ruledprivate.lab.test", "A site with a rule in a private tab")
        checkVisit("direct", "private-end.lab.test", "The private tab, back on its own way")

        compose.runOnUiThread { manager.createGroup("Shop", app.privacybrowser.network.GroupColour.Teal, null) }
        start = openProbe("ruledgroup", through)
        checkOnlyThrough(through, start, "-ruledgroup.lab.test", "A site with a rule in a tab group")

        // The last rule for the profile goes while its page is open.
        start = now()
        manager.network.profiles.rules.map { it.site }.forEach { setRule(it, null) }
        Thread.sleep(5000)
        check(events(start).none { "ruledgroup" in it.host && it.exit == "direct" }, "The page doesn't load again with the real address by itself")
        check(onTab { it.loadError }?.contains("your own address") == true, "The tab says why: ${onTab { it.loadError }}")
    }

    /** With the server off, nothing loads, and nothing goes out another way. */
    @Test fun t07_serverStops() {
        addProfiles("lab-socks5", "lab-ws-tls", "lab-https")
        for (name in listOf("lab-socks5", "lab-ws-tls", "lab-https")) {
            newTab()
            chooseProfile(name)
            val id = "stop" + name.removePrefix("lab-").replace("-", "")
            openProbe(id, name)
            control("/stop?exit=$name")
            try {
                checkRefused("off-$id.lab.test", "$name is off")
                // The page again, from the cache or not.
                val start = now()
                type("https://probe-$id.lab.test/probe?id=$id")
                Thread.sleep(12_000)
                // A server that is stopping may still finish what is open.
                checkOnlyThrough(name, start, "-$id.lab.test", "$name is off, and its open page is reloaded")
            } finally {
                control("/start?exit=$name")
            }
            checkVisit(name, "on-$id.lab.test", "$name is on again")
        }
    }

    /** Downloads and redirects take the tab's way. */
    @Test fun t08_downloadsAndRedirects() {
        addProfiles("lab-http", "lab-grpc-tls")
        for (name in listOf("lab-http", "lab-grpc-tls")) {
            newTab()
            chooseProfile(name)
            val id = name.removePrefix("lab-").replace("-", "")
            checkVisit(name, "files-$id.lab.test", "$name")
            var start = now()
            type("https://files-$id.lab.test/file.bin")
            val done = waitFor(30) { manager.downloads.items.firstOrNull()?.state == DownloadEntry.State.Finished }
            check(done, "$name: a file downloads (${manager.downloads.items.firstOrNull()?.error})")
            say("      asked for ${events(start).count { it.path == "/file.bin" }} times")
            checkOnlyThrough(name, start, "-$id.lab.test", "$name: a download")

            start = now()
            type("https://files-$id.lab.test/redirect?to=https%3A%2F%2Ftarget-$id.lab.test%2F")
            waitFor(20) { sawPage("target-$id.lab.test", start) != null }
            check(sawPage("target-$id.lab.test", start)?.exit == name, "$name: a redirect to another site is followed")
            checkOnlyThrough(name, start, "-$id.lab.test", "$name: a redirect")

            control("/stop?exit=$name")
            try {
                start = now()
                val before = manager.downloads.items.size
                compose.runOnUiThread {
                    manager.downloads.start("https://files-$id.lab.test/file.bin?off", null, null, null, null, null, manager.network.proxyUser(manager.selected!!.countryId))
                }
                waitFor(40) { manager.downloads.items.size > before && manager.downloads.items[0].state == DownloadEntry.State.Failed }
                check(manager.downloads.items[0].state == DownloadEntry.State.Failed, "$name is off: a download fails")
                checkOnlyThrough(null, start, "files-$id", "$name is off: a download")
            } finally {
                control("/start?exit=$name")
            }
        }
    }

    /** Every private DNS service opens a page without a question to the network's DNS. Needs the internet. */
    @Test fun t09_privateDns() {
        val sites = listOf("example.com", "example.org", "example.net", "www.iana.org", "www.rfc-editor.org", "www.ietf.org", "www.w3.org")
        checkRealVisit("www.icann.org", "Without private DNS", plainQuestion = true)
        manager.network.engine.dnsPresets.filterNot { it.needsId }.forEachIndexed { i, preset ->
            openNetworkSettings()
            compose.onNodeWithText("Private DNS").performScrollTo().performClick()
            compose.onNodeWithText(preset.name, substring = false).performScrollTo().performClick()
            back()
            closeNetworkSettings()
            checkRealVisit(sites[i], preset.name, plainQuestion = false)
        }
        openNetworkSettings()
        compose.onNodeWithText("Private DNS").performScrollTo().performClick()
        compose.onNodeWithText("Custom DNS over HTTPS").performScrollTo().performClick()
        field("https://").performScrollTo().performTextInput("https://dns.lab.test/dns-query")
        compose.onNodeWithText("Save").performScrollTo().performClick()
        back()
        closeNetworkSettings()
        val start = now()
        type("https://owndns.lab.test/")
        waitFor(20) { sawPage("owndns.lab.test", start) != null }
        val seen = events(start).filter { it.host == "owndns.lab.test" }
        check(seen.any { it.kind == "http" } && seen.any { it.kind == "doh" } && seen.none { it.kind == "dns" }, "A custom address: only that server is asked (${seen.map { it.kind }.distinct()})")
    }

    private fun checkRealVisit(host: String, what: String, plainQuestion: Boolean) {
        val start = now()
        val loads = onTab { it.finishedLoads }
        type("https://$host/")
        waitFor(30) { onTab { it.loadError } != null || onTab { it.finishedLoads } > loads && onTab { it.title }.isNotEmpty() }
        val asked = events(start).any { it.kind == "dns" && it.host == host }
        check(onTab { it.loadError } == null && onTab { it.title }.isNotEmpty(), "$what: $host opens (${onTab { it.title }}, ${onTab { it.loadError }})")
        check(asked == plainQuestion, "$what: the network's DNS is ${if (plainQuestion) "" else "not "}asked for $host")
    }

    private fun text(): String {
        var out: String? = null
        val manager = manager
        compose.runOnUiThread { manager.selected!!.webView.evaluateJavascript("document.body ? document.body.innerText : ''") { out = it } }
        waitFor(5) { out != null }
        return runCatching { JSONArray("[$out]").getString(0) }.getOrDefault("")
    }

    /** What the Tor Project and a country lookup say about the tab's address. */
    private fun torAddress(what: String): Pair<String, String>? {
        var answer: JSONObject? = null
        // The site itself resets a connection now and then.
        for (attempt in 1..3) {
            type("https://check.torproject.org/api/ip")
            waitFor(60) { "IsTor" in text() || onTab { it.loadError } != null }
            answer = runCatching { JSONObject(text()) }.getOrNull()
            if (answer != null) break
            say("      $what: try $attempt: ${onTab { it.loadError }}")
        }
        if (answer == null) {
            check(false, "$what: check.torproject.org didn't answer (${onTab { it.loadError }})")
            return null
        }
        check(answer.optBoolean("IsTor"), "$what: the Tor Project says this is Tor")
        type("https://api.country.is/")
        waitFor(60) { "country" in text() || onTab { it.loadError } != null }
        // It says T1 for every Tor address, so RIPE is asked where that is.
        val ip = runCatching { JSONObject(text()) }.getOrNull()?.optString("ip").orEmpty()
        val ripe = countryOf(ip)
        val country = torCountry(ip) ?: ripe
        say("      $what: ${answer.optString("IP")}, then $ip in $country, $ripe says RIPE ${onTab { it.loadError } ?: ""}")
        return ip to country
    }

    /**
     * Where Tor's own country file puts an address, null if it isn't there.
     * Exits are chosen by that file, and RIPE's differs for some addresses.
     */
    private fun torCountry(ip: String): String? {
        val parts = ip.split(".").mapNotNull { it.toLongOrNull() }
        if (parts.size != 4) return null
        val number = parts.fold(0L) { sum, part -> sum * 256 + part }
        val app = androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().targetContext
        return app.assets.open("tor/geoip").bufferedReader().useLines { lines ->
            lines.filter { !it.startsWith("#") }.map { it.split(",") }
                .firstOrNull { it.size == 3 && number in it[0].toLong()..it[1].toLong() }?.get(2)
        }
    }

    private fun countryOf(ip: String): String = runCatching {
        val c = URL("https://stat.ripe.net/data/maxmind-geo-lite/data.json?resource=$ip").openConnection(java.net.Proxy.NO_PROXY) as HttpURLConnection
        val reply = c.inputStream.bufferedReader().use { it.readText() }
        Regex("\"country\": *\"([A-Z]{2})\"").find(reply)?.groupValues?.get(1) ?: reply.take(300)
    }.getOrElse { it.toString() }

    private fun waitForTor(seconds: Int): Boolean {
        val tor = manager.network.tor
        val from = System.currentTimeMillis()
        val ok = waitFor(seconds) { there("Connected", substring = false) }
        say("      Tor ${if (ok) "connected" else "didn't connect: ${tor.state} ${tor.problem}"} after ${(System.currentTimeMillis() - from) / 1000} s")
        return ok
    }

    private fun openTorSettings() {
        openNetworkSettings()
        compose.onAllNodesWithText("Tor").onFirst().performScrollTo().performClick()
        compose.waitForIdle()
    }

    private fun closeTorSettings() {
        back()
        closeNetworkSettings()
    }

    /** Makes a group and gives its first tab. */
    private fun group(name: String, profileId: String): app.privacybrowser.browser.BrowserTab {
        val manager = manager
        lateinit var tab: app.privacybrowser.browser.BrowserTab
        compose.runOnUiThread {
            manager.createGroup(name, app.privacybrowser.network.GroupColour.Teal, profileId)
            tab = manager.selected!!
        }
        compose.waitForIdle()
        return tab
    }

    private fun checkNothingOpens(what: String) {
        type("https://api.country.is/")
        waitFor(60) { "country" in text() || onTab { it.loadError } != null }
        val answer = runCatching { JSONObject(text()) }.getOrNull()
        check(answer == null, "$what: nothing opens (${answer ?: onTab { it.loadError }})")
    }

    /** The real Tor network, lightly: a handful of small pages. */
    @Test fun t10_torAndCountries() {
        val start = now()
        openTorSettings()
        compose.onNode(androidx.compose.ui.test.isToggleable()).performClick()
        check(waitForTor(240), "Tor connects")
        closeTorSettings()
        chooseProfile("Tor")
        torAddress("Tor")
        checkOnionStaysInTor()
        for (country in listOf("DE", "NL")) {
            openTorSettings()
            field("Country code, or empty").performTextReplacement(country)
            compose.onNodeWithText("Apply").performScrollTo().performClick()
            waitForTor(120)
            closeTorSettings()
            val place = torAddress("Exit country $country")
            if (place != null) check(place.second == country, "Exit country $country: a site sees ${place.second}")
        }
        val before = torAddress("Before a new address")
        openTorSettings()
        compose.onNodeWithText("New Tor address").performScrollTo().performClick()
        closeTorSettings()
        Thread.sleep(12_000)
        val after = torAddress("After a new address")
        check(before != null && after != null && before.first != after.first, "New Tor address: ${before?.first} becomes ${after?.first}")
        check(after?.second == "NL", "The exit country stays NL after a new address: ${after?.second}")
        // Two groups in two countries at the same time, whatever the setting
        // for all of Tor says (NL now).
        val groups = listOf("DE", "SE").associateWith { code -> group("Group $code", "tor-${code.lowercase()}") }
        for (code in listOf("DE", "SE", "DE")) {
            compose.runOnUiThread { manager.select(groups.getValue(code)) }
            compose.waitForIdle()
            val place = torAddress("Group in $code")
            check(place?.second == code, "Group in $code: a site sees ${place?.second}")
        }
        // Antarctica has no exit, so nothing may open.
        group("Antarctica", "tor-aq")
        checkNothingOpens("Group in a country without exits")
        compose.runOnUiThread {
            manager.network.profiles.torEnabled = false
            manager.applyNetworkChange()
            manager.select(groups.getValue("DE"))
        }
        compose.waitForIdle()
        checkNothingOpens("Group in DE with Tor off")
        compose.runOnUiThread {
            manager.network.profiles.torEnabled = true
            manager.applyNetworkChange()
        }
        val asked = events(start).filter { it.kind == "dns" && ("torproject" in it.host || "country.is" in it.host) }
        check(asked.isEmpty(), "The network's DNS isn't asked for sites opened with Tor" + asked.joinToString("") { " ${it.host}" })
        checkOnionStaysInTor()
    }

    /** How a profile has been doing, with the engine's last error. */
    private fun engineSays(id: String): String {
        val network = manager.network.engine
        val engine = network.javaClass.getDeclaredField("engine").apply { isAccessible = true }.get(network) as onecore.Engine
        return engine.profileStatus(id)
    }

    private fun checkOnionStaysInTor() {
        val onion = "2gzyxa5ihm7nsggfxnu52rck2vv4rvmdlkiu3zzui5du4xyclen53wid.onion"
        val start = now()
        // It has no https, so the app first says so and offers http. Finding an
        // onion site can take a Tor that just started over a minute: two tries.
        val from = System.currentTimeMillis()
        fun opened() = onTab { it.title }.contains("Tor Project")
        for (attempt in 1..2) {
            type("http://$onion/")
            waitFor(95) { opened() || onTab { it.insecureFallback } != null || onTab { it.loadError } != null }
            if (onTab { it.insecureFallback } != null) tap("Continue to site")
            if (waitFor(95) { opened() || onTab { it.loadError } != null } && opened()) break
        }
        check(onTab { it.title }.contains("Tor Project"), "The Tor Project's onion site opens after ${(System.currentTimeMillis() - from) / 1000} s" +
            " (${onTab { it.title }} ${onTab { it.loadError }} ${engineSays("tor")})")
        check(events(start).none { it.kind == "dns" && it.host.endsWith(".onion") }, "The network's DNS never hears an onion name")
    }

    @Test fun t11_snowflake() = bridge("Snowflake (built-in)")
    @Test fun t12_webTunnel() = bridge("WebTunnel (built-in)")

    private fun bridge(name: String) {
        openTorSettings()
        compose.onNodeWithText(name).performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNode(androidx.compose.ui.test.isToggleable()).performScrollTo().performClick()
        val ok = waitForTor(if (manager.network.tor.state is app.privacybrowser.network.TorManager.State.Failed) 5 else 300)
        val state = manager.network.tor.state
        if (state is app.privacybrowser.network.TorManager.State.Failed && "no built-in bridges" in state.message) {
            // The Tor Project's list has had no WebTunnel bridges: a known gap in docs/plan.md.
            say("KNOWN $name: ${state.message}")
        } else {
            check(ok, "$name: Tor connects (${manager.network.tor.problem})")
        }
        closeTorSettings()
        if (!ok) return
        chooseProfile("Tor")
        torAddress(name)
    }
}
