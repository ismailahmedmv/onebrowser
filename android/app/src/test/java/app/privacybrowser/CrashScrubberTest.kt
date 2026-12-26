package app.privacybrowser

import app.privacybrowser.settings.CrashScrubber
import java.io.IOException
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The cases for the text are also in the iPhone/Mac (CrashScrubberTests.swift) and Windows
 * (CrashScrubberTests.cs) tests, so all apps remove the same things.
 */
class CrashScrubberTest {
    @Test
    fun removesPersonalDetails() {
        val cases = listOf(
            "Failed to load https://bank.example.com/login?u=me" to "Failed to load [url]",
            "proxy socks5://user:pw@1.2.3.4:1080 down" to "proxy [url] down",
            "connect to 203.0.113.9:443 refused" to "connect to [ip] refused",
            "host mail.example.org unreachable" to "host [host] unreachable",
            "dial vpn.example.net:8443 failed" to "dial [host] failed",
            "contact someone@example.com" to "contact [email]",
            "v6 2001:db8::1 and fe80::1" to "v6 [ip] and [ip]",
            "/Users/sam/Library/x" to "/Users/[user]/Library/x",
            "dlopen failed: /data/app/~~aB3==/app.onebrowser-xYz==/lib/arm64/libtor.so" to
                "dlopen failed: /data/app/[app]/lib/arm64/libtor.so",
            """C:\Users\Sam\AppData""" to """C:\Users\[user]\AppData""",
        )
        for ((input, expected) in cases) {
            assertEquals(input, expected, CrashScrubber.scrub(input))
        }
    }

    @Test
    fun keepsCodeDetails() {
        for (text in listOf(
            "Fatal error in TabStore.swift:42 at 12:30:45",
            "Index 3 out of range in version 0.2.0",
        )) {
            assertEquals(text, CrashScrubber.scrub(text))
        }
    }

    private val before = Thread.getDefaultUncaughtExceptionHandler()

    @After fun restore() = Thread.setDefaultUncaughtExceptionHandler(before)

    /** What Android's own handler gets when [e] ends the app. */
    private fun handedOn(e: Throwable): Throwable {
        val got = mutableListOf<Throwable>()
        Thread.setDefaultUncaughtExceptionHandler { _, crash -> got += crash }
        CrashScrubber.install()
        CrashScrubber.install()
        Thread.getDefaultUncaughtExceptionHandler()!!.uncaughtException(Thread.currentThread(), e)
        return got.single()
    }

    @Test
    fun handsOnTheSameCrashWithoutAddresses() {
        val url = "https://bank.example.com/login?u=me"
        val e = IllegalStateException("Can't open $url", IOException("bank.example.com refused", RuntimeException()))
        e.addSuppressed(IllegalArgumentException("Bad address $url", IOException(url)))
        val crash = handedOn(e)
        val expected = e.stackTraceToString().replace(url, "[url]").replace("bank.example.com", "[host]")
        assertEquals(expected, crash.stackTraceToString())
        // Android reads these on their own too.
        assertEquals("Can't open [url]", crash.message)
        assertEquals("[host] refused", crash.cause!!.message)
        assertArrayEquals(e.stackTrace, crash.stackTrace)
        assertArrayEquals(e.cause!!.stackTrace, crash.cause!!.stackTrace)
    }

    @Test
    fun copesWithOddCrashes() {
        assertEquals("java.lang.NullPointerException", handedOn(NullPointerException()).toString())
        val loop = RuntimeException("one")
        loop.initCause(RuntimeException("two", loop)).addSuppressed(loop)
        val copy = handedOn(loop)
        assertEquals("two", copy.cause!!.message)
        assertEquals(null, copy.cause!!.cause)
        val broken = object : RuntimeException() {
            override val message: String get() = error("no message")
        }
        assertEquals("[unreadable]", handedOn(broken).message)
        assertTrue(handedOn(RuntimeException("a".repeat(5_000_000))).message!!.length <= 2_000)
        // Too deep to copy: still handed on, so the app still ends.
        class Deep(cause: Throwable?) : RuntimeException("deep", cause, false, false)
        var deep = Deep(null)
        repeat(200_000) { deep = Deep(deep) }
        assertNotNull(handedOn(deep))
    }

    @Test
    fun withoutASystemHandlerNothingChanges() {
        Thread.setDefaultUncaughtExceptionHandler(null)
        CrashScrubber.install()
        assertSame(null, Thread.getDefaultUncaughtExceptionHandler())
    }
}
