package app.privacybrowser.settings

import android.content.Context
import app.privacybrowser.BuildConfig
import io.sentry.Sentry
import io.sentry.SentryEvent
import io.sentry.SentryOptions
import io.sentry.android.core.SentryAndroid
import io.sentry.protocol.App
import io.sentry.protocol.Contexts
import io.sentry.protocol.Device
import io.sentry.protocol.Message
import io.sentry.protocol.OperatingSystem

/**
 * Crash reports for fixing bugs, sent to Sentry only when the user has
 * turned on "Send crash reports". Nothing starts, and nothing leaves the
 * phone, while the switch is off.
 *
 * A report holds the crash itself (stack trace, app version, device model,
 * Android version) and nothing about the person: no browsing history, URLs,
 * page titles, search terms, proxy or server details, IP addresses or
 * identifiers. [CrashScrubber] removes anything like that from the text of a
 * report before it is sent. The same rules are in the iPhone/Mac and Windows
 * apps (CrashReporting.swift, CrashScrubber.cs).
 *
 * The DSN comes from sentryDsn in gradle.properties; empty leaves crash
 * reporting out of the build.
 */
object CrashReporting {
    val isAvailable: Boolean get() = BuildConfig.SENTRY_DSN.isNotEmpty()

    @Volatile private var running = false

    /** Starts or stops reporting to match the user's choice. */
    @Synchronized
    fun apply(context: Context, enabled: Boolean) {
        if (!isAvailable) return
        if (enabled && !running) {
            start(context.applicationContext)
        } else if (!enabled && running) {
            Sentry.close()
            running = false
        }
    }

    private fun start(context: Context) {
        SentryAndroid.init(context) { o ->
            o.dsn = BuildConfig.SENTRY_DSN
            o.release = "app.onebrowser@${BuildConfig.VERSION_NAME}+${BuildConfig.VERSION_CODE}"
            o.dist = BuildConfig.VERSION_CODE.toString()
            o.environment = if (BuildConfig.DEBUG) "debug" else "production"

            // Crashes only: no personal data, no activity trail, no
            // performance data, nothing added to the app's own requests.
            o.isSendDefaultPii = false
            o.isAttachServerName = false
            o.maxBreadcrumbs = 0
            o.isEnableActivityLifecycleBreadcrumbs = false
            o.isEnableAppLifecycleBreadcrumbs = false
            o.isEnableSystemEventBreadcrumbs = false
            o.isEnableAppComponentBreadcrumbs = false
            o.isEnableNetworkEventBreadcrumbs = false
            o.isEnableUserInteractionBreadcrumbs = false
            o.isEnableAutoSessionTracking = false
            o.isEnableUserInteractionTracing = false
            o.isEnableAutoActivityLifecycleTracing = false
            o.isEnableFramesTracking = false
            o.tracesSampleRate = null
            o.isAttachScreenshot = false
            o.isAttachViewHierarchy = false
            o.isCollectExternalStorageContext = false
            o.isEnableRootCheck = false
            o.setTracePropagationTargets(emptyList())

            o.beforeBreadcrumb = SentryOptions.BeforeBreadcrumbCallback { _, _ -> null }
            o.beforeSend = SentryOptions.BeforeSendCallback { event, _ -> CrashScrubber.clean(event) }
        }
        running = true
    }
}

/** Removes anything personal from a report before it is sent. */
object CrashScrubber {
    fun clean(event: SentryEvent): SentryEvent {
        event.user = null
        event.request = null
        event.breadcrumbs = null
        event.serverName = null
        event.extras = null
        event.transaction = null
        event.tags = null
        keepListed(event.contexts)
        event.message?.let { m ->
            event.message = Message().apply { formatted = scrub(m.formatted ?: m.message ?: "") }
        }
        event.exceptions?.forEach { e -> e.value = e.value?.let(::scrub) }
        // Crashes in native code name the app's folder, which is different on every phone.
        (event.exceptions.orEmpty().map { it.stacktrace } + event.threads.orEmpty().map { it.stacktrace })
            .flatMap { it?.frames.orEmpty() }
            .forEach { it.`package` = it.`package`?.let(::hideInstallFolder) }
        event.debugMeta?.images?.forEach {
            it.codeFile = it.codeFile?.let(::hideInstallFolder)
            it.debugFile = it.debugFile?.let(::hideInstallFolder)
        }
        return event
    }

    /**
     * Keeps only what the privacy policy says a report holds. Sentry also
     * adds an ID that stays the same for as long as the app is installed, the
     * time the phone started and more, and a later version may add others, so
     * this names what stays instead of what goes.
     */
    private fun keepListed(contexts: Contexts) {
        val device = contexts.device
        val system = contexts.operatingSystem
        val app = contexts.app
        contexts.keys().toList().forEach { contexts.remove(it) }
        if (device != null) contexts.setDevice(Device().apply {
            manufacturer = device.manufacturer
            brand = device.brand
            family = device.family
            model = device.model
            archs = device.archs
            isSimulator = device.isSimulator
            memorySize = device.memorySize
            freeMemory = device.freeMemory
            isLowMemory = device.isLowMemory
            storageSize = device.storageSize
            freeStorage = device.freeStorage
            batteryLevel = device.batteryLevel
            orientation = device.orientation
            screenWidthPixels = device.screenWidthPixels
            screenHeightPixels = device.screenHeightPixels
            screenDensity = device.screenDensity
            screenDpi = device.screenDpi
            locale = device.locale
            timezone = device.timezone
        })
        if (system != null) contexts.setOperatingSystem(OperatingSystem().apply {
            name = system.name
            version = system.version
        })
        if (app != null) contexts.setApp(App().apply {
            appIdentifier = app.appIdentifier
            appName = app.appName
            appVersion = app.appVersion
            appBuild = app.appBuild
            inForeground = app.inForeground
        })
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
