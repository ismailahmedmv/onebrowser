package app.privacybrowser.browser

import java.net.URLDecoder
import java.net.URLEncoder

/** One normal tab as it's kept between launches. Private tabs are never saved. */
data class SavedTab(
    val url: String,
    val title: String = "",
    val countryId: String? = null,
    val groupId: String? = null,
    /** The profile a site rule had put it on (AppNetwork.ruleAfter). */
    val ruleId: String? = null,
    /** Its page was opened through a proxy, server or Tor that is gone, and waits for a tap (TabManager.waitForTap). */
    val waits: Boolean = false,
)

/** The open tabs when the app last went to the background. */
data class SavedSession(val tabs: List<SavedTab>, val selected: Int?) {
    /**
     * One line per tab, its fields percent-encoded and split by tabs, after a
     * first line with the version and the selected index.
     */
    fun encode(): String = buildString {
        append("v1\t").append(selected ?: -1)
        for (tab in tabs) {
            append('\n')
            append(listOf(tab.url, tab.title, tab.countryId.orEmpty(), tab.groupId.orEmpty(), tab.ruleId.orEmpty(), if (tab.waits) "1" else "").joinToString("\t") { enc(it) })
        }
    }

    companion object {
        fun decode(text: String?): SavedSession? {
            if (text.isNullOrBlank()) return null
            val lines = text.split('\n')
            val head = lines.first().split('\t')
            if (head.firstOrNull() != "v1") return null
            val selected = head.getOrNull(1)?.toIntOrNull()?.takeIf { it >= 0 }
            val tabs = lines.drop(1).mapNotNull { line ->
                val f = line.split('\t').map(::dec)
                val url = f.getOrNull(0)?.takeIf { it.startsWith("https://") || it.startsWith("http://") } ?: return@mapNotNull null
                SavedTab(url, f.getOrNull(1).orEmpty(), f.getOrNull(2)?.ifEmpty { null }, f.getOrNull(3)?.ifEmpty { null }, f.getOrNull(4)?.ifEmpty { null }, f.getOrNull(5) == "1")
            }
            if (tabs.isEmpty()) return null
            return SavedSession(tabs, selected?.takeIf { it < tabs.size })
        }

        private fun enc(value: String) = URLEncoder.encode(value, "UTF-8")
        private fun dec(value: String) = runCatching { URLDecoder.decode(value, "UTF-8") }.getOrDefault("")
    }
}
