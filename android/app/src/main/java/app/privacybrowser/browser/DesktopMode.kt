package app.privacybrowser.browser

import android.content.Context
import android.webkit.WebSettings

/** Request Desktop Website: the user agent a desktop Chrome on Linux sends. */
object DesktopMode {
    private var cached: String? = null

    fun userAgent(context: Context): String =
        cached ?: desktopUserAgent(WebSettings.getDefaultUserAgent(context)).also { cached = it }

    /**
     * Turns WebView's own user agent into a desktop one, keeping the same
     * Chrome version so sites don't treat the browser as out of date.
     */
    fun desktopUserAgent(mobile: String): String {
        val chrome = Regex("Chrome/([\\d.]+)").find(mobile)?.groupValues?.get(1) ?: "131.0.0.0"
        val major = chrome.substringBefore('.')
        return "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) " +
            "Chrome/$major.0.0.0 Safari/537.36"
    }
}
