import SwiftUI
import UIKit

/// What one window shows besides its tabs: sheets, the sidebar, and requests
/// from the menu bar and keyboard shortcuts (BrowserCommands).
@MainActor
@Observable
final class WindowUI {
    let store: TabStore
    /// Holds the name of the window's tab file for as long as the window lives.
    private let session: WindowSession?
    var showTabs = false
    var showShields = false
    var showSettings = false
    var showLibrary = false
    /// Only on iPad.
    var sidebarVisible = false
    /// Goes up to ask the address field to take the keyboard (Command-L).
    var focusAddressRequest = 0

    init(store: TabStore, session: WindowSession? = nil) {
        self.store = store
        self.session = session
    }

    func openTabOverview() {
        store.selected?.takeSnapshot()
        showTabs = true
    }

    /// Shows a link from another app, in place of any sheet.
    func openFromOutside(_ url: URL) {
        showTabs = false
        showShields = false
        showSettings = false
        showLibrary = false
        store.openFromOutside(url)
    }
}

/// How a new window opens: normal, or with a private tab. Each request is
/// unique, so asking twice opens two windows.
struct NewWindowRequest: Codable, Hashable {
    var id = UUID()
    var isPrivate = false
}

/// A window's hold on its tab session file. The name is free again when this
/// goes, also when iOS drops a window in the background without telling it.
@MainActor
final class WindowSession {
    let name: String
    init(name: String) { self.name = name }
}

/// Which tab session file each open window uses. The first window keeps the
/// original file, so tabs saved before windows existed come back there.
@MainActor
enum WindowSessions {
    static let main = "main"
    private static var sessions: [String: Weak] = [:]

    private struct Weak { weak var session: WindowSession? }

    static func isInUse(_ name: String) -> Bool { sessions[name]?.session != nil }

    /// The name for a window that opens, or comes back with the name it had.
    /// Never one that's in use: a new window may have taken the first
    /// window's file before that window came back. A new window doesn't take
    /// it from a window iOS dropped either, since that one can still return.
    static func claim(_ name: String) -> WindowSession {
        let returning = !name.isEmpty && !isInUse(name)
        let session = WindowSession(name: returning ? name : sessions[main] == nil ? main : UUID().uuidString)
        sessions[session.name] = Weak(session: session)
        return session
    }

    static func release(_ name: String) { sessions[name] = nil }

    static func url(for name: String) -> URL {
        if name == main { return TabSessionFile.defaultURL }
        return TabSessionFile.defaultURL.deletingLastPathComponent().appending(path: "tabs-\(name).plist")
    }

    /// Deletes saved tabs of windows that were closed long ago.
    static func removeStaleFiles() {
        let folder = TabSessionFile.defaultURL.deletingLastPathComponent()
        let cutoff = Date.now.addingTimeInterval(-60 * 24 * 3600)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix("tabs-") && file.pathExtension == "plist" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// One browser window: its own tabs, saved to its own file.
struct BrowserWindow: View {
    let request: NewWindowRequest?

    @Environment(AppSettings.self) private var settings
    @Environment(ContentBlocker.self) private var blocker
    @Environment(AppNetwork.self) private var network
    @Environment(\.scenePhase) private var scenePhase
    @SceneStorage("windowSession") private var sessionName = ""
    @State private var ui: WindowUI?

    var body: some View {
        Group {
            if let ui {
                ContentView()
                    .environment(ui.store)
                    .environment(ui)
                    .focusedSceneValue(\.browserWindow, ui)
                    .background(WindowTitle(title: windowTitle(ui.store.selected)))
                    // Private pages don't show in the app switcher. A Mac has
                    // no app switcher snapshots, and its windows go inactive
                    // whenever another window is in front.
                    .overlay {
                        if !Platform.isMac, scenePhase != .active, ui.store.selected?.isPrivate == true {
                            PrivacyCover()
                        } else if ui.store.privateLocked, ui.store.selected?.isPrivate == true {
                            PrivateLockView(compact: false)
                        }
                    }
                    .onChange(of: scenePhase) { _, phase in
                        // A Mac window goes inactive before the app quits.
                        if phase != .active { ui.store.saveSession() }
                        guard phase == .background else { return }
                        // "Clear When Leaving" waits for the whole app to
                        // go to the background (AppStartup).
                        ui.store.lockPrivateTabsIfWanted()
                    }
                    .onDisappear {
                        ui.store.saveSession()
                        ui.store.windowClosed()
                        WindowSessions.release(sessionName)
                    }
            } else {
                Color.clear
            }
        }
        .onAppear(perform: makeStore)
        // Links from other apps, when One Browser is the default browser.
        .onOpenURL { url in
            Task {
                await AppStartup.cleared()
                // The link may be what opened this window.
                makeStore()
                ui?.openFromOutside(url)
            }
        }
        // They go to a window that's open, not to a new one each time.
        .handlesExternalEvents(preferring: [], allowing: ["*"])
    }

    /// Private pages stay out of the window's name, which iOS and macOS keep and show.
    private func windowTitle(_ tab: BrowserTab?) -> String {
        guard let tab else { return "One Browser" }
        return tab.isPrivate ? "Private Tab" : tab.displayTitle
    }

    private func makeStore() {
        guard ui == nil else { return }
        let session = WindowSessions.claim(sessionName)
        sessionName = session.name
        let store = TabStore(
            settings: settings, blocker: blocker, network: network,
            sessionURL: WindowSessions.url(for: sessionName),
            startPrivate: request?.isPrivate ?? false
        )
        ui = WindowUI(store: store, session: session)
    }
}

/// Puts the selected tab's title on the window, for the Mac title bar,
/// the Window menu and the iPad app switcher.
private struct WindowTitle: UIViewRepresentable {
    let title: String

    func makeUIView(context: Context) -> TitleView { TitleView() }
    func updateUIView(_ view: TitleView, context: Context) { view.title = title }

    final class TitleView: UIView {
        var title = "" { didSet { apply() } }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            apply()
        }
        private func apply() {
            guard let scene = window?.windowScene else { return }
            #if targetEnvironment(macCatalyst)
            // The tabs take the title bar's place. An empty toolbar makes that
            // row as high as the tabs, with the window's buttons in its middle.
            if let bar = scene.titlebar, bar.titleVisibility != .hidden {
                bar.titleVisibility = .hidden
                bar.separatorStyle = .none
                bar.toolbar = CommandLine.arguments.contains("-notoolbar") ? nil : NSToolbar()
                bar.toolbarStyle = .unifiedCompact
                scene.sizeRestrictions?.minimumSize = CGSize(width: 520, height: 400)
            }
            #endif
            if scene.title != title { scene.title = title }
        }
    }
}

extension LibraryStore {
    /// Bookmarks and history, one list for every window.
    static let shared = LibraryStore()
}

struct BrowserWindowKey: FocusedValueKey {
    typealias Value = WindowUI
}

extension FocusedValues {
    /// The window in front, for the menu bar and keyboard shortcuts.
    var browserWindow: WindowUI? {
        get { self[BrowserWindowKey.self] }
        set { self[BrowserWindowKey.self] = newValue }
    }
}
