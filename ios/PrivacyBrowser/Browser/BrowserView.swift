import SwiftUI

/// The main browser screen. iPhone keeps the address bar at the bottom,
/// within reach; iPad puts it at the top with the buttons beside it; Mac has
/// its own window (DesktopLayout).
struct BrowserView: View {
    @Environment(TabStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(WindowUI.self) private var ui
    @State private var confirmFire = false
    @State private var noArticle = false

    var body: some View {
        @Bindable var ui = ui
        Group {
            if let tab = store.selected {
                if Platform.hasDesktopLayout {
                    DesktopLayout(tab: tab, actions: actions)
                } else if sizeClass == .regular {
                    regularLayout(tab)
                } else {
                    compactLayout(tab)
                }
            }
        }
        .fullScreenCover(isPresented: $ui.showTabs) {
            TabOverview(startPrivate: store.selected?.isPrivate ?? false)
        }
        .sheet(isPresented: $ui.showShields) {
            if let tab = store.selected {
                ShieldsSheet(tab: tab, showSettings: $ui.showSettings)
            }
        }
        .sheet(isPresented: $ui.showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $ui.showLibrary) {
            LibraryView { url in store.selected?.load(url) }
        }
        .confirmationDialog(
            "Close all tabs and clear all data?", isPresented: $confirmFire, titleVisibility: .visible
        ) {
            Button("Close Tabs and Clear Data", role: .destructive) {
                Task { await store.burnEverything() }
            }
        } message: {
            Text("Cookies, site data and history for every tab, country and group are deleted. Bookmarks and downloads stay.")
        }
        .alert("Reader View isn't available for this page", isPresented: $noArticle) {
            Button("OK", role: .cancel) {}
        }
        .alert("Open another app?", isPresented: Binding(
            get: { appLink != nil },
            set: { if !$0 { store.selected?.dismissAppLink() } }
        ), presenting: appLink) { link in
            Button("Open App") { store.selected?.openAppLink(link) }
            Button("Don't Open", role: .cancel) {}
        } message: { link in
            Text("\(link.site) wants to open another app. That app may use your normal connection, so it could show your real address. If you don't open it, this tab won't ask again until you reload the page.")
        }
    }

    /// The app link to ask about. The question names the site, so not over locked
    /// private tabs, nor over the cover that hides them in the app switcher.
    private var appLink: BrowserTab.AppLink? {
        guard let tab = store.selected else { return nil }
        if tab.isPrivate, store.privateLocked || (!Platform.isMac && scenePhase != .active) { return nil }
        return tab.appLink
    }

    private var actions: BrowserActions {
        BrowserActions(
            showTabs: { ui.openTabOverview() },
            showShields: { ui.showShields = true },
            showSettings: { ui.showSettings = true },
            showLibrary: { ui.showLibrary = true },
            fire: { confirmFire = true },
            reader: {
                guard let tab = store.selected else { return }
                Task { if await !tab.showReader() { noArticle = true } }
            }
        )
    }

    private func compactLayout(_ tab: BrowserTab) -> some View {
        TabContent(tab: tab)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 4) {
                    AddressField(tab: tab, onShields: actions.showShields)
                        .id(tab.id)
                    HStack(spacing: 0) {
                        BackButton(tab: tab)
                        ForwardButton(tab: tab)
                        ShareButton(tab: tab)
                        TabsButton(tab: tab, actions: actions)
                        BrowserMenu(tab: tab, actions: actions)
                    }
                    .frame(height: 44)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .background(.bar)
            }
    }

    private func regularLayout(_ tab: BrowserTab) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if !ui.sidebarVisible {
                    SidebarButton()
                }
                BackButton(tab: tab).frame(maxWidth: 44)
                ForwardButton(tab: tab).frame(maxWidth: 44)
                AddressField(tab: tab, onShields: actions.showShields)
                    .id(tab.id)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
                ShareButton(tab: tab).frame(maxWidth: 44)
                TabsButton(tab: tab, actions: actions).frame(maxWidth: 44)
                BrowserMenu(tab: tab, actions: actions).frame(maxWidth: 44)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            TabContent(tab: tab)
        }
    }
}

