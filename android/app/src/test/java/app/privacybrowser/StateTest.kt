package app.privacybrowser

import android.app.role.RoleManager
import android.content.Context
import android.content.ContextWrapper
import android.os.Looper
import android.provider.Settings
import androidx.test.core.app.ApplicationProvider
import app.privacybrowser.blocking.Blocker
import app.privacybrowser.blocking.ListStore
import app.privacybrowser.blocking.ListUpdater
import app.privacybrowser.settings.AppSettings
import app.privacybrowser.settings.DefaultBrowser
import app.privacybrowser.settings.SearchEngine
import java.io.File
import java.time.Duration
import java.util.concurrent.CountDownLatch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private val context: Context get() = ApplicationProvider.getApplicationContext()

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AppSettingsTest {
    @Test fun privacyDefaultsAreOn() {
        val settings = AppSettings(context)
        assertEquals(SearchEngine.DuckDuckGo, settings.searchEngine)
        assertTrue(settings.blockTrackers)
        assertTrue(settings.blockTrackersNow)
        assertTrue(settings.blockPopups)
        assertTrue(settings.cleanTrackingLinks)
        assertTrue(settings.httpsOnly)
        assertEquals(emptyList<String>(), settings.shieldsDownSites)
        assertEquals(0, settings.totalBlocked)
    }

    @Test fun shieldsPerSite() {
        val settings = AppSettings(context)
        assertTrue(settings.shieldsUp(null, isPrivate = false))
        settings.setShields(false, "WWW.Example.com", isPrivate = false)
        assertEquals(listOf("example.com"), settings.shieldsDownSites)
        assertFalse(settings.shieldsUp("www.example.com", isPrivate = false))
        assertFalse(settings.shieldsUpNow("example.com", isPrivate = false))
        assertTrue(settings.shieldsUp("other.com", isPrivate = false))

        settings.setShields(true, "example.com", isPrivate = false)
        assertTrue(settings.shieldsUp("example.com", isPrivate = false))
        assertTrue(settings.shieldsUpNow("example.com", isPrivate = false))
        assertEquals(emptyList<String>(), settings.shieldsDownSites)
    }

    @Test fun privateChoicesAreNeverSaved() {
        val settings = AppSettings(context)
        settings.setShields(false, "normal.example", isPrivate = false)
        settings.setShields(false, "www.secret.example", isPrivate = true)
        settings.setShields(true, "normal.example", isPrivate = true)
        settings.setPopupsAllowed(true, "secret.example", isPrivate = true)

        assertFalse(settings.shieldsUp("secret.example", isPrivate = true))
        assertFalse(settings.shieldsUpNow("secret.example", isPrivate = true))
        assertTrue(settings.shieldsUpNow("normal.example", isPrivate = true))
        assertTrue(settings.popupsAllowed("www.secret.example", isPrivate = true))
        assertFalse(settings.popupsBlocked("secret.example", isPrivate = true))

        // Normal tabs, the list in Settings and the saved file know nothing about it.
        assertTrue(settings.shieldsUpNow("secret.example", isPrivate = false))
        assertTrue(settings.popupsBlocked("secret.example", isPrivate = false))
        assertFalse(settings.shieldsUp("normal.example", isPrivate = false))
        assertEquals(listOf("normal.example"), settings.shieldsDownSites)
        assertFalse(context.getSharedPreferences("coral_settings", 0).all.toString().contains("secret"))

        settings.forgetPrivateChoices()
        assertTrue(settings.shieldsUp("secret.example", isPrivate = true))
        assertFalse(settings.shieldsUpNow("normal.example", isPrivate = true))
        assertTrue(settings.popupsBlocked("secret.example", isPrivate = true))
    }

    @Test fun aChosenGoogleStays() {
        AppSettings(context).searchEngine = SearchEngine.Google
        assertEquals(SearchEngine.Google, AppSettings(context).searchEngine)
    }

    @Test fun strongerVideoAdsIsOffForEverybodyAtFirst() {
        val prefs = context.getSharedPreferences("coral_settings", 0)
        prefs.edit().putBoolean("blockYouTubeAds", true).putBoolean("blockVideoAds", true).commit()
        assertFalse(AppSettings(context).strongerVideoAds)
        AppSettings(context).strongerVideoAds = true
        assertTrue(AppSettings(context).strongerVideoAds)
    }

    @Test fun videoAdsTakesItsFirstValueFromTheOldSetting() {
        val prefs = context.getSharedPreferences("coral_settings", 0)
        assertTrue(AppSettings(context).blockVideoAds)
        prefs.edit().putBoolean("blockYouTubeAds", false).commit()
        assertFalse(AppSettings(context).blockVideoAds)
        AppSettings(context).blockVideoAds = true
        assertTrue(AppSettings(context).blockVideoAds)
        assertTrue(prefs.getBoolean("blockVideoAds", false))
    }

    @Test fun theOldCrashReportChoiceIsForgotten() {
        val prefs = context.getSharedPreferences("coral_settings", 0)
        prefs.edit().putBoolean("sendCrashReports", true).commit()
        val left = listOf(File(context.filesDir, "INSTALLATION"), File(context.cacheDir, "sentry/1/report"))
        left.forEach { it.parentFile!!.mkdirs(); it.writeText("x") }
        AppSettings(context)
        assertFalse(prefs.contains("sendCrashReports"))
        left.forEach { assertFalse(it.path, it.exists()) }
    }

    @Test fun settingsAreSaved() {
        val settings = AppSettings(context)
        settings.searchEngine = SearchEngine.Ecosia
        settings.httpsOnly = false
        settings.blockTrackers = false
        settings.setShields(false, "b.com", isPrivate = false)
        settings.setShields(false, "a.com", isPrivate = false)
        settings.addBlocked(12)

        val reloaded = AppSettings(context)
        assertEquals(SearchEngine.Ecosia, reloaded.searchEngine)
        assertFalse(reloaded.httpsOnly)
        assertFalse(reloaded.blockTrackersNow)
        assertEquals(listOf("a.com", "b.com"), reloaded.shieldsDownSites)
        assertEquals(12, reloaded.totalBlocked)
    }
}

