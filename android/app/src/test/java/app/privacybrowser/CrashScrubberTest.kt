package app.privacybrowser

import app.privacybrowser.settings.CrashScrubber
import io.sentry.JsonSerializer
import io.sentry.SentryEvent
import io.sentry.SentryOptions
import io.sentry.protocol.App
import io.sentry.protocol.DebugImage
import io.sentry.protocol.DebugMeta
import io.sentry.protocol.Device
import io.sentry.protocol.OperatingSystem
import java.io.StringWriter
import java.util.Date
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * The same cases are in the iPhone/Mac (CrashScrubberTests.swift) and Windows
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
    fun keepsOnlyWhatThePrivacyPolicyLists() {
        val event = SentryEvent().apply {
            setTag("installer", "store")
            contexts.setDevice(Device().apply {
                id = "install-id"
                name = "Aisha's phone"
                model = "Pixel 8"
                bootTime = Date(1)
                connectionType = "wifi"
                freeMemory = 5
                locale = "en_GB"
                setUnknown(mapOf("serial" to "secret"))
            })
            contexts.setOperatingSystem(OperatingSystem().apply { version = "15"; kernelVersion = "5.10-secret" })
            contexts.setApp(App().apply { appVersion = "0.2.0"; appStartTime = Date(2); deviceAppHash = "secret" })
            contexts["somethingNew"] = "secret"
            debugMeta = DebugMeta().apply {
                images = listOf(DebugImage().apply { codeFile = "/data/app/~~aB3==/app.onebrowser-xYz==/lib/arm64/libgojni.so" })
            }
        }
        val sent = CrashScrubber.clean(event)
        assertEquals(setOf("device", "os", "app"), sent.contexts.keys().toList().toSet())
        val device = sent.contexts.device!!
        assertEquals(listOf("Pixel 8", 5L, "en_GB"), listOf(device.model, device.freeMemory, device.locale))
        assertEquals("15", sent.contexts.operatingSystem!!.version)
        assertEquals("0.2.0", sent.contexts.app!!.appVersion)
        assertEquals("/data/app/[app]/lib/arm64/libgojni.so", sent.debugMeta!!.images!!.single().codeFile)

        val json = StringWriter().also { JsonSerializer(SentryOptions()).serialize(sent, it) }.toString()
        for (gone in listOf("install-id", "Aisha", "secret", "boot_time", "app_start_time", "wifi", "installer", "xYz")) {
            assertFalse(gone, json.contains(gone))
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
}
