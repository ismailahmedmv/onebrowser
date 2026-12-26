package app.privacybrowser.blocking

import java.util.Locale

/**
 * Element hiding: the ##selector rules from EasyList, converted by
 * tools/build_blocklists.py into assets/cosmetic.txt. Builds the style
 * sheet that hides ad boxes on a page. Pure Kotlin, safe to read from many
 * threads once [load] returns.
 */
class CosmeticFilter {
    private val generic = ArrayList<String>()
    private val specific = HashMap<String, ArrayList<String>>()
    /** Site -> generic selectors that must not apply there. */
    private val genericExceptions = HashMap<String, HashSet<String>>()
    @Volatile private var genericCss: String = ""

    val selectorCount: Int get() = generic.size + specific.values.sumOf { it.size }

    fun load(lines: Sequence<String>) {
        for (line in lines) {
            if (line.isEmpty() || line[0] == '#') continue
            val parts = line.split('\t', limit = 3)
            when (parts[0]) {
                "G" -> if (parts.size >= 2 && isSelector(parts[1])) generic.add(parts[1])
                "S" -> if (parts.size == 3 && isSelector(parts[2])) parts[1].split(',').forEach { domain ->
                    specific.getOrPut(domain) { ArrayList(2) }.add(parts[2])
                }
                "X" -> if (parts.size == 3) parts[1].split(',').forEach { domain ->
                    genericExceptions.getOrPut(domain) { HashSet(2) }.add(parts[2])
                }
            }
        }
        genericCss = styleSheet(generic)
    }

    /**
     * The style sheet for a page on [host]. [exceptions] is
     * [FilterEngine.hidingExceptions] for the page.
     */
    fun styleSheetFor(host: String, exceptions: Int = 0): String {
        if (exceptions == FilterEngine.HIDE_ALL) return ""
        val sites = FilterEngine.suffixes(host.lowercase()).toList()
        val out = StringBuilder()
        if (exceptions != FilterEngine.HIDE_GENERIC) {
            val skip = sites.mapNotNull { genericExceptions[it] }
            if (skip.isEmpty()) {
                out.append(genericCss)
            } else {
                out.append(styleSheet(generic.filter { selector -> skip.none { selector in it } }))
            }
        }
        val own = sites.flatMap { specific[it].orEmpty() }
        if (own.isNotEmpty()) out.append(styleSheet(own))
        return out.toString()
    }

    companion object {
        private const val PER_RULE = 200

        /** False for text that would end the hiding rule and start other CSS. */
        private fun isSelector(text: String): Boolean =
            '{' !in text && '}' !in text && "/*" !in text && !text.trimStart().startsWith('@')

        /**
         * Groups selectors into rules. One selector the browser doesn't
         * understand voids only its own group, not the whole sheet.
         */
        fun styleSheet(selectors: List<String>): String {
            val sb = StringBuilder()
            for (start in selectors.indices step PER_RULE) {
                selectors.subList(start, minOf(start + PER_RULE, selectors.size)).joinTo(sb, ",")
                sb.append("{display:none!important}\n")
            }
            return sb.toString()
        }

        /**
         * Script that adds the style sheet to the page. The sheet goes in as
         * a JSON string, so nothing in it can break out of the script.
         */
        fun injectionScript(css: String): String {
            val json = buildString {
                append('"')
                for (c in css) {
                    when {
                        c == '"' -> append("\\\"")
                        c == '\\' -> append("\\\\")
                        c == '\n' -> append("\\n")
                        c == '\r' -> append("\\r")
                        c == '<' -> append("\\u003c")
                        c == ' ' -> append("\\u2028")
                        c == ' ' -> append("\\u2029")
                        c < ' ' -> append(String.format(Locale.ROOT, "\\u%04x", c.code))
                        else -> append(c)
                    }
                }
                append('"')
            }
            return "(function(){if(document.getElementById('ob-hide'))return;" +
                "var s=document.createElement('style');s.id='ob-hide';s.textContent=$json;" +
                "(document.head||document.documentElement).appendChild(s);})();"
        }
    }
}
