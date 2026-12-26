package app.privacybrowser.blocking

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * The ad and tracker rules (EasyList and EasyPrivacy, converted by
 * tools/build_blocklists.py): the downloaded ones (ListStore), or the ones
 * bundled in the app until there are any. Loaded on a background thread; the
 * matching functions are safe to call from the WebView's network thread
 * and simply let everything through until loading finishes.
 */
class Blocker {
    /** Network and hiding rules from the same build of the lists, always swapped together. */
    private class Rules(val engine: FilterEngine, val cosmetic: CosmeticFilter)

    @Volatile private var rules: Rules? = null

    private val main = Handler(Looper.getMainLooper())
    /** True while the first rules load and pages wait for them. */
    @Volatile private var holding = false
    private val waiting = mutableListOf<() -> Unit>()

    /** How many domains are on the list, for Settings. 0 while loading. */
    var domainCount by mutableIntStateOf(0)
        private set

    /** How many rules (domains, patterns and hiding rules) are loaded, for Settings. */
    var ruleCount by mutableIntStateOf(0)
        private set

    /** Loads the newest rules. Call again after an update; the old rules stay in use until the new ones are ready. */
    fun load(context: Context) {
        val appContext = context.applicationContext
        if (rules == null) holding = true
        loader.execute {
            val loaded = downloaded(ListStore.of(appContext)) ?: Rules(FilterEngine(), CosmeticFilter()).apply {
                appContext.assets.open(FILTERS_FILE).bufferedReader().useLines(engine::load)
                appContext.assets.open(COSMETIC_FILE).bufferedReader().useLines(cosmetic::load)
            }
            rules = loaded
            main.post {
                domainCount = loaded.engine.domainCount
                ruleCount = loaded.engine.domainCount + loaded.engine.ruleCount + loaded.cosmetic.selectorCount
                stopHolding()
            }
        }
    }

    /**
     * Runs [block] once the first rules are loaded, so the page that opens at
     * launch has its ads blocked too. It waits 3 seconds at most, so a slow
     * phone still gets its page. Call on the main thread.
     */
    fun whenReady(block: () -> Unit) {
        if (rules != null || !holding) return block()
        if (waiting.isEmpty()) main.postDelayed(::stopHolding, MAX_HOLD_MS)
        waiting.add(block)
    }

    private fun stopHolding() {
        holding = false
        val run = waiting.toList()
        waiting.clear()
        run.forEach { it() }
    }

    /** The downloaded pair, or null (use the bundled one) if either file is missing, empty or not a rule list. */
    private fun downloaded(store: ListStore): Rules? = runCatching {
        val (filtersFile, cosmeticFile) = store.filterPair() ?: return null
        Rules(FilterEngine(), CosmeticFilter()).apply {
            filtersFile.useLines(block = engine::load)
            cosmeticFile.useLines(block = cosmetic::load)
        }.takeIf { it.engine.domainCount > 0 && it.engine.ruleCount > 0 && it.cosmetic.selectorCount > 0 }
    }.getOrNull()

    /** True when the host or one of its parent domains is on the list. */
    fun isListed(host: String): Boolean = rules?.engine?.isListed(host) ?: false

    /**
     * Whether to block a request a page makes. [pageUrl] and [pageHost]
     * are the page (top frame) the request belongs to.
     */
    fun shouldBlock(url: String, host: String, headers: Map<String, String>, pageUrl: String?, pageHost: String): Boolean {
        val engine = rules?.engine ?: return false
        val type = RequestType.infer(url, headers, isMainFrame = false)
        return engine.shouldBlock(url, host, pageUrl, pageHost, type, Site.base(host) != Site.base(pageHost))
    }

    /** Whether a new window that [openerHost]'s page opens to [url] is an ad. */
    fun shouldBlockPopup(url: String, host: String, openerUrl: String?, openerHost: String): Boolean {
        val engine = rules?.engine ?: return false
        return engine.shouldBlockPopup(url, host, openerUrl, openerHost, Site.base(host) != Site.base(openerHost))
    }

    /** Style sheet that hides ad boxes on this page, or "" for none. */
    fun styleSheet(pageUrl: String, pageHost: String): String {
        val rules = rules ?: return ""
        return rules.cosmetic.styleSheetFor(pageHost, rules.engine.hidingExceptions(pageUrl, pageHost))
    }

    private companion object {
        /** One thread, so a reload can't be overtaken by an older load. */
        val loader: ExecutorService = Executors.newSingleThreadExecutor { Thread(it, "onebrowser-blocklist") }
        const val MAX_HOLD_MS = 3_000L
        const val FILTERS_FILE = "filters.txt"
        const val COSMETIC_FILE = "cosmetic.txt"
    }
}
