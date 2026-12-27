import SwiftUI
import UIKit

@main
struct PrivacyBrowserApp: App {
    #if targetEnvironment(macCatalyst)
    @UIApplicationDelegateAdaptor private var menus: MacMenus
    #endif

    var body: some Scene {
        // Each window (iPad and Mac can have several) has its own tabs.
        WindowGroup(id: "browser", for: NewWindowRequest.self) { $request in
            let app = AppState.shared
            BrowserWindow(request: request)
                .environment(app.settings)
                .environment(app.blocker)
                .environment(app.network)
                .environment(app.network.profiles)
                .task { await AppStartup.run(app) }
        }
        .commands { BrowserCommands() }
    }
}

#if targetEnvironment(macCatalyst)
/// Takes the menus out that macOS adds by itself and a browser has no use for.
/// Their shortcuts are the ones for new tabs (BrowserCommands).
final class MacMenus: UIResponder, UIApplicationDelegate {
    @MainActor private var tab: BrowserTab? {
        TabStore.all.compactMap(\.selected).first { $0.url != nil && $0.webView.window?.isKeyWindow == true }
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(find(_:)) ? tab != nil : super.canPerformAction(action, withSender: sender)
    }
    override func find(_ sender: Any?) { tab?.findOnPage() }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        builder.remove(menu: .format)
        builder.remove(menu: .toolbar)
    }
}
#endif

/// What every window shares. Made when the first window opens, not when the
/// app starts: iOS can start it ahead of time, before the device is unlocked
/// for the first time after a restart, when neither the settings nor the
/// Keychain can be read.
@MainActor
final class AppState {
    static let shared = AppState()

    let settings: AppSettings
    let blocker: ContentBlocker
    let network: AppNetwork

    private init() {
        if CommandLine.arguments.contains("-resetForUITests") {
            ProfileKeychain().deleteAll()
            if let domain = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: domain)
            }
        }
        settings = AppSettings()
        blocker = ContentBlocker()
        network = AppNetwork(profiles: ProfileStore())
        // The engine must be running before the first web view is made.
        network.apply()
    }
}

/// Work done once per launch, however many windows open.
@MainActor
enum AppStartup {
    private static var started = false
    /// "Clear When Leaving", while it's at work or done.
    private static var clearing: Task<Void, Never>?

    /// Waits until that's done. A link from another app must, or the page it
    /// opens would be cleared too.
    static func cleared() async {
        while !started { try? await Task.sleep(for: .milliseconds(50)) }
        await clearing?.value
    }

    static func run(_ app: AppState) async {
        guard !started else { return }
        started = true
        WindowSessions.removeStaleFiles()
        // On Mac also at launch, in case quitting cut the clearing short.
        if Platform.isMac, app.settings.clearOnExit {
            clearing = Task { await firstWindowStore().burnEverything() }
        }
        watchApp(app)
        // Phishing list, and new lists and switches if the last check was a
        // day ago (shared by all windows).
        async let lists: Void = refreshLists()
        await app.blocker.load(from: TabStore.sharedLists)
        await firstWindowStore().applyBlockingToAllTabs()
        await lists
    }

    private static func refreshLists() async {
        await firstWindowStore().refreshLists()
    }

    /// The first window's tabs, once the window has made them.
    private static func firstWindowStore() async -> TabStore {
        while true {
            if let store = TabStore.all.first { return store }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// What happens when the whole app leaves the screen or comes back. Not
    /// per window: on iPad and Mac one window can go while others stay.
    private static func watchApp(_ app: AppState) {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard app.settings.clearOnExit else { return }
                // Finish clearing even if the system suspends the app soon.
                let task = UIApplication.shared.beginBackgroundTask()
                clearing = Task {
                    if let store = TabStore.all.first {
                        await store.burnEverything()
                    } else {
                        // The last window is closed already.
                        await TabStore.forgetData(app.network)
                    }
                    UIApplication.shared.endBackgroundTask(task)
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let store = TabStore.all.first { store.appCameBack() } else { app.network.refresh() }
            }
        }
    }
}
