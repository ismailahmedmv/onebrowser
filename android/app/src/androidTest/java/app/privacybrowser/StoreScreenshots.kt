package app.privacybrowser

import android.accessibilityservice.AccessibilityService
import android.graphics.Bitmap
import android.view.WindowManager
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.TabManager
import app.privacybrowser.network.CountryProfile
import app.privacybrowser.network.GroupColour
import app.privacybrowser.network.ProfileKind
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Takes the phone screenshots for Google Play. tools/screenshots/android.sh
 * prepares the emulator, serves the made-up websites and runs this; without
 * it, it is skipped. The screens are the app's own, untouched. Only the
 * websites and the names of the servers are made up.
 */
@RunWith(AndroidJUnit4::class)
class StoreScreenshots {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    private val manager: TabManager
        get() {
            var found: TabManager? = null
            compose.activityRule.scenario.onActivity { activity ->
                found = MainActivity::class.java.getDeclaredField("tabs").apply { isAccessible = true }.get(activity) as TabManager
            }
            return found!!
        }

    @Before fun onlyForTheStore() {
        assumeTrue("started by tools/screenshots/android.sh", InstrumentationRegistry.getArguments().getString("shots") != null)
    }

    private fun waitFor(what: String, ok: () -> Boolean) {
        val end = System.currentTimeMillis() + 60_000
        while (System.currentTimeMillis() < end) {
            compose.waitForIdle()
            if (compose.runOnUiThread(ok)) return
            Thread.sleep(200)
        }
        throw AssertionError("Waited a minute for $what")
    }

    private fun <T> onApp(block: (TabManager) -> T): T {
        val manager = manager
        return compose.runOnUiThread { block(manager) }
    }

    /** Waits until the tab on screen shows its page with everything on it blocked, and keeps its picture for the tab list. */
    private fun finish(tab: BrowserTab) {
        try {
            waitFor("${tab.url}") { tab.finishedLoads > 0 && !tab.isLoading }
        } catch (e: AssertionError) {
            throw AssertionError("${e.message}: ${tab.progress}%, ${tab.finishedLoads} loads, ${tab.loadError}, ${manager.network.engine.state}")
        }
        assertEquals("problem with ${tab.url}", null, tab.loadError)
        waitFor("the ads on ${tab.url} to be blocked") { tab.blockedCount >= REQUESTS }
        Thread.sleep(1500)
        onApp { it.capturePreview(tab) }
    }

    private fun shoot(name: String) {
        compose.waitForIdle()
        Thread.sleep(1500)
        val picture = checkNotNull(instrumentation.uiAutomation.takeScreenshot()) { "no picture of $name" }
        assertEquals("width", 1080, picture.width)
        assertEquals("height", 1920, picture.height)
        val folder = File(instrumentation.targetContext.filesDir, "shots").apply { mkdirs() }
        File(folder, "$name.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    /** The phone's own Back, which goes to whatever is on top. */
    private fun back() {
        instrumentation.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
        Thread.sleep(1000)
        compose.waitForIdle()
    }

    private fun tap(text: String) = compose.onAllNodesWithText(text).onFirst().performClick()

    private fun openMenu() = compose.onNodeWithContentDescription("Menu and settings").performClick()

    private fun server(kind: ProfileKind, name: String, country: String, host: String, port: Int) =
        CountryProfile.new(kind, name, host, port).copyWith { put("country", country) }

    @Test fun phone() {
        waitFor("the block list") { manager.blocker.domainCount > 0 }

        // 1: a page, and what was blocked on it.
        val article = onApp { app -> app.selected!!.also { app.load(it, "https://tidelines.example/") } }
        finish(article)
        waitFor("the message about blocking") {
            compose.onAllNodesWithText("$REQUESTS trackers and ads blocked.").fetchSemanticsNodes().isNotEmpty()
        }
        shoot("1-page")

        // 2: Shields.
        compose.onNode(hasContentDescription("Shields on", substring = true)).performClick()
        compose.onNodeWithText("$REQUESTS blocked here").performTouchInput { swipeUp(startY = bottom, endY = -900f) }
        shoot("2-shields")
        // Not Back, which only makes the sheet smaller.
        tap("Done")
        waitFor("Shields to close") {
            compose.onAllNodesWithText("$REQUESTS blocked here").fetchSemanticsNodes().isEmpty()
        }

        // 3: tabs and groups. One group goes through a real SOCKS5 server on this computer.
        val london = server(ProfileKind.Socks5, "London server", "GB", "london.my-servers.example", 1080)
        onApp { app ->
            app.network.profiles.add(
                listOf(
                    london,
                    server(ProfileKind.Https, "Singapore server", "SG", "singapore.my-servers.example", 443),
                    server(ProfileKind.Http, "Office", "DE", "office.my-servers.example", 8080),
                ),
            )
            app.applyNetworkChange()
        }
        finish(onApp { it.newTab("https://harbourkitchen.example/") })
        val group = onApp { app ->
            app.createGroup("Weekend", GroupColour.Orange, london.id)
            app.network.profiles.groups.single()
        }
        val birds = onApp { app -> app.selected!!.also { app.load(it, "https://fieldnotes.example/") } }
        finish(birds)
        finish(onApp { it.newTab("https://townlibrary.example/", groupId = group.id) })
        onApp { it.select(article) }
        compose.onNode(hasContentDescription("Shields on", substring = true)).assertExists()
        // The number in the square: every open tab.
        tap("4")
        shoot("3-tabs")
        back()

        // 4: the servers.
        openMenu()
        tap("Settings")
        compose.onNodeWithText("Country profiles, Tor and private DNS").performScrollTo().performClick()
        shoot("4-country-profiles")
        back()
        back()

        // 5: a page through one of them, with the choice open.
        val abroad = onApp { it.newTab("https://harbourkitchen.example/", countryId = london.id) }
        finish(abroad)
        openMenu()
        tap("Country: ${london.flag} London server")
        shoot("5-choose-country")
        tap("Close")

        // 6: reader view.
        onApp { it.select(article) }
        openMenu()
        compose.onNodeWithText("Reader view").performScrollTo().performClick()
        waitFor("reader view") { article.isReader && !article.isLoading }
        shoot("6-reader")

        // 7: a private tab. The app keeps these out of screenshots, so this lifts that for this picture only.
        openMenu()
        tap("New private tab")
        compose.waitForIdle()
        compose.activityRule.scenario.onActivity {
            assertTrue("private tabs must stay out of screenshots",
                it.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            it.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        shoot("7-private-tab")
    }

    private companion object {
        /** How many ads and trackers each page of tools/screenshots/sites.py asks for. */
        const val REQUESTS = 7
    }
}