struct BrowserActions {
    var showTabs: () -> Void
    var showShields: () -> Void
    var showSettings: () -> Void
    var showLibrary: () -> Void = {}
    var fire: () -> Void = {}
    var reader: () -> Void = {}
}

/// The page, or the start page or a problem page in its place.
struct TabContent: View {
    let tab: BrowserTab

    var body: some View {
        ZStack {
            WebView(webView: tab.webView)
                .id("\(tab.id)-\(tab.webViewGeneration)")
                .opacity(tab.url == nil ? 0 : 1)
            if tab.url == nil, !tab.isLoading {
                if Platform.hasDesktopLayout {
                    DesktopStartPage(isPrivate: tab.isPrivate)
                } else {
                    StartPage(isPrivate: tab.isPrivate)
                }
            }
            if tab.insecureFallback != nil || tab.loadError != nil {
                PageProblemView(tab: tab)
            }
            if tab.dangerWarning != nil {
                DangerousSiteView(tab: tab)
            }
        }
        .overlay(alignment: .top) {
            if tab.blockedPopup != nil {
                BlockedPopupBanner(tab: tab)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.default, value: tab.blockedPopup?.id)
    }
}

/// Says a pop-up was stopped, with a way to open it if it was wanted.
private struct BlockedPopupBanner: View {
    let tab: BrowserTab

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.on.rectangle.slash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Pop-up blocked")
                .font(.subheadline.weight(.medium))
            Spacer(minLength: 8)
            Button("Open") { tab.openBlockedPopup() }
                .font(.subheadline.weight(.semibold))
            Button {
                tab.discardBlockedPopup()
            } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold))
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .task(id: tab.blockedPopup?.id) {
            // Goes away by itself, like a snackbar.
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { tab.discardBlockedPopup() }
        }
    }
}

// MARK: - Toolbar buttons

/// Shows the tab sidebar on iPad (it hides with its own button).
struct SidebarButton: View {
    @Environment(WindowUI.self) private var ui
    var body: some View {
        Button {
            withAnimation { ui.sidebarVisible.toggle() }
        } label: {
            Image(systemName: "sidebar.left").frame(maxWidth: 44, maxHeight: .infinity)
        }
        .frame(maxWidth: 44)
        .accessibilityLabel(ui.sidebarVisible ? "Hide Sidebar" : "Show Sidebar")
    }
}

