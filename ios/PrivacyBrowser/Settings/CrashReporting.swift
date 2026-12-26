import Foundation
import Sentry

/// Crash reports for fixing bugs, sent to Sentry only when the user has
/// turned on "Send Crash Reports". Nothing starts, and nothing leaves the
/// device, while the switch is off.
///
/// A report holds the crash itself (stack trace, app version, device model,
/// system version) and nothing about the person: no browsing history, URLs,
/// page titles, search terms, proxy or server details, IP addresses or
/// identifiers. `CrashScrubber` removes anything like that from the text of
/// a report before it is sent. The same rules are in the Android and
/// Windows apps (CrashScrubber.kt, CrashScrubber.cs).
@MainActor
enum CrashReporting {
    /// The Sentry project's DSN: project onebrowser-apple in org delevance
    /// (Sentry > Project Settings > Client Keys).
    /// A DSN only lets an app send reports, so it isn't a secret. Empty
    /// means crash reporting is left out of the build.
    nonisolated static let dsn = "https://a89898dbd18c9eee6cdc7de89553219f@o4512606591647744.ingest.us.sentry.io/4512606595514368"

    private(set) static var running = false

    static var isAvailable: Bool { !dsn.isEmpty }

    /// Starts or stops reporting to match the user's choice.
    static func apply(enabled: Bool) {
        guard isAvailable else { return }
        if enabled, !running {
            start()
        } else if !enabled, running {
            SentrySDK.close()
            running = false
        }
    }

    /// TestFlight builds start with reporting on, so testers' crashes arrive
    /// without anyone flipping a switch. App Store builds start with it off.
    nonisolated static var isTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }

    private static func start() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        SentrySDK.start { options in
            options.dsn = dsn
            options.releaseName = "app.onebrowser@\(version)+\(build)"
            options.dist = build
            #if DEBUG
            options.environment = "debug"
            #else
            options.environment = isTestFlight ? "testflight" : "production"
            #endif

            // Crashes only: no personal data, no activity trail, no
            // performance data, nothing added to the app's own requests.
            options.sendDefaultPii = false
            options.maxBreadcrumbs = 0
            options.enableAutoBreadcrumbTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableAutoSessionTracking = false
            options.enableAutoPerformanceTracing = false
            options.enableNetworkTracking = false
            options.enableCaptureFailedRequests = false
            options.enableUIViewControllerTracing = false
            options.enableUserInteractionTracing = false
            options.enableFileIOTracing = false
            options.enableCoreDataTracing = false
            options.enableSwizzling = false
            options.tracePropagationTargets = []
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.enableMetrics = false
            options.enableLogs = false
            options.enableMetricKit = false

            options.beforeBreadcrumb = { _ in nil }
            options.beforeSend = { event in CrashScrubber.clean(event) }
        }
        running = true
    }
}

/// Removes anything personal from a report before it is sent.
enum CrashScrubber {
    static func clean(_ event: Event) -> Event? {
        event.user = nil
        event.request = nil
        event.breadcrumbs = nil
        event.serverName = nil
        event.extra = nil
        event.error = nil
        event.transaction = nil
        event.tags = nil
        event.context = kept(event.context)
        if let message = event.message {
            event.message = SentryMessage(formatted: scrub(message.formatted))
        }
        event.exceptions?.forEach { exception in
            exception.value = exception.value.map(scrub)
        }
        // Paths of the app's code name its folder, which is different on every device.
        let stacks: [SentryStacktrace?] = (event.exceptions ?? []).map(\.stacktrace) + (event.threads ?? []).map(\.stacktrace) + [event.stacktrace]
        for frame in stacks.compactMap({ $0 }).flatMap(\.frames) {
            frame.package = frame.package.map(hideFolders)
        }
        event.debugMeta?.forEach { $0.codeFile = $0.codeFile.map(hideFolders) }
        return event
    }

    /// What the privacy policy says a report holds. Sentry also adds an ID
    /// that stays the same for as long as the app is installed, start times
    /// and more, and a later version may add others, so this names what stays
    /// instead of what goes.
    private static let keptContext: [String: Set<String>] = [
        "app": ["app_identifier", "app_name", "app_version", "app_build", "app_memory", "in_foreground", "is_active"],
        "os": ["name", "version", "build"],
        "device": [
            "simulator", "family", "arch", "model", "model_id", "mac_catalyst_app",
            "memory_size", "free_memory", "usable_memory", "storage_size", "free_storage",
            "battery_level", "charging", "low_power_mode", "thermal_state",
            "orientation", "screen_width_pixels", "screen_height_pixels", "locale",
        ],
        "culture": ["locale", "timezone"],
    ]

    static func kept(_ context: [String: [String: Any]]?) -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for (name, keys) in keptContext {
            if let values = context?[name]?.filter({ keys.contains($0.key) }), !values.isEmpty { out[name] = values }
        }
        return out
    }

    /// A path without the app's install folder and the user's account name.
    static func hideFolders(_ path: String) -> String {
        path.replacingOccurrences(of: #"/Application/[0-9A-Fa-f-]{36}"#, with: "/Application/[app]", options: .regularExpression)
            .replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "/Users/[user]", options: .regularExpression)
    }

    // Code files and libraries look like host names ("TabStore.swift");
    // these endings are kept so stack-related text stays readable.
    private static let codeEndings: Set<String> = [
        "swift", "m", "mm", "h", "c", "cc", "cpp", "go", "kt", "java", "cs",
        "js", "json", "plist", "xml", "framework", "dylib", "so", "dll", "exe", "app", "xcframework",
    ]

    private static let rules: [(NSRegularExpression, String)] = [
        // Any address with a scheme: web pages, proxies, servers.
        (#"[a-zA-Z][a-zA-Z0-9+.-]*://\S+"#, "[url]"),
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[email]"),
        (#"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b"#, "[ip]"),
        (#"\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\b"#, "[ip]"),
        (#"\b[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*::(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?\b"#, "[ip]"),
        // Home folders carry the user's account name.
        (#"/Users/[^/\s]+"#, "/Users/[user]"),
        (#"(?i)[A-Z]:\\Users\\[^\\\s]+"#, #"C:\\Users\\[user]"#),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static let host = try! NSRegularExpression(
        pattern: #"\b(?:[A-Za-z0-9-]+\.)+([a-z]{2,})(?::\d+)?\b"#)

    /// Text with web addresses, host names, IP addresses, email addresses
    /// and account names replaced by placeholders.
    static func scrub(_ text: String) -> String {
        var result = hideFolders(text)
        for (regex, template) in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        let range = NSRange(result.startIndex..., in: result)
        for match in host.matches(in: result, range: range).reversed() {
            guard let whole = Range(match.range, in: result),
                  let ending = Range(match.range(at: 1), in: result) else { continue }
            if codeEndings.contains(result[ending].lowercased()) { continue }
            result.replaceSubrange(whole, with: "[host]")
        }
        return result
    }
}
