package app.privacybrowser.blocking

import android.content.Context
import app.privacybrowser.network.NetworkEngine
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.PublicKey
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.time.Instant
import java.util.Base64

/**
 * Keeps the blocklists and the phishing list fresh. Once a day it reads the
 * small signed manifest from the public onebrowser-lists repo, checks that
 * one of the app's own keys signed it (ListKeys), takes the remote switches
 * from it (RemoteSwitches) and downloads only the files that changed, through
 * the network engine as "app", so the default country's route applies. Files
 * are checked against their SHA-256 in the manifest, and the new set replaces
 * the old one all at once (ListStore); until the first update, the lists
 * bundled in the app are used. Without a key in the app nothing is downloaded.
 */
class ListUpdater internal constructor(
    private val context: Context,
    private val keys: ListKeys = ListKeys.of(context),
    private val download: (id: String, url: String, dest: String) -> Unit,
) {
    constructor(context: Context, engine: NetworkEngine) : this(
        context,
        download = { id, url, dest -> engine.download(id, NetworkEngine.APP_USER, url, "", dest) { _, _ -> } },
    )

    /** What an update brought that open tabs need to know about. */
    data class Changes(val lists: Boolean = false, val switches: Boolean = false)

    private val store = ListStore.of(context)
    private val prefs = context.getSharedPreferences("onebrowser_signed_lists", Context.MODE_PRIVATE)
    val switches = RemoteSwitches(context)

    val lastUpdate: Long get() = prefs.getLong(K_UPDATED, 0)
    private var lastTry = 0L

    /** The downloaded copy of a list ("android/filters.txt"), if there is one. */
    fun file(name: String): File? = store.file(name)

    /**
     * Checks for new lists and switches if the last check was a day or more
     * ago, and after a failed one not again within the hour. One at a time,
     * also if a new screen starts while the old one is still updating.
     * Blocks: call off the main thread.
     */
    fun updateIfDue(now: Long = System.currentTimeMillis()): Changes = synchronized(LOCK) {
        // What versions before signed lists downloaded; nobody checked who made it.
        File(context.filesDir, "lists").deleteRecursively()
        if (keys.isEmpty) return Changes()
        if (now - lastUpdate < INTERVAL_MS || now - lastTry < RETRY_MS) return Changes()
        lastTry = now
        val before = switches.off
        val lists = runCatching { update() }.getOrDefault(false)
        // Compared here, since the switches count even when a list then fails to download.
        Changes(lists, switches.off != before)
    }

    private fun update(): Boolean {
        val temp = File(context.cacheDir, "lists-download").apply { mkdirs() }
        val manifestFile = File(temp, "manifest.signed")
        download("lists-manifest", BASE + "manifest.signed", manifestFile.path)
        // Nothing in the file is read before its signature is checked.
        val manifest = JSONObject(keys.open(manifestFile.readBytes()) ?: return false)
        if (manifest.optInt("format") != 1) return false
        // An older manifest is properly signed too, but would bring back old lists and switches.
        val built = runCatching { Instant.parse(manifest.getString("built")).epochSecond }.getOrNull() ?: return false
        if (built < prefs.getLong(K_BUILT, 0)) return false
        prefs.edit().putLong(K_BUILT, built).apply()
        val remote = manifest.optJSONObject("switches")
        switches.save(remote?.keys()?.asSequence()?.associateWith { remote.optBoolean(it, true) } ?: emptyMap())
        val files = manifest.getJSONObject("files")
        val wanted = files.keys().asSequence()
            .filter { (it.startsWith("android/") || it.startsWith("common/")) && isSafe(it) }
            .associateWith { files.getJSONObject(it).getString("sha256") }
        val changed = store.install(wanted) { name ->
            File(temp, name.replace('/', '_')).also { download("lists-$name", BASE + name, it.path) }
        }
        prefs.edit().putLong(K_UPDATED, System.currentTimeMillis()).apply()
        manifestFile.delete()
        return changed
    }

    companion object {
        const val BASE = "https://raw.githubusercontent.com/ismailahmedmv/onebrowser-lists/published/v1/"
        const val INTERVAL_MS = 86_400_000L
        private const val RETRY_MS = 3_600_000L
        private const val K_UPDATED = "updated"
        /** When the newest manifest accepted so far was built. */
        private const val K_BUILT = "built"
        private val LOCK = Any()

        fun sha256(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    digest.update(buffer, 0, n)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        /** Only simple relative names, so a bad manifest can't write outside the folder. */
        fun isSafe(name: String): Boolean = Regex("^[a-z]+/[A-Za-z0-9._-]+$").matches(name) && !name.contains("..")
    }
}

/**
 * The public keys the lists must be signed with: the lines of list-keys.txt
 * (lists/ in the repo), each a base64 SubjectPublicKeyInfo.
 */
class ListKeys(lines: List<String>) {
    private val keys: List<PublicKey> = lines.map(String::trim).filter { it.isNotEmpty() && !it.startsWith("#") }.mapNotNull {
        runCatching { KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(Base64.getDecoder().decode(it))) }.getOrNull()
    }

    val isEmpty: Boolean get() = keys.isEmpty()

    /**
     * The text of a signed file, or null if none of the keys signed it. Its
     * first line is the base64 signature (ECDSA P-256 with SHA-256, DER) of
     * every byte after that line.
     */
    fun open(file: ByteArray): String? {
        val start = file.indexOf('\n'.code.toByte()) + 1
        if (start == 0) return null
        val signature = runCatching { Base64.getDecoder().decode(file.copyOf(start - 1)) }.getOrNull() ?: return null
        val signed = keys.any { key ->
            runCatching {
                Signature.getInstance("SHA256withECDSA").run {
                    initVerify(key)
                    update(file, start, file.size - start)
                    verify(signature)
                }
            }.getOrDefault(false)
        }
        return if (signed) String(file, start, file.size - start) else null
    }

    companion object {
        fun of(context: Context) =
            ListKeys(runCatching { context.assets.open("list-keys.txt").bufferedReader().readLines() }.getOrDefault(emptyList()))
    }
}

