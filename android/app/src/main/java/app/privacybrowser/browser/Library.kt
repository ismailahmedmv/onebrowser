package app.privacybrowser.browser

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

data class Bookmark(val id: String, val title: String, val url: String, val added: Long)

data class HistoryEntry(val id: String, val title: String, val url: String, val visited: Long)

/**
 * Bookmarks and history, kept on the phone only. Private tabs never add to
 * history. History older than 90 days, or past 5,000 entries, is dropped.
 */
class Library(private val folder: File, private val now: () -> Long = System::currentTimeMillis) {
    constructor(context: Context) : this(File(context.filesDir, "library"))

    var bookmarks by mutableStateOf(readBookmarks())
        private set
    var history by mutableStateOf(trimmed(readHistory(), now()))
        private set

    private val writer = Executors.newSingleThreadExecutor()
    private val main = runCatching { Handler(Looper.getMainLooper()) }.getOrNull()
    private val writeNow = Runnable { write() }

    fun isBookmarked(url: String?): Boolean = url != null && bookmarks.any { it.url == url }

    fun toggleBookmark(url: String, title: String) {
        bookmarks = if (isBookmarked(url)) bookmarks.filterNot { it.url == url }
        else listOf(Bookmark(UUID.randomUUID().toString(), title.ifBlank { url }, url, now())) + bookmarks
        save()
    }

    fun removeBookmark(id: String) {
        bookmarks = bookmarks.filterNot { it.id == id }
        save()
    }

    /** Adds a visit; the same address visited again moves to the top. */
    fun recordVisit(url: String, title: String) {
        if (!url.startsWith("https://") && !url.startsWith("http://")) return
        val entry = HistoryEntry(UUID.randomUUID().toString(), title, url, now())
        history = trimmed(listOf(entry) + history.filterNot { it.url == url }, now())
        save()
    }

    fun removeHistory(id: String) {
        history = history.filterNot { it.id == id }
        save()
    }

    fun clearHistory() {
        history = emptyList()
        save()
    }

    /** Bookmarks and history that match what's typed, for the address bar. */
    fun suggestions(text: String, limit: Int = 6): List<Pair<String, String>> {
        val query = text.trim().lowercase()
        if (query.length < 2) return emptyList()
        return (bookmarks.map { it.title to it.url } + history.map { it.title to it.url })
            .filter { (title, url) -> title.lowercase().contains(query) || url.lowercase().contains(query) }
            .distinctBy { it.second }
            .take(limit)
    }

    /** Writes both files half a second after the last change, off the main thread. */
    private fun save() {
        val handler = main ?: return write()
        handler.removeCallbacks(writeNow)
        handler.postDelayed(writeNow, 500)
    }

    private fun write() {
        val b = JSONArray().apply {
            bookmarks.forEach { put(JSONObject().put("id", it.id).put("title", it.title).put("url", it.url).put("added", it.added)) }
        }.toString()
        val h = JSONArray().apply {
            history.forEach { put(JSONObject().put("id", it.id).put("title", it.title).put("url", it.url).put("visited", it.visited)) }
        }.toString()
        writer.execute {
            folder.mkdirs()
            atomicWrite(File(folder, "bookmarks.json"), b)
            atomicWrite(File(folder, "history.json"), h)
        }
    }

    private fun atomicWrite(file: File, text: String) {
        val temp = File(file.parentFile, file.name + ".tmp")
        temp.writeText(text)
        temp.renameTo(file)
    }

    private fun readBookmarks(): List<Bookmark> = readArray("bookmarks.json") {
        Bookmark(it.getString("id"), it.optString("title"), it.getString("url"), it.optLong("added"))
    }

    private fun readHistory(): List<HistoryEntry> = readArray("history.json") {
        HistoryEntry(it.getString("id"), it.optString("title"), it.getString("url"), it.optLong("visited"))
    }

    private fun <T> readArray(name: String, make: (JSONObject) -> T): List<T> = runCatching {
        val array = JSONArray(File(folder, name).readText())
        (0 until array.length()).map { make(array.getJSONObject(it)) }
    }.getOrDefault(emptyList())

    companion object {
        const val HISTORY_DAYS = 90
        const val HISTORY_LIMIT = 5_000

        fun trimmed(entries: List<HistoryEntry>, now: Long): List<HistoryEntry> {
            val cutoff = now - HISTORY_DAYS * 86_400_000L
            return entries.filter { it.visited >= cutoff }.take(HISTORY_LIMIT)
        }
    }
}
