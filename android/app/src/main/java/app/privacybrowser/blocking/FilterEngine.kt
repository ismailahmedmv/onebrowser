package app.privacybrowser.blocking

/**
 * Request kinds, as bits. The values match tools/build_blocklists.py.
 */
object RequestType {
    const val SCRIPT = 1 shl 0
    const val IMAGE = 1 shl 1
    const val STYLESHEET = 1 shl 2
    const val FONT = 1 shl 3
    const val MEDIA = 1 shl 4
    const val SUBDOCUMENT = 1 shl 5
    const val XHR = 1 shl 6
    const val WEBSOCKET = 1 shl 7
    const val PING = 1 shl 8
    const val OBJECT = 1 shl 9
    const val OTHER = 1 shl 10
    const val POPUP = 1 shl 11
    const val DOCUMENT = 1 shl 12

    /** Android doesn't say what a request is for; this is what it could be. */
    const val UNKNOWN = SCRIPT or XHR or OTHER or PING or OBJECT

    private val SCRIPT_EXT = setOf("js", "mjs")
    private val IMAGE_EXT = setOf("png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "avif", "bmp")
    private val FONT_EXT = setOf("woff", "woff2", "ttf", "otf", "eot")
    private val MEDIA_EXT = setOf("mp4", "webm", "m3u8", "mp3", "m4a", "m4s", "ogg", "wav", "mpd", "ts")

    /**
     * Guesses the kind of a WebView request from its headers and address,
     * the way other WebView blockers do.
     */
    fun infer(url: String, headers: Map<String, String>, isMainFrame: Boolean): Int {
        if (isMainFrame) return DOCUMENT
        var dest: String? = null
        var accept: String? = null
        for ((key, value) in headers) {
            when (key.lowercase()) {
                "sec-fetch-dest" -> dest = value.lowercase()
                "accept" -> accept = value.lowercase()
            }
        }
        when (dest) {
            "script", "worker", "sharedworker", "serviceworker" -> return SCRIPT
            "image" -> return IMAGE
            "style" -> return STYLESHEET
            "font" -> return FONT
            "audio", "video", "track" -> return MEDIA
            "iframe", "frame", "document" -> return SUBDOCUMENT
            "object", "embed" -> return OBJECT
            "empty" -> return XHR or PING or WEBSOCKET
        }
        if (accept != null) {
            if (accept.startsWith("text/css")) return STYLESHEET
            if (accept.startsWith("image/")) return IMAGE
            if (accept.startsWith("text/html")) return SUBDOCUMENT
        }
        val path = url.substringBefore('?').substringBefore('#').substringAfter("://").substringAfter('/', "")
        val ext = path.substringAfterLast('/').substringAfterLast('.', "").lowercase()
        return when (ext) {
            in SCRIPT_EXT -> SCRIPT
            in IMAGE_EXT -> IMAGE
            "css" -> STYLESHEET
            in FONT_EXT -> FONT
            in MEDIA_EXT -> MEDIA
            else -> UNKNOWN
        }
    }
}

/**
 * Matches requests against EasyList-style network rules, converted by
 * tools/build_blocklists.py into assets/filters.txt. Pure Kotlin, so it
 * runs in unit tests; safe to read from many threads once [load] returns.
 */
class FilterEngine {
    private val anyParty = HashSet<String>()
    private val thirdParty = HashSet<String>()
    private val blocks = RuleIndex()
    private val allows = RuleIndex()
    private val importants = RuleIndex()
    private val pageAllows = ArrayList<Rule>()

    /** Domains on the list, for Settings. */
    val domainCount: Int get() = anyParty.size + thirdParty.size
    var ruleCount = 0
        private set

    fun load(lines: Sequence<String>) {
        for (line in lines) {
            if (line.isEmpty() || line[0] == '#') continue
            val parts = line.split('\t')
            when (parts[0]) {
                "D" -> anyParty.add(parts[1])
                "T" -> thirdParty.add(parts[1])
                "B", "A", "I" -> {
                    if (parts.size < 6) continue
                    val rule = Rule.parse(parts) ?: continue
                    ruleCount++
                    when {
                        rule.pageOptions != 0 || (rule.allow && rule.types and RequestType.DOCUMENT != 0) ->
                            pageAllows.add(rule)
                        rule.allow -> allows.add(rule)
                        rule.important -> importants.add(rule)
                        else -> blocks.add(rule)
                    }
                }
            }
        }
    }

    /** True when the host or one of its parent domains is on the domain list. */
    fun isListed(host: String): Boolean =
        suffixes(host.lowercase()).any { it in anyParty || it in thirdParty }

