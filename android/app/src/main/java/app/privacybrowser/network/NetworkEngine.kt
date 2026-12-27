package app.privacybrowser.network

import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.Executor
import org.json.JSONArray
import org.json.JSONObject

/**
 * Runs the network engine (netcore/, built by tools/build_netcore.sh as
 * onecore.aar) and points every WebView at it with ProxyController. WebViews
 * sign in to the engine when it asks (HTTP 407): with their country profile's
 * id where each profile has its own WebView profile, otherwise as "app",
 * which follows the app-wide profile.
 */
class NetworkEngine {
    sealed interface State {
        data object Stopped : State
        data class Running(val port: Int) : State
        data class Failed(val message: String) : State
    }

    var state by mutableStateOf<State>(State.Stopped)
        private set
    /** True once the WebViews' proxy setting is in place, so pages can load. */
    var proxyReady by mutableStateOf(false)
        private set

    val token: String = ByteArray(24).also { SecureRandom().nextBytes(it) }
        .joinToString("") { "%02x".format(it) }

    /** Whether this device's WebView can be pointed at the engine at all. */
    val proxySupported: Boolean = runCatching { WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE) }.getOrDefault(false)

    private val engine: onecore.Engine? = runCatching { onecore.Onecore.newEngine() }.getOrNull()
    private val main = Handler(Looper.getMainLooper())
    private val mainExecutor = Executor { main.post(it) }
    private val waiting = mutableListOf<() -> Unit>()
    private var overridePort = -1

    val dnsPresets: List<DnsPreset> = runCatching { DnsPreset.parseList(onecore.Onecore.dnsPresetsJSON()) }
        .getOrDefault(emptyList())

    val port: Int? get() = (state as? State.Running)?.port

    /** Starts the engine, or applies a new config. Call on the main thread. */
    fun apply(configJson: String) {
        val engine = engine ?: run {
            refuse("The network engine is missing from this build.")
            return
        }
        try {
            val port = engine.start(configJson).toInt()
            state = State.Running(port)
            pointWebViewsAt(port)
        } catch (e: Exception) {
            refuse(e.message ?: "The network engine didn't start.")
        }
    }

    /** Closes a profile's open connections, so pages make new ones. */
    fun closeConnections(profileId: String) {
        engine?.closeProfileConnections(profileId)
    }

    /**
     * Keeps Android's own video player from going around the profiles. WebView
     * hands it HLS streams (.m3u8), and it asks for them from this app with
     * Java's proxy setting, not WebView's. It can't sign in to the engine as
     * the right tab, so while [mayLeak] says yes it gets a dead port: the
     * stream doesn't play, but the site never sees the real address. Nothing
     * else in the app uses Java's setting.
     */
    fun guardVideoPlayer(mayLeak: () -> Boolean) {
        val system = java.net.ProxySelector.getDefault()
        java.net.ProxySelector.setDefault(object : java.net.ProxySelector() {
            override fun select(uri: java.net.URI): List<java.net.Proxy> {
                val open = runCatching { state !is State.Failed && !mayLeak() }.getOrDefault(false)
                return if (open) system?.select(uri) ?: listOf(java.net.Proxy.NO_PROXY)
                else listOf(java.net.Proxy(java.net.Proxy.Type.HTTP, java.net.InetSocketAddress.createUnresolved("127.0.0.1", DEAD_PORT)))
            }

            override fun connectFailed(uri: java.net.URI?, address: java.net.SocketAddress?, e: java.io.IOException?) = Unit
        })
    }

    /**
     * Stops all pages until the next [apply] that works. The engine would
     * otherwise go on with its old settings, which could be Direct while the
     * app shows Tor or a server.
     */
    fun refuse(message: String) {
        state = State.Failed(message)
        pointWebViewsAt(DEAD_PORT)
    }

    /** Runs [block] once WebViews go through the engine, so nothing loads around it. */
    fun whenReady(block: () -> Unit) {
        if (proxyReady || !proxySupported) block() else waiting.add(block)
    }

    private fun pointWebViewsAt(port: Int) {
        if (!proxySupported || port == overridePort) return
        overridePort = port
        val config = ProxyConfig.Builder()
            .addProxyRule("http://127.0.0.1:$port")
            // Also for 127.0.0.1 and localhost, which otherwise skip the proxy:
            // the engine refuses them, so no page reaches this phone's own servers.
            .removeImplicitRules()
            .build()
        ProxyController.getInstance().setProxyOverride(config, mainExecutor) {
            proxyReady = true
            val run = waiting.toList()
            waiting.clear()
            run.forEach { it() }
        }
    }

    // region Downloads

    /**
     * Downloads [url] to [dest] through the engine, signed in as [user] like
     * the tab it came from, so files take the tab's country, Tor or private
     * DNS route. Blocks: call off the main thread. Throws on failure.
     */
    fun download(id: String, user: String, url: String, headersJson: String, dest: String, onProgress: (Long, Long) -> Unit) {
        val engine = engine ?: throw IllegalStateException("The network engine is missing from this build.")
        engine.download(id, user, url, headersJson, dest, object : onecore.DownloadListener {
            override fun progress(done: Long, total: Long) = onProgress(done, total)
        })
    }

    fun cancelDownload(id: String) {
        runCatching { onecore.Onecore.cancelDownload(id) }
    }

    // endregion

    // region Tests and imports

    data class TestResult(
        val ok: Boolean,
        val latencyMs: Long = 0,
        val ip: String? = null,
        val country: String? = null,
        val error: String? = null,
        val sshHostKey: String? = null,
    )

    /** Connects through a profile and reports the address and country sites see. Call off the main thread. */
    fun test(profileId: String): TestResult {
        val engine = engine ?: return TestResult(false, error = "The network engine is missing.")
        return runCatching {
            val o = JSONObject(engine.testProfile(profileId, 20_000))
            TestResult(
                ok = o.optBoolean("ok"),
                latencyMs = o.optLong("latencyMs"),
                ip = o.optString("ip").ifBlank { null },
                country = o.optString("country").ifBlank { null },
                error = o.optString("error").ifBlank { null },
                sshHostKey = o.optString("sshHostKey").ifBlank { null },
            )
        }.getOrElse { TestResult(false, error = it.message) }
    }

    sealed interface Account {
        data class Webshare(val apiKey: String) : Account
        data class NordSocks(val user: String, val password: String) : Account
        data class NordHttps(val user: String, val password: String, val country: String) : Account
        data class Pia(val user: String, val password: String) : Account
    }

    companion object {
        /** A port nothing listens on: pages fail instead of leaking. */
        const val DEAD_PORT = 9
        /** The user name for "whatever the app-wide profile is" (engine AppUser). */
        const val APP_USER = "app"
        /** The name the engine asks for a sign-in with (netcore/server.go). */
        const val REALM = "One Browser"

        /** Reads a vless://, socks5://, http(s)://, ssh:// link or host:port:user:pass. */
        fun parseLink(link: String): CountryProfile {
            val json = JSONObject(onecore.Onecore.parseLink(link))
            json.put("id", UUID.randomUUID().toString())
            return CountryProfile(json)
        }

        /** Lists the servers in an account the user already has. Call off the main thread. */
        fun importAccount(account: Account): List<CountryProfile> {
            val json = when (account) {
                is Account.Webshare -> onecore.Onecore.webshareProxies(account.apiKey)
                is Account.NordSocks -> onecore.Onecore.nordVPNSocksServers(account.user, account.password)
                is Account.NordHttps -> onecore.Onecore.nordVPNHTTPSServers(account.user, account.password, account.country, 3)
                is Account.Pia -> onecore.Onecore.piaSocksServers(account.user, account.password)
            }
            val array = JSONArray(json)
            return (0 until array.length()).map {
                CountryProfile(array.getJSONObject(it).put("id", UUID.randomUUID().toString()))
            }
        }
    }

    // endregion
}
