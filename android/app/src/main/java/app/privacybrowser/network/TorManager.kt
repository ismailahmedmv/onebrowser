package app.privacybrowser.network

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import java.io.File
import java.util.concurrent.Executors
import net.freehaven.tor.control.RawEventListener
import net.freehaven.tor.control.TorControlConnection
import org.json.JSONArray
import org.torproject.jni.TorService

/**
 * Built-in Tor (tor-android). Tor runs in this app's process; its SOCKS port
 * goes to the network engine, which sends Tor profiles' traffic there.
 * Settings are written to Tor's torrc before it starts and applied live with
 * SETCONF afterwards. Turning Tor off pauses it (DisableNetwork).
 */
class TorManager(private val context: Context) {
    sealed interface State {
        data object Off : State
        data class Starting(val progress: Int, val summary: String) : State
        data object Ready : State
        data class Failed(val message: String) : State
    }

    var state by mutableStateOf<State>(State.Off)
        private set
    var socksPort by mutableStateOf(0)
        private set
    /** Why Tor can't start with the chosen settings. */
    var problem by mutableStateOf<String?>(null)

    var onSocksPortChange: ((Int) -> Unit)? = null
    /** Tor has connected. */
    var onReady: (() -> Unit)? = null
    /** Tor uses other circuits now (a new address, exit country or bridge). Not on the main thread. */
    var onRouteChange: (() -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var bound = false
    @Volatile private var control: TorControlConnection? = null
    private var controlSocket: LocalSocket? = null
    private var transportPorts = "{}"
    private var pending: List<Pair<String, String>> = emptyList()

    private val transportDir get() = File(context.filesDir, "tor-transports").apply { mkdirs() }

    /**
     * Starts Tor, or applies new settings if it's running. Call on the main
     * thread. [bridges] may throw when a bridge is wanted and there is none;
     * Tor then stays off the network instead of connecting without it.
     */
    fun apply(enabled: Boolean, exitCountry: String, bridges: () -> List<String>) {
        if (!enabled) {
            if (bound) setConf(listOf("DisableNetwork" to "1"))
            state = State.Off
            return
        }
        problem = null
        val options = try {
            options(exitCountry, bridges())
        } catch (e: Exception) {
            if (bound) setConf(listOf("DisableNetwork" to "1"))
            state = State.Failed(e.message ?: "Tor settings aren't valid.")
            return
        }
        if (!bound) {
            start(options)
        } else {
            val reset = listOf("ExitNodes" to "", "StrictNodes" to "0", "UseBridges" to "0")
            setConf(reset + options + ("DisableNetwork" to "0"))
            if (state !is State.Ready) state = State.Starting(0, "Connecting")
            // Another try, if Tor hadn't started before.
            if (control == null) worker.execute(::connect)
        }
    }

    private fun options(exitCountry: String, bridges: List<String>): List<Pair<String, String>> {
        if (bridges.isNotEmpty() && transportPorts == "{}") {
            transportPorts = onecore.Onecore.startBridgeTransports(transportDir.absolutePath)
        }
        val text = onecore.Onecore.torrcOptions(exitCountry, JSONArray(bridges).toString(), transportPorts)
        return text.lines().mapNotNull { line ->
            val space = line.indexOf(' ')
            if (space <= 0) null else line.substring(0, space) to line.substring(space + 1)
        }
    }

    private fun start(options: List<Pair<String, String>>) {
        state = State.Starting(0, "Starting")
        // Tor reads this file when it starts.
        val torrc = buildString {
            appendLine("SocksPort auto IsolateSOCKSAuth")
            appendLine("ClientUseIPv6 1")
            appendLine("AvoidDiskWrites 1")
            val geoip = TorAssets.geoip(context)
            if (geoip != null) {
                appendLine("GeoIPFile ${geoip.first.absolutePath}")
                appendLine("GeoIPv6File ${geoip.second.absolutePath}")
            }
            options.forEach { (key, value) -> appendLine("$key $value") }
        }
        TorService.getTorrc(context).writeText(torrc)
        TorService.getDefaultsTorrc(context).writeText("DNSPort 0\nTransPort 0\n")

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                if (intent.getStringExtra(TorService.EXTRA_STATUS) == TorService.STATUS_ON) {
                    worker.execute(::readSocksPort)
                }
            }
        }
        ContextCompat.registerReceiver(context, receiver, IntentFilter(TorService.ACTION_STATUS), ContextCompat.RECEIVER_NOT_EXPORTED)

        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                worker.execute(::connect)
            }

            override fun onServiceDisconnected(name: ComponentName) {
                control = null
                onecore.Onecore.setTorControl("", "")
                main.post { state = State.Failed("Tor stopped.") }
            }
        }
        val intent = Intent(context, TorService::class.java)
        bound = if (Build.VERSION.SDK_INT >= 29) {
            context.bindService(intent, Context.BIND_AUTO_CREATE, worker, connection)
        } else {
            context.bindService(intent, connection, Context.BIND_AUTO_CREATE)
        }
    }

    /**
     * Opens a control connection of the app's own, on [worker]. TorService makes
     * one too, but gives up for good if Tor takes over 10 seconds to start, as
     * it can on a slow phone.
     */
    private fun connect() {
        if (control != null) return
        val path = File(TorService.getTorrc(context).parentFile, "data/ControlSocket").path
        val end = SystemClock.elapsedRealtime() + 90_000
        while (SystemClock.elapsedRealtime() < end) {
            val socket = LocalSocket()
            val conn = runCatching {
                socket.connect(LocalSocketAddress(path, LocalSocketAddress.Namespace.FILESYSTEM))
                TorControlConnection(socket.inputStream, socket.outputStream).apply {
                    launchThread(true)
                    authenticate(ByteArray(0))
                }
            }.getOrNull()
            if (conn == null) {
                runCatching { socket.close() }
                Thread.sleep(200)
                continue
            }
            controlSocket = socket
            control = conn
            // For the engine's own connection, which gives profiles with a
            // country their circuits. TorService lets this app in without a cookie.
            onecore.Onecore.setTorControl("unix:$path", "")
            watch(conn)
            readSocksPort()
            runCatching { conn.getInfo("status/bootstrap-phase") }.getOrNull()?.let(::showProgress)
            if (pending.isNotEmpty()) setConf(pending)
            return
        }
        main.post { if (state !is State.Off) state = State.Failed("Tor didn't start.") }
    }

    private fun watch(conn: TorControlConnection) {
        conn.addRawEventListener(object : RawEventListener {
            override fun onEvent(keyword: String, data: String) {
                // e.g. "NOTICE BOOTSTRAP PROGRESS=45 TAG=loading_descriptors SUMMARY=\"Loading relay descriptors\""
                if (keyword == "STATUS_CLIENT") showProgress(data)
            }
        })
        runCatching { conn.setEvents(listOf("STATUS_CLIENT")) }
    }

    private fun showProgress(data: String) {
        if (!data.contains("BOOTSTRAP")) return
        val progress = Regex("PROGRESS=(\\d+)").find(data)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val summary = Regex("SUMMARY=\"([^\"]*)\"").find(data)?.groupValues?.get(1).orEmpty()
        main.post {
            if (state is State.Off) return@post
            state = if (progress >= 100) State.Ready else State.Starting(progress, summary)
            if (progress >= 100) onReady?.invoke()
        }
    }

    private fun readSocksPort() {
        val conn = control ?: return
        val listeners = runCatching { conn.getInfo("net/listeners/socks") }.getOrNull() ?: return
        // "\"127.0.0.1:9050\"" or several, space-separated.
        val port = listeners.split(' ').firstOrNull()?.trim('"')?.substringAfterLast(':')?.toIntOrNull() ?: return
        main.post {
            if (socksPort != port) {
                socksPort = port
                onSocksPortChange?.invoke(port)
            }
        }
    }

    private fun setConf(confs: List<Pair<String, String>>) {
        val conn = control
        if (conn == null) {
            pending = confs
            return
        }
        pending = emptyList()
        worker.execute {
            runCatching {
                conn.setConf(confLines(confs))
            }.onSuccess {
                onRouteChange?.invoke()
                // Turning Tor back on opens a new SOCKS port, and Tor doesn't
                // report again that it had already connected.
                if (("DisableNetwork" to "0") in confs) {
                    readSocksPort()
                    runCatching { conn.getInfo("status/bootstrap-phase") }.getOrNull()?.let(::showProgress)
                }
            }.onFailure { e ->
                // Tor still has the old country or bridges, so it stops
                // rather than going on with them.
                runCatching { conn.setConf(confLines(listOf("DisableNetwork" to "1"))) }
                main.post { state = State.Failed(e.message ?: "Tor didn't accept the settings.") }
            }
        }
    }

    /** Asks Tor for new circuits, so Tor tabs get a new address. */
    fun newIdentity() {
        val conn = control ?: return
        worker.execute { runCatching { conn.signal("NEWNYM") }.onSuccess { onRouteChange?.invoke() } }
    }

    companion object {
        /**
         * Settings as jtorctl takes them, "Key value", which it quotes itself.
         * The space stays without a value too (jtorctl fails on a bare "Key"):
         * that sends Key="", which clears a list such as ExitNodes.
         */
        internal fun confLines(confs: List<Pair<String, String>>) = confs.map { (key, value) -> "$key $value" }
    }
}

