import SwiftUI

/// iPad adds a tab sidebar beside the page; iPhone and Mac show BrowserView alone.
struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(WindowUI.self) private var ui

    var body: some View {
        if sizeClass == .regular, !Platform.hasDesktopLayout {
            NavigationSplitView(columnVisibility: Binding(
                get: { ui.sidebarVisible ? .all : .detailOnly },
                set: { ui.sidebarVisible = $0 != .detailOnly }
            )) {
                TabSidebar()
                    .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 340)
            } detail: {
                BrowserView()
                    .toolbar(.hidden, for: .navigationBar)
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            BrowserView()
        }
    }
}

#Preview {
    let settings = AppSettings()
    let blocker = ContentBlocker()
    let network = AppNetwork(profiles: ProfileStore())
    let store = TabStore(settings: settings, blocker: blocker, network: network)
    return ContentView()
        .environment(settings)
        .environment(blocker)
        .environment(network)
        .environment(network.profiles)
        .environment(store)
        .environment(WindowUI(store: store))
}