    /**
     * Decides whether to block a request.
     * @param pageHost the host of the page (top frame) making the request
     * @param thirdParty whether the request goes to another site than the page
     */
    fun shouldBlock(url: String, host: String, pageUrl: String?, pageHost: String?, type: Int, thirdParty: Boolean): Boolean {
        val lowerUrl = url.lowercase()
        val lowerHost = host.lowercase()
        val page = pageHost?.lowercase()
        val request = Request(url, lowerUrl, page, type, thirdParty)
        if (importants.matches(request)) return true
        if (pageUrl != null && pageAllowed(pageUrl, page, PAGE_DOCUMENT)) return false
        val listed = type != RequestType.DOCUMENT && suffixes(lowerHost).any { domain ->
            domain in anyParty || (thirdParty && domain in this.thirdParty)
        }
        if (!listed && !blocks.matches(request)) return false
        return !allows.matches(request)
    }

    /** Whether a window a page opens should be stopped. */
    fun shouldBlockPopup(url: String, host: String, openerUrl: String?, openerHost: String?, thirdParty: Boolean): Boolean {
        val lowerHost = host.lowercase()
        if (thirdParty && suffixes(lowerHost).any { it in anyParty || it in this.thirdParty }) {
            val request = Request(url, url.lowercase(), openerHost?.lowercase(), RequestType.POPUP, true)
            return !allows.matches(request)
        }
        return shouldBlock(url, host, openerUrl, openerHost, RequestType.POPUP, thirdParty)
    }

    /** 0 when element hiding applies, [HIDE_GENERIC] or [HIDE_ALL] when an exception turns it off. */
    fun hidingExceptions(pageUrl: String, pageHost: String?): Int {
        val page = pageHost?.lowercase()
        return when {
            pageAllowed(pageUrl, page, PAGE_ELEMHIDE) || pageAllowed(pageUrl, page, PAGE_DOCUMENT) -> HIDE_ALL
            pageAllowed(pageUrl, page, PAGE_GENERICHIDE) -> HIDE_GENERIC
            else -> 0
        }
    }

    private fun pageAllowed(pageUrl: String, pageHost: String?, kind: Int): Boolean {
        if (pageAllows.isEmpty()) return false
        val request = Request(pageUrl, pageUrl.lowercase(), pageHost, RequestType.DOCUMENT, false)
        return pageAllows.any { rule ->
            val ruleKind = if (rule.pageOptions != 0) rule.pageOptions else PAGE_DOCUMENT
            ruleKind == kind && rule.matches(request, ignoreType = true)
        }
    }

    internal class Request(
        val url: String,
        val lowerUrl: String,
        val pageHost: String?,
        val type: Int,
        val thirdParty: Boolean,
    ) {
        val tokens: List<String> by lazy { tokenize(lowerUrl) }
    }

    internal class Rule(
        val allow: Boolean,
        val important: Boolean,
        val types: Int,
        val party: Int,
        val include: Array<String>,
        val exclude: Array<String>,
        val matchCase: Boolean,
        val pageOptions: Int,
        val pattern: String,
    ) {
        private val regex: Regex by lazy { toRegex(pattern) }

        fun matches(request: Request, ignoreType: Boolean = false): Boolean {
            if (!ignoreType && types and request.type == 0) return false
            if (party == 1 && !request.thirdParty) return false
            if (party == 2 && request.thirdParty) return false
            if (include.isNotEmpty() || exclude.isNotEmpty()) {
                val page = request.pageHost ?: return include.isEmpty()
                if (exclude.any { hostMatches(page, it) }) return false
                if (include.isNotEmpty() && include.none { hostMatches(page, it) }) return false
            }
            if (pattern.isEmpty()) return true
            return regex.containsMatchIn(if (matchCase) request.url else request.lowerUrl)
        }

        /** The most specific word in the pattern, for the index; null if none is safe to use. */
        fun token(): String? {
            var best: String? = null
            var i = 0
            val p = pattern.lowercase()
            while (i < p.length) {
                if (!isTokenChar(p[i])) { i++; continue }
                val start = i
                while (i < p.length && isTokenChar(p[i])) i++
                val before = if (start == 0) null else p[start - 1]
                val after = if (i == p.length) null else p[i]
                // A word at the very start can be the tail of a longer word, unless anchored.
                val anchoredStart = (start == 2 && p.startsWith("||")) ||
                    (start == 1 && p.startsWith("|") && !p.startsWith("||"))
                val boundedBefore = anchoredStart || (before != null && before != '*' && before != '|')
                val boundedAfter = after != null && after != '*'
                if (!boundedBefore || !boundedAfter || i - start < 2) continue
                val word = p.substring(start, i)
                if (word in COMMON) continue
                if (best == null || word.length > best.length) best = word
            }
            return best
        }

        companion object {
            fun parse(parts: List<String>): Rule? {
                val types = parts[1].toIntOrNull() ?: return null
                val party = parts[2].toIntOrNull() ?: return null
                val include = ArrayList<String>()
                val exclude = ArrayList<String>()
                if (parts[3].isNotEmpty()) {
                    for (d in parts[3].split(',')) {
                        if (d.startsWith("~")) exclude.add(d.substring(1)) else include.add(d)
                    }
                }
                val flags = parts[4]
                val pageOptions = when {
                    'e' in flags -> PAGE_ELEMHIDE
                    'g' in flags -> PAGE_GENERICHIDE
                    else -> 0
                }
                return Rule(
                    allow = parts[0] == "A",
                    important = parts[0] == "I",
                    types = types,
                    party = party,
                    include = include.toTypedArray(),
                    exclude = exclude.toTypedArray(),
                    matchCase = 'c' in flags,
                    pageOptions = pageOptions,
                    pattern = parts.subList(5, parts.size).joinToString("\t"),
                )
            }
        }
    }

