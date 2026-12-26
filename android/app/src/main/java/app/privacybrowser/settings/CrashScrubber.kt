package app.privacybrowser.settings

import java.util.Collections
import java.util.IdentityHashMap

/**
 * Takes personal details out of crashes. One Browser sends no crash reports
 * itself, but Android passes crashes on to Google Play when the person shares
 * diagnostics with Google, and an error message can hold a web address. So
 * Android gets the same crash, with those details taken out of its messages.
 * The same rules are in the iPhone/Mac and Windows apps.
 */
object CrashScrubber {
    /** Call first at launch, so a crash while starting up is covered too. */
    fun install() {
        val system = Thread.getDefaultUncaughtExceptionHandler() ?: return
        if (system !is Handler) Thread.setDefaultUncaughtExceptionHandler(Handler(system))
    }

    /** Hands each crash on to Android's own handler, which reports it and ends the app. */
    private class Handler(private val system: Thread.UncaughtExceptionHandler) : Thread.UncaughtExceptionHandler {
        /** Made ahead, for a crash that can't be copied, as when memory has run out. */
        private val unreadable = Scrubbed("Unreadable crash", null, emptyArray())

        override fun uncaughtException(thread: Thread, e: Throwable) {
            val crash = try {
                clean(e)
            } catch (_: Throwable) {
                unreadable
            }
            system.uncaughtException(thread, crash)
        }
    }

    /** Stands in for an exception: prints the same, but with the scrubbed message. */
    private class Scrubbed(private val kind: String, message: String?, trace: Array<StackTraceElement>) : Throwable(message) {
        init {
            stackTrace = trace
        }

        /** Not its own trace: the crash's is used, and taking one for each cause costs memory. */
        override fun fillInStackTrace(): Throwable = this

        override fun toString() = if (message == null) kind else "$kind: $message"
    }

    /** A copy of a crash with every message scrubbed, those of its causes and suppressed exceptions too. */
    internal fun clean(e: Throwable): Throwable = clean(e, Collections.newSetFromMap(IdentityHashMap()))

    private fun clean(e: Throwable, seen: MutableSet<Throwable>): Throwable {
        seen.add(e)
        // A message can hold a whole page; its start says enough.
        val message = runCatching { e.localizedMessage?.let { scrub(it.take(2_000)) } }.getOrDefault("[unreadable]")
        val copy = Scrubbed(e.javaClass.name, message, e.stackTrace)
        // Exceptions can point at each other in a circle, which Android would follow for ever.
        e.cause?.let { if (it !in seen) copy.initCause(clean(it, seen)) }
        for (other in e.suppressed) if (other !in seen) copy.addSuppressed(clean(other, seen))
        return copy
    }

    private val installFolder = Regex("""/data/app/(?:~~[^/\s]+/)?[^/\s]+""")
    private fun hideInstallFolder(path: String) = installFolder.replace(path, "/data/app/[app]")

    // Code files and libraries look like host names ("TabManager.kt");
    // these endings are kept so stack-related text stays readable.
    private val codeEndings = setOf(
        "swift", "m", "mm", "h", "c", "cc", "cpp", "go", "kt", "java", "cs",
        "js", "json", "plist", "xml", "framework", "dylib", "so", "dll", "exe", "app", "xcframework",
    )

    private val rules = listOf(
        // Any address with a scheme: web pages, proxies, servers.
        Regex("""[a-zA-Z][a-zA-Z0-9+.-]*://\S+""") to "[url]",
        Regex("""[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}""") to "[email]",
        Regex("""\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b""") to "[ip]",
        Regex("""\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\b""") to "[ip]",
        Regex("""\b[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*::(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?\b""") to "[ip]",
        // Home folders carry the user's account name.
        Regex("""/Users/[^/\s]+""") to "/Users/[user]",
        Regex("""(?i)[A-Z]:\\Users\\[^\\\s]+""") to """C:\Users\[user]""",
    )

    private val host = Regex("""\b(?:[A-Za-z0-9-]+\.)+([a-z]{2,})(?::\d+)?\b""")

    /** Text with web addresses, host names, IP addresses, email addresses and account names replaced. */
    fun scrub(text: String): String {
        var result = hideInstallFolder(text)
        for ((regex, replacement) in rules) {
            result = regex.replace(result) { replacement }
        }
        return host.replace(result) { m ->
            if (m.groupValues[1].lowercase() in codeEndings) m.value else "[host]"
        }
    }
}
