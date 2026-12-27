package app.privacybrowser.browser

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import android.webkit.URLUtil
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import app.privacybrowser.network.NetworkEngine
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

/** One file being downloaded, or downloaded. */
class DownloadEntry(val id: String, val sourceUrl: String, fileName: String, val mimeType: String) {
    enum class State { Running, Finished, Failed }

    var fileName by mutableStateOf(fileName)
        internal set
    var state by mutableStateOf(State.Running)
        internal set
    /** 0 to 1, or -1 while the size isn't known. */
    var fraction by mutableFloatStateOf(0f)
        internal set
    var error by mutableStateOf<String?>(null)
        internal set
    /** Where the finished file is: a MediaStore entry, or a FileProvider address. */
    var contentUri: Uri? = null
        internal set
}

/**
 * Downloads files through the network engine, so they take the same route
 * as the tab's pages, then puts them in the phone's Downloads folder
 * (Android 10 and later) or the app's own Downloads folder (older phones).
 */
class Downloads(private val context: Context, private val engine: NetworkEngine) {
    val items = mutableStateListOf<DownloadEntry>()
    private val worker = Executors.newFixedThreadPool(2)
    private val main = Handler(Looper.getMainLooper())

    fun start(
        url: String,
        userAgent: String?,
        contentDisposition: String?,
        mimeType: String?,
        cookie: String?,
        referer: String?,
        proxyUser: String,
    ) {
        val name = URLUtil.guessFileName(url, contentDisposition, mimeType)
        val type = mimeType?.takeIf { it.isNotBlank() && it != "application/octet-stream" }
            ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"
        val entry = DownloadEntry(UUID.randomUUID().toString(), url, name, type)
        items.add(0, entry)
        val headers = JSONObject().apply {
            userAgent?.let { put("User-Agent", it) }
            cookie?.takeIf { it.isNotBlank() }?.let { put("Cookie", it) }
            referer?.let { put("Referer", it) }
        }.toString()
        worker.execute {
            val temp = File(context.cacheDir, "download-${entry.id}")
            try {
                engine.download(entry.id, proxyUser, url, headers, temp.path) { done, total ->
                    val fraction = if (total > 0) done.toFloat() / total else -1f
                    main.post { entry.fraction = fraction }
                }
                val uri = publish(temp, entry)
                main.post {
                    entry.contentUri = uri
                    entry.fraction = 1f
                    entry.state = DownloadEntry.State.Finished
                }
            } catch (e: Exception) {
                main.post {
                    entry.error = e.message ?: "The download didn't finish."
                    entry.state = DownloadEntry.State.Failed
                }
            } finally {
                temp.delete()
            }
        }
    }

    fun cancel(entry: DownloadEntry) {
        engine.cancelDownload(entry.id)
    }

    fun remove(entry: DownloadEntry) {
        if (entry.state == DownloadEntry.State.Running) cancel(entry)
        items.remove(entry)
    }

    /** An intent that opens a finished file in another app. */
    fun openIntent(entry: DownloadEntry): Intent? {
        val uri = entry.contentUri ?: return null
        return Intent(Intent.ACTION_VIEW).setDataAndType(uri, entry.mimeType)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    /** Moves the finished file to where people can find it. */
    private fun publish(temp: File, entry: DownloadEntry): Uri {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, entry.fileName)
                put(MediaStore.Downloads.MIME_TYPE, entry.mimeType)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Android didn't make room in Downloads.")
            resolver.openOutputStream(uri)!!.use { out -> temp.inputStream().use { it.copyTo(out) } }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            // MediaStore may have renamed it ("file (1).pdf").
            resolver.query(uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)?.use { c ->
                // Read here: the cursor is closed by the time the main thread runs.
                val name = if (c.moveToFirst()) c.getString(0) else null
                if (name != null) main.post { entry.fileName = name }
            }
            return uri
        }
        val folder = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: File(context.filesDir, "Downloads")
        folder.mkdirs()
        val target = uniqueFile(folder, entry.fileName)
        temp.copyTo(target)
        main.post { entry.fileName = target.name }
        return FileProvider.getUriForFile(context, "${context.packageName}.files", target)
    }

    companion object {
        /** A name not taken yet in [folder]: "file (2).pdf". */
        fun uniqueFile(folder: File, name: String): File {
            var candidate = File(folder, name)
            val base = name.substringBeforeLast('.', name)
            val ext = name.substringAfterLast('.', "")
            var n = 2
            while (candidate.exists()) {
                candidate = File(folder, if (ext.isEmpty()) "$base ($n)" else "$base ($n).$ext")
                n++
            }
            return candidate
        }
    }
}
