package app.privacybrowser

import android.net.Uri
import app.privacybrowser.blocking.AddressParser
import app.privacybrowser.blocking.LinkCleaner
import app.privacybrowser.blocking.Site
import app.privacybrowser.settings.SearchEngine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SiteTest {
    @Test fun normalizedLowercasesAndDropsWww() {
        assertEquals("example.com", Site.normalized("WWW.Example.COM"))
        assertEquals("news.example.com", Site.normalized("news.example.com"))
        assertEquals("wwwexample.com", Site.normalized("wwwexample.com"))
    }

    @Test fun baseDomain() {
        assertEquals("example.com", Site.base("example.com"))
        assertEquals("example.com", Site.base("a.b.Example.com"))
        assertEquals("bbc.co.uk", Site.base("news.bbc.co.uk"))
        assertEquals("example.com.au", Site.base("shop.example.com.au"))
        assertEquals("localhost", Site.base("localhost"))
    }

    @Test fun isLocal() {
        listOf("localhost", "printer.local", "app.localhost", "127.0.0.1", "10.0.0.5",
            "192.168.1.1", "172.16.0.1", "172.31.255.255").forEach { assertTrue(it, Site.isLocal(it)) }
        listOf("example.com", "8.8.8.8", "172.32.0.1", "192.169.0.1", "localhost.example.com")
            .forEach { assertFalse(it, Site.isLocal(it)) }
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AddressParserTest {
    private fun open(text: String) = AddressParser.urlFor(text, SearchEngine.DuckDuckGo)

    @Test fun fullAddressIsKept() {
        assertEquals("https://example.com/a?b=1", open("  https://example.com/a?b=1 "))
    }

    @Test fun bareHostGetsHttps() {
        assertEquals("https://example.com", open("example.com"))
        assertEquals("https://example.com/path", open("example.com/path"))
        assertEquals("https://localhost:8080", open("localhost:8080"))
    }

    @Test fun wordsBecomeASearch() {
        val uri = Uri.parse(open("private browser"))
        assertEquals("duckduckgo.com", uri.host)
        assertEquals("private browser", uri.getQueryParameter("q"))
    }

    @Test fun otherSchemesAreSearchedNotOpened() {
        assertEquals("duckduckgo.com", Uri.parse(open("javascript:alert(1)")).host)
        assertEquals("duckduckgo.com", Uri.parse(open("ftp://example.com")).host)
    }

    @Test fun emptyInputOpensNothing() {
        assertNull(open("   "))
    }

    @Test fun looksLikeHost() {
        listOf("example.com", "sub.example.co.uk/path", "192.168.0.1", "localhost", "example.com:443")
            .forEach { assertTrue(it, AddressParser.looksLikeHost(it)) }
        listOf("hello", "example.123", "example.", ".com", "a..com")
            .forEach { assertFalse(it, AddressParser.looksLikeHost(it)) }
    }

    @Test fun everySearchEngineBuildsAUrl() {
        SearchEngine.entries.forEach { engine ->
            val uri = Uri.parse(engine.searchUrl("a&b c"))
            assertEquals(engine.displayName, "https", uri.scheme)
            assertEquals(engine.displayName, "a&b c", uri.getQueryParameter("q"))
        }
        assertEquals(SearchEngine.Ecosia, SearchEngine.fromKey("ecosia"))
        assertEquals(SearchEngine.DuckDuckGo, SearchEngine.fromKey("unknown"))
        assertEquals(SearchEngine.DuckDuckGo, SearchEngine.fromKey(null))
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class LinkCleanerTest {
    @Test fun removesTrackingParametersOnly() {
        assertEquals(
            "https://example.com/p?id=5",
            LinkCleaner.clean("https://example.com/p?utm_source=x&id=5&fbclid=y&UTM_Medium=z"),
        )
    }

    @Test fun dropsTheQueryWhenNothingIsLeft() {
        assertEquals("https://example.com/", LinkCleaner.clean("https://example.com/?gclid=abc"))
    }

    @Test fun returnsNullWhenThereIsNothingToRemove() {
        assertNull(LinkCleaner.clean("https://example.com/p"))
        assertNull(LinkCleaner.clean("https://example.com/p?id=5&q=utm"))
    }

    @Test fun keepsTheFragment() {
        assertEquals("https://example.com/p?x=1#top", LinkCleaner.clean("https://example.com/p?utm_campaign=a&x=1#top"))
    }
}
