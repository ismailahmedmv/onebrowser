package app.privacybrowser.blocking

import android.net.Uri
import app.privacybrowser.settings.SearchEngine

/** Small helpers for hosts and sites. */
object Site {
    /** Lowercased host without a leading "www.". */
    fun normalized(host: String): String = host.lowercase().removePrefix("www.")

    /** A rough registrable domain ("news.bbc.co.uk" -> "bbc.co.uk"). */
    fun base(host: String): String {
        val labels = host.lowercase().split('.').filter { it.isNotEmpty() }
        if (labels.size <= 2) return labels.joinToString(".")
        val n = labels.size
        val secondLevel = setOf("co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go")
        return if (labels[n - 1].length == 2 && labels[n - 2] in secondLevel) {
            labels.takeLast(3).joinToString(".")
        } else {
            labels.takeLast(2).joinToString(".")
        }
    }

    fun isLocal(host: String): Boolean {
        val h = host.lowercase()
        if (h == "localhost" || h.endsWith(".local") || h.endsWith(".localhost")) return true
        val parts = h.split('.').mapNotNull { it.toIntOrNull() }
        if (parts.size != 4) return false
        return parts[0] == 10 || parts[0] == 127 ||
            (parts[0] == 192 && parts[1] == 168) ||
            (parts[0] == 172 && parts[1] in 16..31)
    }
}

/** Turns what the user typed into a web address or a search. */
object AddressParser {
    fun urlFor(input: String, engine: SearchEngine): String? {
        val text = input.trim()
        if (text.isEmpty()) return null
        val uri = Uri.parse(text)
        val scheme = uri.scheme?.lowercase()
        if ((scheme == "http" || scheme == "https") && !uri.host.isNullOrEmpty()) return text
        if (' ' !in text && looksLikeHost(text)) return "https://$text"
        return engine.searchUrl(text)
    }

    fun looksLikeHost(text: String): Boolean {
        val host = text.substringBefore('/').substringBefore(':')
        if (host.equals("localhost", ignoreCase = true)) return true
        val labels = host.split('.')
        if (labels.size == 4 && labels.all { it.toIntOrNull() != null }) return true
        if (labels.size < 2 || labels.any { it.isEmpty() }) return false
        val tld = labels.last()
        return tld.length >= 2 && tld.all { it.isLetter() }
    }
}

/** Removes tracking parameters such as utm_source and fbclid from links. */
object LinkCleaner {
    private val names = setOf(
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid",
        "twclid", "ttclid", "li_fat_id", "igshid", "mc_cid", "mc_eid", "_hsenc", "_hsmi",
        "mkt_tok", "vero_id", "vero_conv", "oly_anon_id", "oly_enc_id", "wickedid",
        "rb_clickid", "s_cid", "_openstat", "srsltid",
    )

    fun isTracking(name: String): Boolean {
        val lower = name.lowercase()
        return lower in names || lower.startsWith("utm_")
    }

    /** The cleaned address, or null when there was nothing to remove. */
    fun clean(url: String): String? {
        val uri = Uri.parse(url)
        val query = uri.encodedQuery ?: return null
        val parts = query.split('&')
        val kept = parts.filter { part ->
            val name = Uri.decode(part.substringBefore('='))
            !isTracking(name)
        }
        if (kept.size == parts.size) return null
        return uri.buildUpon()
            .encodedQuery(kept.joinToString("&").ifEmpty { null })
            .build()
            .toString()
    }
}