/**
 * The downloaded lists on disk. Each update is a complete set in its own
 * folder, and the "current" file names the set in use. That file is replaced
 * in one step, last, so an update that is cut short at any point leaves the
 * old set whole and never a mix of two.
 */
class ListStore(private val folder: File) {
    private val pointer = File(folder, "current")

    private fun current(): File? {
        val name = runCatching { pointer.readText().trim() }.getOrNull() ?: return null
        return File(folder, name).takeIf { name.startsWith(PREFIX) && '/' !in name && it.isDirectory }
    }

    fun file(name: String): File? = current()?.let { File(it, name) }?.takeIf { it.isFile }

    /** The network and hiding rules of one set, which only work together; null unless both are there. */
    fun filterPair(): Pair<File, File>? {
        val set = current() ?: return null
        val filters = File(set, FILTERS)
        val cosmetic = File(set, COSMETIC)
        return (filters to cosmetic).takeIf { filters.isFile && filters.length() > 0 && cosmetic.isFile && cosmetic.length() > 0 }
    }

    /**
     * Makes [wanted] (name to SHA-256) the current set. Files that didn't
     * change are kept; the rest come from [download]. Returns false if
     * nothing changed. Throws, leaving the old set in use, if a file can't
     * be had or arrives damaged.
     */
    fun install(wanted: Map<String, String>, download: (String) -> File): Boolean {
        val old = current()
        fun kept(name: String): File? =
            old?.let { File(it, name) }?.takeIf { it.isFile && ListUpdater.sha256(it) == wanted[name] }
        if (wanted.isEmpty() || wanted.keys.all { kept(it) != null }) return false
        // What an interrupted update or the update before last left behind.
        folder.listFiles()?.forEach { if (it != old && it != pointer) it.deleteRecursively() }
        val next = File(folder, PREFIX + System.currentTimeMillis()).let { if (it == old) File(folder, it.name + "b") else it }
        try {
            for ((name, sum) in wanted) {
                val target = File(next, name).apply { parentFile?.mkdirs() }
                val source = kept(name) ?: download(name)
                source.inputStream().use { input ->
                    FileOutputStream(target).use { out ->
                        input.copyTo(out)
                        // On the disk before "current" names it, in case the phone dies.
                        out.fd.sync()
                    }
                }
                if (!source.path.startsWith(folder.path)) source.delete()
                check(ListUpdater.sha256(target) == sum) { "$name arrived damaged" }
            }
            val temp = File(folder, "current.new")
            FileOutputStream(temp).use { out ->
                out.write(next.name.toByteArray())
                out.fd.sync()
            }
            check(temp.renameTo(pointer)) { "The new lists couldn't be put in place" }
        } catch (e: Exception) {
            next.deleteRecursively()
            throw e
        }
        return true
    }

    companion object {
        const val FILTERS = "android/filters.txt"
        const val COSMETIC = "android/cosmetic.txt"
        private const val PREFIX = "set-"

        fun of(context: Context) = ListStore(File(context.filesDir, "signed-lists"))
    }
}

/**
 * Known phishing and malware hosts, as sorted 8-byte SHA-256 prefixes
 * (see onebrowser-lists/tools/build_phishing.py). Safe to read from any thread.
 */
class PhishingList(bytes: ByteArray?) {
    private val hashes: LongArray = if (bytes == null || bytes.size % 8 != 0) LongArray(0) else {
        val buffer = ByteBuffer.wrap(bytes)
        LongArray(bytes.size / 8) { buffer.long }
    }

    val size: Int get() = hashes.size

    /** True if the host or any domain above it is on the list. */
    fun contains(host: String): Boolean {
        if (hashes.isEmpty()) return false
        var parts = host.lowercase().removePrefix("www.").split('.')
        while (parts.size >= 2) {
            if (search(hash(parts.joinToString("."))) ) return true
            parts = parts.drop(1)
        }
        return false
    }

    /** Unsigned binary search: the file is sorted as unsigned 64-bit numbers. */
    private fun search(value: Long): Boolean {
        var low = 0
        var high = hashes.size - 1
        while (low <= high) {
            val mid = (low + high) ushr 1
            val cmp = java.lang.Long.compareUnsigned(hashes[mid], value)
            when {
                cmp == 0 -> return true
                cmp < 0 -> low = mid + 1
                else -> high = mid - 1
            }
        }
        return false
    }

    companion object {
        fun hash(host: String): Long =
            ByteBuffer.wrap(MessageDigest.getInstance("SHA-256").digest(host.toByteArray())).long
    }
}