@RunWith(RobolectricTestRunner::class)
class DefaultBrowserTest {
    private val roles get() = shadowOf(context.getSystemService(RoleManager::class.java))

    @Config(sdk = [35])
    @Test fun asksThroughAndroidsRole() {
        assertFalse(DefaultBrowser.isOneBrowser(context))
        assertEquals("the phone has no such role", Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS, DefaultBrowser.chooser(context, ask = true).action)
        roles.addAvailableRole(RoleManager.ROLE_BROWSER)
        assertEquals("android.app.role.action.REQUEST_ROLE", DefaultBrowser.chooser(context, ask = true).action)
        assertEquals(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS, DefaultBrowser.chooser(context, ask = false).action)
        roles.addHeldRole(RoleManager.ROLE_BROWSER)
        assertTrue(DefaultBrowser.isOneBrowser(context))
        assertEquals("to change it back", Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS, DefaultBrowser.chooser(context, ask = true).action)
    }

    @Config(sdk = [28])
    @Test fun olderPhonesOpenTheDefaultAppsSettings() {
        assertTrue("the only app here that opens links", DefaultBrowser.isOneBrowser(context))
        assertEquals(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS, DefaultBrowser.chooser(context, ask = true).action)
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BlockerTest {
    private fun loadedBlocker(): Blocker {
        val blocker = Blocker()
        blocker.load(context)
        val deadline = System.currentTimeMillis() + 5_000
        while (blocker.domainCount == 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        return blocker
    }

    @Test fun bundledListLoads() {
        assertTrue(loadedBlocker().domainCount > 100)
    }

    @Test fun isListedMatchesParentDomains() {
        val blocker = loadedBlocker()
        assertTrue(blocker.isListed("doubleclick.net"))
        assertTrue(blocker.isListed("stats.g.DoubleClick.net"))
        assertTrue(blocker.isListed("www.google-analytics.com"))
        assertFalse(blocker.isListed("example.com"))
        assertFalse(blocker.isListed("net"))
        assertFalse(blocker.isListed("notdoubleclick.net"))
    }

    @Test fun bundledListIsClean() {
        val domains = bundledDomains()
        assertEquals("duplicate domains", domains.size, domains.toSet().size)
        domains.forEach { assertEquals(it, it.lowercase(), it) }
    }

    /** Android and iPhone should block the same domains. */
    @Test fun sameListAsIos() {
        val ios = File("../../ios/PrivacyBrowser/Resources/blocklist-domains.txt")
        assumeTrue("iOS project isn't next to this checkout", ios.exists())
        val iosDomains = ios.readLines().map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }.toSet()
        assertEquals(iosDomains, bundledDomains().toSet())
    }

    /** The domain rules in filters.txt: "D" for any party, "T" for third party only. */
    private fun bundledDomains(): List<String> = context.assets.open("filters.txt").bufferedReader().readLines()
        .filter { it.startsWith("D\t") || it.startsWith("T\t") }.map { it.substring(2) }

    private fun download(filters: String?, cosmetic: String?) {
        File(context.filesDir, "signed-lists").deleteRecursively()
        val files = listOfNotNull(filters?.let { ListStore.FILTERS to it }, cosmetic?.let { ListStore.COSMETIC to it }).toMap()
        val source = File(context.cacheDir, "source").apply { mkdirs() }
        ListStore.of(context).install(files.mapValues { (_, text) -> sha(source, text) }) { name ->
            File(source, "file").apply { writeText(files.getValue(name)) }
        }
    }

    private fun sha(folder: File, text: String) = ListUpdater.sha256(File(folder, "sum").apply { writeText(text) })

    private val filters = "D\tonly-in-the-update.example\nB\t2047\t0\t\t\t/ad.js\n"
    private val cosmetic = "G\t.only-in-the-update\n"

    @Test fun downloadedPairIsUsed() {
        download(filters, cosmetic)
        val blocker = loadedBlocker()
        assertEquals(1, blocker.domainCount)
        assertTrue(blocker.isListed("only-in-the-update.example"))
        assertTrue(blocker.styleSheet("https://news.example/", "news.example").contains(".only-in-the-update"))
    }

    @Test fun badDownloadsFallBackToTheBundledPair() {
        listOf(
            filters to null,
            null to cosmetic,
            filters to "",
            "" to cosmetic,
            "<html>Not found</html>" to cosmetic,
            filters to "<html>Not found</html>",
            // Breaks the parser.
            "D\nB\t1\n" to cosmetic,
        ).forEach { (f, c) ->
            download(f, c)
            val blocker = loadedBlocker()
            assertTrue("$f / $c", blocker.isListed("doubleclick.net"))
            assertFalse("$f / $c", blocker.isListed("only-in-the-update.example"))
            // Both from the app, never half and half.
            assertFalse("$f / $c", blocker.styleSheet("https://news.example/", "news.example").contains(".only-in-the-update"))
        }
    }

    @Test fun firstPageWaitsForTheRules() {
        val blocker = Blocker()
        var opened = false
        blocker.whenReady { opened = true }
        assertTrue("nothing is loading, so nothing to wait for", opened)

        opened = false
        blocker.load(context)
        blocker.whenReady { opened = true }
        assertFalse(opened)
        val deadline = System.currentTimeMillis() + 5_000
        while (!opened && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertTrue(opened)
        assertTrue(blocker.isListed("doubleclick.net"))
        opened = false
        blocker.whenReady { opened = true }
        assertTrue("no more waiting", opened)
    }

    @Test fun firstPageWaitsThreeSecondsAtMost() {
        val busy = CountDownLatch(1)
        Blocker().load(object : ContextWrapper(context) {
            override fun getApplicationContext(): Context = this
            override fun getFilesDir(): File {
                busy.await()
                return super.getFilesDir()
            }
        })
        try {
            // The lists load one at a time, so this one is stuck behind the first.
            val blocker = Blocker()
            blocker.load(context)
            var opened = false
            blocker.whenReady { opened = true }
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(2_900))
            assertFalse(opened)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(200))
            assertTrue(opened)
        } finally {
            busy.countDown()
        }
    }

    @Test fun reloadsAfterAnUpdate() {
        val blocker = loadedBlocker()
        assertFalse(blocker.isListed("only-in-the-update.example"))
        download(filters, cosmetic)
        blocker.load(context)
        val deadline = System.currentTimeMillis() + 5_000
        while (blocker.domainCount != 1 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertTrue(blocker.isListed("only-in-the-update.example"))
        assertFalse(blocker.isListed("doubleclick.net"))
    }
}