/** Tor's GeoIP files and the built-in bridges, from the app's assets (tools/fetch_tor_assets.sh). */
object TorAssets {
    /** Copies the GeoIP files out of the assets once, so Tor can read them. */
    fun geoip(context: Context): Pair<File, File>? = runCatching {
        val dir = File(context.filesDir, "tor-geoip").apply { mkdirs() }
        val files = listOf("geoip", "geoip6").map { name ->
            val out = File(dir, name)
            if (!out.exists() || out.length() == 0L) {
                context.assets.open("tor/$name").use { input -> out.outputStream().use(input::copyTo) }
            }
            out
        }
        files[0] to files[1]
    }.getOrNull()

    /**
     * The built-in bridges of one type: the [fetched] ones if they're
     * [newer] than the app, otherwise the ones in the app. The other list
     * fills in if the first has none.
     */
    fun builtinBridges(context: Context, transport: String, fetched: String, newer: Boolean): List<String> {
        fun lines(json: String?) = runCatching {
            val array = org.json.JSONObject(json ?: "{}").optJSONArray(transport) ?: JSONArray()
            (0 until array.length()).map(array::getString)
        }.getOrDefault(emptyList())
        val own = runCatching { context.assets.open("tor-bridges.json").bufferedReader().readText() }.getOrNull()
        return if (newer) lines(fetched).ifEmpty { lines(own) } else lines(own).ifEmpty { lines(fetched) }
    }
}