private struct BackButton: View {
    let tab: BrowserTab
    var body: some View {
        Button { tab.goBack() } label: {
            Image(systemName: "chevron.backward").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .disabled(!tab.canGoBack && !tab.isReader)
        .accessibilityLabel("Back")
    }
}

private struct ForwardButton: View {
    let tab: BrowserTab
    var body: some View {
        Button { tab.goForward() } label: {
            Image(systemName: "chevron.forward").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .disabled(!tab.canGoForward)
        .accessibilityLabel("Forward")
    }
}

private struct ShareButton: View {
    let tab: BrowserTab
    var body: some View {
        if let url = tab.url {
            ShareLink(item: url) {
                Image(systemName: "square.and.arrow.up").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityLabel("Share")
        } else {
            Image(systemName: "square.and.arrow.up")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }
}

private struct TabsButton: View {
    let tab: BrowserTab
    let actions: BrowserActions
    @Environment(TabStore.self) private var store

    var body: some View {
        Button(action: actions.showTabs) {
            Image(systemName: "square.on.square").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityLabel("Tabs")
        .contextMenu {
            Button("New Tab", systemImage: "plus.square.on.square") { store.newDefaultTab() }
            Button("New Private Tab", systemImage: "hand.raised") { store.newTab(isPrivate: true) }
            Divider()
            Button("Close This Tab", systemImage: "xmark", role: .destructive) { store.close(tab) }
        }
    }
}

struct BrowserMenu: View {
    let tab: BrowserTab
    let actions: BrowserActions
    @Environment(TabStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileStore.self) private var profiles

    var body: some View {
        Menu {
            Button("New Tab", systemImage: "plus.square.on.square") { store.newDefaultTab() }
            Button("New Private Tab", systemImage: "hand.raised") { store.newTab(isPrivate: true) }
            if let group = profiles.group(id: tab.groupID) {
                Button("New Tab in \(group.name)", systemImage: "square.stack") { store.newTab(groupID: group.id) }
            }
            Section {
                if let url = tab.url, !tab.isReader {
                    let saved = store.library.isBookmarked(url)
                    Button(saved ? "Remove Bookmark" : "Add Bookmark", systemImage: saved ? "bookmark.slash" : "bookmark") {
                        store.library.toggleBookmark(url: url, title: tab.title)
                    }
                }
                Button("Bookmarks, History and Downloads", systemImage: "book", action: actions.showLibrary)
                if tab.url != nil {
                    Button("Find on Page", systemImage: "magnifyingglass") { tab.findOnPage() }
                    if tab.isReader {
                        Button("Leave Reader View", systemImage: "doc.richtext") { tab.goBack() }
                    } else {
                        Button("Reader View", systemImage: "doc.plaintext", action: actions.reader)
                    }
                }
            }
            // Elsewhere it's a button in the toolbar.
            if Platform.hasDesktopLayout, let url = tab.url {
                Section { ShareLink(item: url) }
            }
            Section {
                Button("Close Tabs and Clear Data", systemImage: "flame", role: .destructive, action: actions.fire)
            }
            if tab.host != nil, settings.blockTrackers {
                Section {
                    if tab.shieldsUp {
                        Button("Turn Off Shields for This Site", systemImage: "shield.slash") {
                            store.setShields(false, for: tab)
                        }
                    } else {
                        Button("Turn On Shields for This Site", systemImage: "shield.lefthalf.filled") {
                            store.setShields(true, for: tab)
                        }
                    }
                }
            }
            if tab.host != nil {
                Section {
                    Button(tab.showsDesktop ? "Request Mobile Website" : "Request Desktop Website",
                           systemImage: tab.showsDesktop ? "iphone" : "desktopcomputer") {
                        tab.toggleDesktop()
                    }
                }
            }
            Section {
                ProfileMenu(tab: tab)
                Button("Settings", systemImage: "gearshape", action: actions.showSettings)
            }
        } label: {
            if Platform.hasDesktopLayout {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).accessibilityLabel("More")
            } else {
                Image(systemName: "ellipsis.circle").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityLabel("More")
    }
}

/// The tab's country profile as a menu inside the More menu.
private struct ProfileMenu: View {
    let tab: BrowserTab
    @Environment(ProfileStore.self) private var profiles

    var body: some View {
        Menu {
            ProfileChoices(tab: tab)
        } label: {
            if let group = profiles.group(id: tab.groupID) {
                Label("\(group.name): \(tab.profile.name)", systemImage: "globe")
            } else {
                Label("Profile: \(tab.profile.name)", systemImage: "globe")
            }
        }
    }
}

/// The country profiles to choose from, for the tab or its group.
struct ProfileChoices: View {
    let tab: BrowserTab
    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles

    var body: some View {
        if let group = profiles.group(id: tab.groupID) {
            // A group's tabs share one country, so this changes the group.
            Picker("Group Country", selection: Binding(
                get: { group.profileID ?? "" },
                set: { id in
                    var changed = group
                    changed.profileID = id.isEmpty ? nil : id
                    store.updateGroup(changed)
                }
            )) {
                Text("Default (\(profiles.defaultProfile.name))").tag("")
                ForEach(profiles.choices(including: group.profileID)) { profile in
                    Text("\(profile.flag) \(profile.name)").tag(profile.id)
                }
            }
            TorCountryMenu { code in
                var changed = group
                changed.profileID = BrowsingProfile.tor(country: code).id
                store.updateGroup(changed)
            }
        } else {
            Picker("Profile", selection: Binding(get: { tab.profileID }, set: { tab.switchProfile(to: $0) })) {
                ForEach(profiles.choices(including: tab.profileID)) { profile in
                    Text("\(profile.flag) \(profile.name)").tag(profile.id)
                }
            }
            TorCountryMenu { store.useTor(country: $0, for: tab) }
        }
    }
}
