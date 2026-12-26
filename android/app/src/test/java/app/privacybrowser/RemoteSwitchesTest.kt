package app.privacybrowser

import androidx.test.core.app.ApplicationProvider
import app.privacybrowser.blocking.ListUpdater
import app.privacybrowser.blocking.RemoteSwitches
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class RemoteSwitchesTest {
    private val context get() = ApplicationProvider.getApplicationContext<android.content.Context>()

    @Test fun everythingIsOnUntilAManifestTurnsItOff() {
        val switches = RemoteSwitches(context)
        switches.save(emptyMap())
        assertTrue(switches.isOn(RemoteSwitches.YOUTUBE))
        switches.save(mapOf(RemoteSwitches.YOUTUBE to false, RemoteSwitches.FINGERPRINT to true))
        assertFalse(switches.isOn(RemoteSwitches.YOUTUBE))
        assertTrue(switches.isOn(RemoteSwitches.FINGERPRINT))
        assertTrue(switches.isOn("somethingNew"))
        assertEquals(setOf(RemoteSwitches.YOUTUBE), switches.off)
        // The general video ad script has its own switch.
        assertTrue(switches.isOn(RemoteSwitches.VIDEO_ADS))
        // A later manifest without the switch turns the feature back on.
        switches.save(emptyMap())
        assertTrue(RemoteSwitches(context).isOn(RemoteSwitches.YOUTUBE))
    }

    private val manifest = """{"format": 1, "switches": {"videoAds": false}, "files": {}}"""

    @Test fun changedSwitchesAreReportedOnceADay() {
        val asked = mutableListOf<String>()
        val lists = ListUpdater(context) { _, url, dest ->
            asked += url
            File(dest).writeText(manifest)
        }
        assertEquals(ListUpdater.Changes(lists = false, switches = true), lists.updateIfDue())
        assertFalse(lists.switches.isOn(RemoteSwitches.VIDEO_ADS))
        assertEquals(ListUpdater.Changes(), lists.updateIfDue())
        assertEquals(1, asked.size)
        val tomorrow = System.currentTimeMillis() + ListUpdater.INTERVAL_MS + 1
        assertEquals("the same switches again", ListUpdater.Changes(), lists.updateIfDue(tomorrow))
        assertEquals(2, asked.size)
    }

    @Test fun switchesCountWhenAListFailsToDownload() {
        var tries = 0
        val lists = ListUpdater(context) { id, _, dest ->
            tries++
            if (id != "lists-manifest") error("offline")
            File(dest).writeText(manifest.replace("\"files\": {}", "\"files\": {\"android/filters.txt\": {\"sha256\": \"00\"}}"))
        }
        val now = System.currentTimeMillis()
        assertEquals(ListUpdater.Changes(lists = false, switches = true), lists.updateIfDue(now))
        assertEquals(2, tries)
        // It isn't asked again each time the app comes on screen, but it is within the day.
        lists.updateIfDue(now + 60_000)
        assertEquals(2, tries)
        lists.updateIfDue(now + 2 * 3_600_000)
        assertEquals(4, tries)
    }
}
