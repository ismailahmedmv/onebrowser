package app.privacybrowser

import androidx.test.core.app.ApplicationProvider
import app.privacybrowser.blocking.ListKeys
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

    private val manifest = """{"format": 1, "built": "2026-12-26T10:00:00Z", "switches": {"videoAds": false}, "files": {}}"""
    private val signer = SignedList()

    @Test fun changedSwitchesAreReportedOnceADay() {
        val asked = mutableListOf<String>()
        val lists = ListUpdater(context, signer.keys) { _, url, dest ->
            asked += url
            File(dest).writeText(signer.sign(manifest))
        }
        assertEquals(ListUpdater.Changes(lists = false, switches = true), lists.updateIfDue())
        assertFalse(lists.switches.isOn(RemoteSwitches.VIDEO_ADS))
        assertEquals(ListUpdater.Changes(), lists.updateIfDue())
        assertEquals(ListUpdater.BASE + "manifest.signed", asked.single())
        val tomorrow = System.currentTimeMillis() + ListUpdater.INTERVAL_MS + 1
        assertEquals("the same switches again", ListUpdater.Changes(), lists.updateIfDue(tomorrow))
        assertEquals(2, asked.size)
    }

    @Test fun switchesCountWhenAListFailsToDownload() {
        var tries = 0
        val lists = ListUpdater(context, signer.keys) { id, _, dest ->
            tries++
            if (id != "lists-manifest") error("offline")
            File(dest).writeText(signer.sign(manifest.replace("\"files\": {}", "\"files\": {\"android/filters.txt\": {\"sha256\": \"00\"}}")))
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

    /** What a check a day later makes of [file]: the switches that are off after it. */
    private fun afterReading(file: String, day: Int, keys: ListKeys = signer.keys): Set<String> {
        val lists = ListUpdater(context, keys) { _, _, dest -> File(dest).writeText(file) }
        lists.updateIfDue(System.currentTimeMillis() + day * (ListUpdater.INTERVAL_MS + 1))
        return lists.switches.off
    }

    @Test fun onlyASignedManifestThatIsntOlderCounts() {
        val none = emptySet<String>()
        assertEquals("not signed", none, afterReading(manifest, 0))
        assertEquals("signed with another key", none, afterReading(SignedList().sign(manifest), 0))
        assertEquals("no date", none, afterReading(signer.sign(manifest.replace("built", "made")), 0))
        assertEquals("not a date", none, afterReading(signer.sign(manifest.replace("2026-12-26T10:00:00Z", "soon")), 0))
        assertEquals(setOf("videoAds"), afterReading(signer.sign(manifest), 0))

        val older = manifest.replace("12-26", "12-25").replace("videoAds", "youtube")
        assertEquals("older", setOf("videoAds"), afterReading(signer.sign(older), 1))
        val newer = manifest.replace("12-26", "12-27").replace("videoAds", "fingerprint")
        assertEquals("newer", setOf("fingerprint"), afterReading(signer.sign(newer), 1))
        assertEquals("the one before is old now", setOf("fingerprint"), afterReading(signer.sign(manifest), 2))
    }

    @Test fun withoutAKeyNothingIsDownloaded() {
        val old = File(context.filesDir, "lists/set-1/android/filters.txt").apply { parentFile!!.mkdirs(); writeText("unsigned") }
        val lists = ListUpdater(context, ListKeys(listOf("# no key yet"))) { _, _, _ -> error("asked") }
        assertEquals(ListUpdater.Changes(), lists.updateIfDue())
        assertFalse("lists from before signing are gone", old.exists())
    }
}
