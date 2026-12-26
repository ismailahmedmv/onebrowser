package app.privacybrowser

import app.privacybrowser.blocking.CosmeticFilter
import app.privacybrowser.blocking.FilterEngine
import app.privacybrowser.blocking.RequestType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The filter engine on hand-written rules: plain JUnit, no Android needed. */
class FilterEngineTest {
    private fun engine(vararg lines: String) = FilterEngine().apply { load(lines.asSequence()) }

    private fun FilterEngine.blocks(url: String, page: String = "news.example", type: Int = RequestType.SCRIPT): Boolean {
        val host = url.substringAfter("://").substringBefore('/').substringBefore(':')
        val third = host.removePrefix("www.").let { !(it == page || it.endsWith(".$page")) }
        return shouldBlock(url, host, "https://$page/", page, type, third)
    }

    @Test fun domainRulesBlockSubdomains() {
        val e = engine("D\tads.example.net", "T\ttracker.example.org")
        assertTrue(e.blocks("https://ads.example.net/x.js"))
        assertTrue(e.blocks("https://cdn.ads.example.net/x.js"))
        assertFalse(e.blocks("https://example.net/x.js"))
        assertFalse(e.blocks("https://notads.example.net/x.js"))
        assertTrue(e.blocks("https://tracker.example.org/p.gif"))
        // Third-party only: the tracker's own site still works.
        assertFalse(e.blocks("https://tracker.example.org/p.gif", page = "tracker.example.org"))
    }

    @Test fun patternRules() {
        val e = engine(
            "B\t2047\t0\t\t\t/banner/ads/",
            "B\t2047\t0\t\t\t||cdn.example.com/ads^",
            "B\t2\t1\t\t\t/pixel.gif|",
            "B\t2047\t0\t\t\t|https://exact.example/a*b.js",
        )
        assertTrue(e.blocks("https://news.example/banner/ads/top.png", type = RequestType.IMAGE))
        assertTrue(e.blocks("https://cdn.example.com/ads?x=1"))
        assertTrue(e.blocks("https://cdn.example.com/ads"))
        assertFalse(e.blocks("https://cdn.example.com/adserver.js"))
        assertTrue(e.blocks("https://t.example/pixel.gif", type = RequestType.IMAGE))
        assertFalse(e.blocks("https://t.example/pixel.gif?x", type = RequestType.IMAGE))
        // $image only, and $third-party only.
        assertFalse(e.blocks("https://t.example/pixel.gif", type = RequestType.SCRIPT))
        assertFalse(e.blocks("https://news.example/pixel.gif", type = RequestType.IMAGE))
        assertTrue(e.blocks("https://exact.example/a-long-b.js"))
        assertFalse(e.blocks("http://exact.example/a-long-b.js"))
    }

    @Test fun exceptionsAndImportant() {
        val e = engine(
            "D\tads.example.net",
            "A\t2047\t0\tnews.example\t\t||ads.example.net/allowed^",
            "B\t2047\t0\t\t\t/track.js",
            "I\t2047\t0\t\t\t/always-blocked.js",
            "A\t2047\t0\t\t\t/always-blocked.js",
        )
        assertFalse(e.blocks("https://ads.example.net/allowed/x.js"))
        assertTrue(e.blocks("https://ads.example.net/allowed/x.js", page = "other.example"))
        assertTrue(e.blocks("https://x.example/always-blocked.js"))
    }

    @Test fun domainOption() {
        val e = engine("B\t2047\t0\tsite.example,~shop.site.example\t\t/promo.js")
        assertTrue(e.blocks("https://cdn.example/promo.js", page = "site.example"))
        assertTrue(e.blocks("https://cdn.example/promo.js", page = "www.site.example"))
        assertFalse(e.blocks("https://cdn.example/promo.js", page = "shop.site.example"))
        assertFalse(e.blocks("https://cdn.example/promo.js", page = "other.example"))
    }

    @Test fun pageExceptions() {
        val e = engine(
            "D\tads.example.net",
            "A\t4096\t0\t\t\t||trusted.example^",
            "A\t0\t0\t\tg\t||nogeneric.example^",
            "A\t0\t0\t\te\t||nohiding.example^",
        )
        assertFalse(e.blocks("https://ads.example.net/x.js", page = "trusted.example"))
        assertEquals(FilterEngine.HIDE_GENERIC, e.hidingExceptions("https://nogeneric.example/", "nogeneric.example"))
        assertEquals(FilterEngine.HIDE_ALL, e.hidingExceptions("https://nohiding.example/a", "nohiding.example"))
        assertEquals(FilterEngine.HIDE_ALL, e.hidingExceptions("https://trusted.example/", "trusted.example"))
        assertEquals(0, e.hidingExceptions("https://news.example/", "news.example"))
    }

    @Test fun popups() {
        val e = engine("B\t2048\t1\t\t\t||popads.example^", "D\tads.example.net")
        assertTrue(e.shouldBlockPopup("https://popads.example/go", "popads.example", "https://news.example/", "news.example", true))
        assertTrue(e.shouldBlockPopup("https://ads.example.net/c", "ads.example.net", "https://news.example/", "news.example", true))
        assertFalse(e.shouldBlockPopup("https://login.example/oauth", "login.example", "https://news.example/", "news.example", true))
        // A $popup rule isn't used for ordinary requests.
        assertFalse(e.blocks("https://popads.example/go"))
    }

