import SwiftUI
import UIKit

/// The whole Mac window: tabs, toolbar, bookmarks and page, with no gaps
/// between them. The tabs share the top row with the window's own buttons.
struct DesktopLayout: View {
    let tab: BrowserTab
    let actions: BrowserActions
    @Environment(TabStore.self) private var store

    var body: some View {
        GeometryReader { window in
            VStack(spacing: 0) {
                Group {
                    // Full screen has no window buttons, and no title bar.
                    DesktopTabStrip(leading: window.safeAreaInsets.top > 0 ? Desktop.windowButtons : 8)
                        // The selected tab's feet run into the toolbar.
                        .zIndex(1)
                    DesktopToolbar(tab: tab, actions: actions)
                    if tab.url == nil, !tab.isPrivate, !store.library.bookmarks.isEmpty {
                        DesktopBookmarksBar(bookmarks: store.library.bookmarks) { tab.load($0) }
                    }
                    Desktop.line.frame(height: 1)
                }
                // Private tabs get a dark window, so they're easy to tell apart.
                .transformEnvironment(\.colorScheme) { if tab.isPrivate { $0 = .dark } }
                TabContent(tab: tab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(.container, edges: .top)
            .background {
                if Platform.isMac {
                    Button("Find on Page") { tab.findOnPage() }
                        .keyboardShortcut("f")
                        .disabled(tab.url == nil)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

private struct DesktopToolbar: View {
    let tab: BrowserTab
    let actions: BrowserActions

    var body: some View {
        HStack(spacing: 2) {
            Button { tab.goBack() } label: { Image(systemName: "arrow.backward") }
                .disabled(!tab.canGoBack && !tab.isReader)
                .accessibilityLabel("Back")
                .help("Back")
            Button { tab.goForward() } label: { Image(systemName: "arrow.forward") }
                .disabled(!tab.canGoForward)
                .accessibilityLabel("Forward")
                .help("Forward")
            if tab.isLoading {
                Button { tab.stop() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Stop Loading")
                    .help("Stop Loading")
            } else {
                Button { tab.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(tab.url == nil)
                    .accessibilityLabel("Reload")
                    .help("Reload")
            }
            DesktopAddressField(tab: tab)
                .id(tab.id)
                .padding(.horizontal, 6)
            Button(action: actions.showShields) {
                Image(systemName: tab.shieldsUp ? "shield.lefthalf.filled" : "shield.slash")
                    .foregroundStyle(tab.shieldsUp ? Color.accentColor : Color.secondary)
            }
            .accessibilityLabel(tab.shieldsUp ? "Shields are on" : "Shields are off")
            .help("Shields")
            Menu {
                ProfileChoices(tab: tab)
            } label: {
                // The name is on what's inside, because on Mac a menu's own is lost.
                Group {
                    if tab.profile.usesProxy {
                        Text(tab.profile.flag)
                    } else {
                        Image(systemName: "person.crop.circle")
                    }
                }
                .accessibilityLabel("Country Profile, \(tab.profile.name)")
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .accessibilityLabel("Country Profile, \(tab.profile.name)")
            .help("Country Profile: \(tab.profile.name)")
            BrowserMenu(tab: tab, actions: actions)
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .help("More")
                .accessibilityLabel("More")
        }
        .buttonStyle(DesktopButtonStyle())
        .padding(.horizontal, 6)
        .frame(height: Desktop.toolbarHeight)
        .background(Desktop.toolbar)
    }
}

/// The address and search field: as wide as the window allows.
private struct DesktopAddressField: View {
    let tab: BrowserTab

    @Environment(TabStore.self) private var store
    @Environment(WindowUI.self) private var ui
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if focused || tab.url == nil {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: tab.isSecure ? "lock.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(tab.isSecure ? Color.secondary : Color.orange)
                    .accessibilityLabel(tab.isSecure ? "Secure connection" : "Not secure")
            }
            TextField(tab.isPrivate ? "Search privately or enter website" : "Search or enter website", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($focused)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit {
                    store.open(text, in: tab)
                    focused = false
                }
                .onKeyPress(.escape) {
                    focused = false
                    return .handled
                }
            if let url = tab.url, !tab.isReader {
                let saved = store.library.isBookmarked(url)
                Button { store.library.toggleBookmark(url: url, title: tab.title) } label: {
                    Image(systemName: saved ? "star.fill" : "star")
                        .font(.system(size: 13))
                        .foregroundStyle(saved ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(DesktopButtonStyle(size: 26))
                .accessibilityLabel(saved ? "Remove Bookmark" : "Add Bookmark")
                .help(saved ? "Remove Bookmark" : "Bookmark This Page")
            }
        }
        .font(.system(size: 12))
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: Desktop.addressHeight)
        .background(focused ? Desktop.toolbar : Desktop.field, in: Capsule())
        .overlay { if focused { Capsule().strokeBorder(tint, lineWidth: 2) } }
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .tint(tint)
        .onAppear {
            text = tab.displayAddress
            // A new tab is ready to type in.
            if tab.url == nil, !tab.isLoading { focused = true }
        }
        // Command-L, Open Location, and the search box on the start page.
        .onChange(of: ui.focusAddressRequest) { _, _ in
            focused = true
            selectAll()
        }
        .onChange(of: focused) { _, isFocused in
            text = isFocused ? (tab.url?.absoluteString ?? "") : tab.displayAddress
            if isFocused { selectAll() }
        }
        .onChange(of: tab.url) { _, _ in
            if !focused { text = tab.displayAddress }
        }
    }

    private var tint: Color { tab.isPrivate ? .purple : .accentColor }

    /// Typing replaces the old address. SwiftUI has no way to say this before
    /// iOS 18, so it goes to the field that has the keyboard.
    private func selectAll() {
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            guard focused, !text.isEmpty else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
    }
}

/// Bookmarks in one row, on new tabs.
private struct DesktopBookmarksBar: View {
    let bookmarks: [Bookmark]
    let open: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(bookmarks) { bookmark in
                    Button { open(bookmark.url) } label: {
                        HStack(spacing: 6) {
                            SiteIcon(host: bookmark.url.host(), size: 14)
                            Text(bookmark.title).font(.system(size: 12)).lineLimit(1).frame(maxWidth: 150)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollIndicators(.never)
        .frame(height: 32)
        .background(Desktop.toolbar)
    }
}

/// A new tab on the Mac: a search box in the middle, and bookmarks under it.
struct DesktopStartPage: View {
    let isPrivate: Bool
    @Environment(TabStore.self) private var store
    @Environment(WindowUI.self) private var ui
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                HStack(spacing: 12) {
                    Image(systemName: isPrivate ? "hand.raised.fill" : "shield.lefthalf.filled")
                        .foregroundStyle(isPrivate ? Color.purple : Color.accentColor)
                        .accessibilityHidden(true)
                    Text(isPrivate ? "Private Browsing" : "One Browser")
                }
                .font(.system(size: 40, weight: .semibold))

                Button { ui.focusAddressRequest += 1 } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        Text(isPrivate ? "Search privately or enter website" : "Search or enter website")
                            .foregroundStyle(Color.quietText)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 15))
                    .padding(.horizontal, 18)
                    .frame(maxWidth: 560)
                    .frame(height: 46)
                    .background(Desktop.field, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if isPrivate {
                    Text("This tab keeps no history, cookies or site data. Closing it forgets everything.")
                        .foregroundStyle(Color.quietText)
                } else {
                    shortcuts
                    Text(settings.totalBlocked > 0
                         ? "\(settings.totalBlocked.formatted()) ads and trackers blocked so far"
                         : "Ads and trackers are blocked on every site.")
                        .foregroundStyle(Color.quietText)
                }
            }
            .font(.system(size: 13))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
            .padding(.top, 110)
            .frame(maxWidth: .infinity)
        }
        .background(isPrivate ? Desktop.strip : Color(.systemBackground))
        .transformEnvironment(\.colorScheme) { if isPrivate { $0 = .dark } }
    }

    @ViewBuilder
    private var shortcuts: some View {
        let bookmarks = store.library.bookmarks.prefix(5)
        if !bookmarks.isEmpty {
            HStack(alignment: .top, spacing: 4) {
                ForEach(bookmarks) { bookmark in
                    Button { store.selected?.load(bookmark.url) } label: {
                        VStack(spacing: 8) {
                            SiteIcon(host: bookmark.url.host(), size: 24)
                                .frame(width: 48, height: 48)
                                .background(Desktop.field, in: Circle())
                            Text(bookmark.title).font(.system(size: 12)).lineLimit(1)
                        }
                        .frame(width: 100)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
