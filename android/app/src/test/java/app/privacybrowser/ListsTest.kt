package app.privacybrowser

import app.privacybrowser.blocking.ListKeys
import app.privacybrowser.blocking.ListStore
import app.privacybrowser.blocking.ListUpdater
import app.privacybrowser.blocking.PhishingList
import app.privacybrowser.browser.SavedSession
import app.privacybrowser.browser.SavedTab
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.file.Files

class ListsTest {
    /** The same format as onebrowser-lists/tools/build_phishing.py. */
    private fun phishingFile(vararg hosts: String): ByteArray {
        val sorted = hosts.map(PhishingList::hash).sortedWith { a, b -> java.lang.Long.compareUnsigned(a, b) }
        return ByteBuffer.allocate(sorted.size * 8).apply { sorted.forEach(::putLong) }.array()
    }

    @Test fun phishingMatchesHostAndParents() {
        val list = PhishingList(phishingFile("evil-login.example", "phish.test", "a.b.bad.org"))
        assertEquals(3, list.size)
        assertTrue(list.contains("evil-login.example"))
        assertTrue(list.contains("www.evil-login.example"))
        assertTrue(list.contains("deep.sub.phish.test"))
        assertTrue(list.contains("A.B.BAD.ORG"))
        assertFalse(list.contains("b.bad.org"))
        assertFalse(list.contains("good.example"))
        assertFalse(PhishingList(null).contains("phish.test"))
        assertFalse(PhishingList(ByteArray(5)).contains("phish.test"))
    }

    @Test fun manifestNamesStayInTheFolder() {
        assertTrue(ListUpdater.isSafe("android/filters.txt"))
        assertTrue(ListUpdater.isSafe("common/phishing.bin"))
        assertFalse(ListUpdater.isSafe("../x"))
        assertFalse(ListUpdater.isSafe("android/../../x"))
        assertFalse(ListUpdater.isSafe("/etc/passwd"))
        assertFalse(ListUpdater.isSafe("android/sub/x"))
    }

    private val signed = File("../../tools/testdata/manifest.signed").readBytes()
    private val testKey = File("../../tools/testdata/list-test-key.txt").readLines()

    @Test fun signedFileOpensWithItsKeyOnly() {
        assertTrue(ListKeys(testKey).open(signed)!!.startsWith("{\"built\":\"2027-01-04T05:00:00Z\""))
        val other = SignedList()
        assertNull(ListKeys(listOf(other.publicKey)).open(signed))
        assertTrue("any key may match", ListKeys(listOf("not a key", other.publicKey) + testKey).open(signed) != null)
        assertNull(ListKeys(emptyList()).open(signed))
    }

    @Test fun changedOrUnsignedFilesDontOpen() {
        val keys = ListKeys(testKey)
        for (i in listOf(10, signed.indexOf('\n'.code.toByte()) + 1, signed.size - 1)) {
            assertNull("byte $i", keys.open(signed.copyOf().also { it[i] = (it[i] + 1).toByte() }))
        }
        assertNull(keys.open(signed + 10))
        assertNull(keys.open(ByteArray(0)))
        assertNull(keys.open("{\"format\": 1}".toByteArray()))
        assertNull(keys.open("\n{\"format\": 1}".toByteArray()))
    }

    /** A typing mistake in the shared key file would leave the app without updates. */
    @Test fun everyLineInTheKeyFileIsAKey() {
        File("../../lists/list-keys.txt").readLines().map(String::trim).filter { it.isNotEmpty() && !it.startsWith("#") }
            .forEach { assertFalse(it, ListKeys(listOf(it)).isEmpty) }
        assertFalse(ListKeys(testKey).isEmpty)
        assertTrue(ListKeys(listOf("# only a comment", "")).isEmpty)
    }

    private val temp = Files.createTempDirectory("lists").toFile()
    private val store = ListStore(File(temp, "lists"))
    private val good = mapOf(ListStore.FILTERS to "filters 1", ListStore.COSMETIC to "cosmetic 1", "common/phishing.bin" to "p1")

    @After fun cleanUp() {
        temp.deleteRecursively()
    }

    private fun sums(files: Map<String, String>) =
        files.mapValues { (_, text) -> ListUpdater.sha256(File(temp, "sum").apply { writeText(text) }) }

    private fun arrive(text: String) = File(temp, "arrived").apply { writeText(text) }

    private fun pair() = store.filterPair()?.let { (f, c) -> f.readText() to c.readText() }

    @Test fun updateReplacesTheWholeSet() {
        assertNull(store.filterPair())
        assertNull(store.file("common/phishing.bin"))
        assertTrue(store.install(sums(good)) { arrive(good.getValue(it)) })
        assertEquals("filters 1" to "cosmetic 1", pair())

        val newer = good + mapOf(ListStore.FILTERS to "filters 2")
        val asked = mutableListOf<String>()
        assertTrue(store.install(sums(newer)) { asked += it; arrive(newer.getValue(it)) })
        assertEquals("only what changed is downloaded", ListStore.FILTERS, asked.single())
        assertEquals("filters 2" to "cosmetic 1", pair())
        assertEquals("p1", store.file("common/phishing.bin")!!.readText())
        assertFalse(store.install(sums(newer)) { error("nothing to download") })
    }

    @Test fun interruptedOrDamagedUpdateKeepsTheOldPair() {
        store.install(sums(good)) { arrive(good.getValue(it)) }
        val newer = mapOf(ListStore.FILTERS to "filters 2", ListStore.COSMETIC to "cosmetic 2")
        // The connection drops after the first file.
        assertThrows(IllegalStateException::class.java) {
            store.install(sums(newer)) { if (it == ListStore.COSMETIC) error("offline") else arrive(newer.getValue(it)) }
        }
        assertEquals("filters 1" to "cosmetic 1", pair())
        assertThrows(IllegalStateException::class.java) {
            store.install(sums(newer)) { if (it == ListStore.COSMETIC) arrive("cut sh") else arrive(newer.getValue(it)) }
        }
        assertEquals("filters 1" to "cosmetic 1", pair())
        // The app was killed half way: a set that "current" doesn't name is ignored, then removed.
        val half = File(temp, "lists/set-1/android/filters.txt").apply { parentFile!!.mkdirs(); writeText("filters 2") }
        assertEquals("filters 1" to "cosmetic 1", pair())
        assertTrue(store.install(sums(newer)) { arrive(newer.getValue(it)) })
        assertEquals("filters 2" to "cosmetic 2", pair())
        assertFalse(half.exists())
    }

    @Test fun halfAPairIsNoPair() {
        val only = mapOf(ListStore.FILTERS to "filters 1")
        store.install(sums(only)) { arrive(only.getValue(it)) }
        assertNull(store.filterPair())
        // Files from versions before sets aren't used.
        File(temp, "lists/current").delete()
        assertNull(store.file(ListStore.FILTERS))
    }

    @Test fun savedTabsRoundTrip() {
        val s = SavedSession(listOf(
            SavedTab("https://a.example/x?q=1\t2", "Title\nwith tab\t", "de", null),
            SavedTab("http://b.example/", "", null, "g1", waits = true),
        ), 1)
        assertEquals(s, SavedSession.decode(s.encode()))
        assertNull(SavedSession.decode("v2\t0\nhttps://a"))
        assertNull(SavedSession.decode("v1\t0\njavascript:alert(1)"))
        assertNull(SavedSession.decode("v1\t9\nhttps://a.example/")!!.selected)
    }
}