    /** Rules grouped by a word their address must contain, so few are tried per request. */
    internal class RuleIndex {
        private val byToken = HashMap<String, ArrayList<Rule>>()
        private val untokened = ArrayList<Rule>()

        fun add(rule: Rule) {
            val token = rule.token()
            if (token == null) untokened.add(rule) else byToken.getOrPut(token) { ArrayList(2) }.add(rule)
        }

        fun matches(request: Request): Boolean {
            if (byToken.isNotEmpty()) {
                for (token in request.tokens) {
                    val rules = byToken[token] ?: continue
                    for (rule in rules) if (rule.matches(request)) return true
                }
            }
            for (rule in untokened) if (rule.matches(request)) return true
            return false
        }
    }

    companion object {
        const val HIDE_GENERIC = 1
        const val HIDE_ALL = 2
        private const val PAGE_DOCUMENT = 3
        private const val PAGE_ELEMHIDE = 1
        private const val PAGE_GENERICHIDE = 2
        private val COMMON = setOf("http", "https", "www", "com", "js", "net", "org")

        internal fun isTokenChar(c: Char) = c in 'a'..'z' || c in '0'..'9' || c == '%'

        internal fun tokenize(url: String): List<String> {
            val out = ArrayList<String>(16)
            var i = 0
            while (i < url.length) {
                if (!isTokenChar(url[i])) { i++; continue }
                val start = i
                while (i < url.length && isTokenChar(url[i])) i++
                if (i - start >= 2) out.add(url.substring(start, i))
            }
            return out
        }

        /** example.com matches example.com and its subdomains. */
        internal fun hostMatches(host: String, domain: String): Boolean =
            host == domain || (host.endsWith(domain) && host[host.length - domain.length - 1] == '.')

        /** a.b.example.com, b.example.com, example.com (never the bare top-level domain). */
        internal fun suffixes(host: String): Sequence<String> = sequence {
            var candidate = host
            while (true) {
                yield(candidate)
                val dot = candidate.indexOf('.')
                if (dot < 0) break
                candidate = candidate.substring(dot + 1)
                if ('.' !in candidate) break
            }
        }

        /** Converts an Adblock Plus pattern to a regular expression. */
        internal fun toRegex(pattern: String): Regex {
            val sb = StringBuilder()
            var p = pattern
            if (p.startsWith("||")) {
                sb.append("^[a-z][a-z0-9+.-]*://+([^/?#]*\\.)?")
                p = p.substring(2)
            } else if (p.startsWith("|")) {
                sb.append('^')
                p = p.substring(1)
            }
            var end = ""
            if (p.endsWith("|")) {
                end = "$"
                p = p.dropLast(1)
            }
            for (c in p) {
                when (c) {
                    '*' -> sb.append(".*")
                    '^' -> sb.append("(?:[^a-zA-Z0-9_.%-]|$)")
                    in "\\.+?()[]{}$|/" -> sb.append('\\').append(c)
                    else -> sb.append(c)
                }
            }
            sb.append(end)
            // Patterns that ignore case are stored in lower case and run on the lower-case address.
            return Regex(sb.toString())
        }
    }
}
