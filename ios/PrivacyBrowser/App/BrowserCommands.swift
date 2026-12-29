import SwiftUI
import UIKit

/// The Mac menu bar, and keyboard shortcuts on iPad (hold Command to see them).
/// Every item acts on the window in front.
struct BrowserCommands: Commands {
    @FocusedValue(\.browserWindow) private var window
    @Environment(\.openWindow) private var openWindow

    private var store: TabStore? { window?.store }
    private var tab: BrowserTab? { store?.selected }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "browser", value: NewWindowRequest()) }
                .keyboardShortcut("n")
            Button("New Private Window") { openWindow(id: "browser", value: NewWindowRequest(isPrivate: true)) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Tab") { store?.newDefaultTab() }
                .keyboardShortcut("t")
                .disabled(store == nil)
            Button("New Private Tab") { store?.newTab(isPrivate: true) }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(store == nil)
            Divider()
            Button("Open Location…") { window?.focusAddressRequest += 1 }
                .keyboardShortcut("l")
                .disabled(window == nil)
        }

        // In the group that holds macOS's own Close, so this takes its place.
        // UIKit leaves out a whole group when one shortcut in it is taken.
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { if let tab { store?.close(tab) } }
                .keyboardShortcut("w")
                .disabled(tab == nil)
            Button("Close Window") { Self.closeWindow() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(window == nil)
        }

        // On Mac these come with Command-T (Show Fonts) and Option-Command-T
        // (Hide Toolbar), which are for new tabs here.
        CommandGroup(replacing: .textFormatting) {}
        CommandGroup(replacing: .toolbar) {}

        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { window?.showSettings = true }
                .keyboardShortcut(",")
                .disabled(window == nil)
        }

        CommandGroup(after: .textEditing) {
            // On Mac the shortcut is in DesktopLayout: here it would clash with
            // macOS's own Find, which only goes after this menu is made.
            Button("Find on Page…") { tab?.findOnPage() }
                .keyboardShortcut(Platform.isMac ? nil : KeyboardShortcut("f"))
                .disabled(tab?.url == nil)
        }

        CommandGroup(replacing: .sidebar) {
            if !Platform.hasDesktopLayout {
                Button(window?.sidebarVisible == true ? "Hide Tab Sidebar" : "Show Tab Sidebar") {
                    withAnimation { window?.sidebarVisible.toggle() }
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(window == nil)
            }
            Button("Show All Tabs") { window?.openTabOverview() }
                .keyboardShortcut("\\", modifiers: [.command, .shift])
                .disabled(window == nil)
            Button("Bookmarks, History and Downloads") { window?.showLibrary = true }
                .keyboardShortcut("y")
                .disabled(window == nil)
            Button(tab?.isReader == true ? "Leave Reader View" : "Show Reader View") {
                guard let tab else { return }
                if tab.isReader { tab.goBack() } else { Task { _ = await tab.showReader() } }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(tab?.url == nil)
            Divider()
            Button("Reload Page") { tab?.reload() }
                .keyboardShortcut("r")
                .disabled(tab?.url == nil)
            Button("Stop") { tab?.stop() }
                .keyboardShortcut(".")
                .disabled(tab?.isLoading != true)
            Divider()
            Button("Actual Size") { setZoom(1) }
                .keyboardShortcut("0")
                .disabled(tab?.url == nil)
            Button("Zoom In") { setZoom(zoom + 0.1) }
                .keyboardShortcut("+")
                .disabled(tab?.url == nil)
            Button("Zoom Out") { setZoom(zoom - 0.1) }
                .keyboardShortcut("-")
                .disabled(tab?.url == nil)
            Divider()
            if let tab, tab.url != nil {
                Button(tab.showsDesktop ? "Request Mobile Website" : "Request Desktop Website") { tab.toggleDesktop() }
            }
        }

        CommandMenu("History") {
            Button("Back") { tab?.goBack() }
                .keyboardShortcut("[")
                .disabled(tab?.canGoBack != true && tab?.isReader != true)
            Button("Forward") { tab?.goForward() }
                .keyboardShortcut("]")
                .disabled(tab?.canGoForward != true)
        }

        CommandMenu("Tab") {
            Button("Show Next Tab") { selectTab(offset: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(store == nil)
            Button("Show Previous Tab") { selectTab(offset: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(store == nil)
            Divider()
            ForEach(1..<10) { number in
                Button("Tab \(number)") { selectTab(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")))
                    .disabled(store == nil)
            }
        }
    }

    private static func closeWindow() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.keyWindow?.isKeyWindow == true }) else { return }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
    }

    private var zoom: Double { Double(tab?.webView.pageZoom ?? 1) }

    private func setZoom(_ value: Double) {
        tab?.webView.pageZoom = CGFloat(min(max(value, 0.5), 3))
    }

    /// Tabs of the same kind as the one showing (private or normal), in the
    /// order the window shows them.
    private var sameKindTabs: [BrowserTab] {
        guard let store else { return [] }
        return tab?.isPrivate == true ? store.privateTabs : store.normalTabsInOrder
    }

    private func selectTab(offset: Int) {
        let list = sameKindTabs
        guard let store, !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == store.selectedID } ?? 0
        store.select(list[(index + offset + list.count) % list.count])
    }

    /// Command-1 to 8 pick that tab; Command-9 the last one, like Safari.
    private func selectTab(number: Int) {
        let list = sameKindTabs
        guard let store, !list.isEmpty else { return }
        store.select(number == 9 ? list[list.count - 1] : list[min(number, list.count) - 1])
    }
}