    @Test fun requestTypes() {
        assertEquals(RequestType.SCRIPT, RequestType.infer("https://a.example/x.js?v=1", emptyMap(), false))
        assertEquals(RequestType.IMAGE, RequestType.infer("https://a.example/x", mapOf("Accept" to "image/avif,image/webp,*/*"), false))
        assertEquals(RequestType.STYLESHEET, RequestType.infer("https://a.example/x", mapOf("Accept" to "text/css,*/*;q=0.1"), false))
        assertEquals(RequestType.SUBDOCUMENT, RequestType.infer("https://a.example/x", mapOf("Sec-Fetch-Dest" to "iframe"), false))
        assertEquals(RequestType.UNKNOWN, RequestType.infer("https://a.example/collect", emptyMap(), false))
        assertEquals(RequestType.DOCUMENT, RequestType.infer("https://a.example/", emptyMap(), true))
    }

    @Test fun cosmeticStyleSheets() {
        val c = CosmeticFilter().apply {
            load(sequenceOf("G\t.ad-box", "G\t#banner-ad", "S\tsite.example\t.sidebar-promo", "X\tkeep.example\t.ad-box"))
        }
        val news = c.styleSheetFor("news.example")
        assertTrue(news.contains(".ad-box") && news.contains("#banner-ad") && !news.contains(".sidebar-promo"))
        assertTrue(c.styleSheetFor("www.site.example").contains(".sidebar-promo"))
        assertFalse(c.styleSheetFor("keep.example").contains(".ad-box"))
        assertFalse(c.styleSheetFor("site.example", FilterEngine.HIDE_GENERIC).contains(".ad-box"))
        assertEquals("", c.styleSheetFor("site.example", FilterEngine.HIDE_ALL))
        val script = CosmeticFilter.injectionScript("a[href=\"x\"]</style><script>{display:none}")
        assertFalse(script.contains("</style>"))
    }

    @Test fun selectorsCannotCarryOtherStyles() {
        val good = "div[style*=\"width: 300px\"]:not(.a > .b)"
        val c = CosmeticFilter().apply {
            load(sequenceOf(
                "G\t$good",
                "G\tbody{background:url(//evil.example/a)}.x",
                "G\t.x}body",
                "G\t@import url(//evil.example/b);",
                "G\t /**/@import url(//evil.example/c);",
                "S\tsite.example\t.y{color:red",
            ))
        }
        assertEquals(1, c.selectorCount)
        assertEquals("$good{display:none!important}\n", c.styleSheetFor("site.example"))
    }
}

/** The bundled EasyList and EasyPrivacy rules, on real ad and tracker addresses. */
class BundledFiltersTest {
    private val engine = FilterEngine().apply { File(ASSETS, "filters.txt").useLines { load(it) } }
    private val cosmetic = CosmeticFilter().apply { File(ASSETS, "cosmetic.txt").useLines { load(it) } }

    private fun blocks(url: String, page: String = "news.example", type: Int = RequestType.SCRIPT): Boolean {
        val host = url.substringAfter("://").substringBefore('/')
        return engine.shouldBlock(url, host, "https://$page/", page, type, !host.endsWith(page))
    }

    @Test fun blocksWellKnownAdsAndTrackers() {
        listOf(
            "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?client=ca-pub-1",
            "https://securepubads.g.doubleclick.net/tag/js/gpt.js",
            "https://www.google-analytics.com/analytics.js",
            "https://www.googletagmanager.com/gtag/js?id=G-ABC",
            "https://connect.facebook.net/en_US/fbevents.js",
            "https://static.ads-twitter.com/uwt.js",
            "https://c.amazon-adsystem.com/aax2/apstag.js",
            "https://cdn.taboola.com/libtrc/site/loader.js",
            "https://widgets.outbrain.com/outbrain.js",
            "https://news.example/wp-content/plugins/ad-inserter/js/ads-front.min.js",
        ).forEach { assertTrue(it, blocks(it, type = RequestType.UNKNOWN)) }
    }

    @Test fun letsOrdinarySitesWork() {
        listOf(
            "https://news.example/app.js",
            "https://cdn.jsdelivr.net/npm/jquery@3/dist/jquery.min.js",
            "https://fonts.gstatic.com/s/roboto/v30/a.woff2",
            "https://i.ytimg.com/vi/abc/hqdefault.jpg",
            "https://www.youtube.com/embed/abc",
            "https://upload.wikimedia.org/wikipedia/commons/a/a9/Example.jpg",
        ).forEach { assertFalse(it, blocks(it, type = RequestType.UNKNOWN or RequestType.IMAGE)) }
    }

    @Test fun hidesAdsOnCanYouBlockIt() {
        val css = cosmetic.styleSheetFor("canyoublockit.com", engine.hidingExceptions("https://canyoublockit.com/testing/", "canyoublockit.com"))
        assertTrue(css.contains(".elementor-widget-container > center > p"))
        assertTrue(css.contains("#AD_300"))
        assertTrue(engine.shouldBlockPopup("https://canyoublockit.com/", "canyoublockit.com", "https://other.example/", "other.example", true))
    }

    @Test fun checksAreFast() {
        val urls = listOf(
            "https://news.example/static/js/app.4f3e2.js",
            "https://cdn.example.org/images/photo-123.jpg?w=800&h=600",
            "https://api.example.com/v2/articles?page=2&sort=new",
            "https://www.google-analytics.com/g/collect?v=2&tid=G-1",
        )
        repeat(2_000) { urls.forEach { blocks(it, type = RequestType.UNKNOWN) } }
        val start = System.nanoTime()
        val rounds = 10_000
        repeat(rounds) { urls.forEach { blocks(it, type = RequestType.UNKNOWN) } }
        val perCheckMicros = (System.nanoTime() - start) / 1000.0 / (rounds * urls.size)
        // The plan's target is 0.1 ms (100 µs) a request; a computer is faster than a phone.
        assertTrue("$perCheckMicros µs a check", perCheckMicros < 25)
    }

    private companion object {
        val ASSETS = File("src/main/assets")
    }
}
