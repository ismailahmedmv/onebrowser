import SwiftUI
import UIKit

/// The tab list beside the page on iPad: tabs, each tab group, and
/// private tabs. Click to switch; the full tab overview is still a click away.
struct TabSidebar: View {
    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles
    @Environment(WindowUI.self) private var ui

    var body: some View {
        List(selection: Binding<UUID?>(
            get: { store.selectedID },
            set: { id in
                if let id, let tab = (store.tabs + store.privateTabs).first(where: { $0.id == id }) {
                    store.select(tab)
                }
            }
        )) {
            if !store.ungroupedTabs.isEmpty {
                Section("Tabs") {
                    ForEach(store.ungroupedTabs) { TabRow(tab: $0) }
                }
            }
            ForEach(profiles.groups) { group in
                let groupTabs = store.tabs(in: group)
                if !groupTabs.isEmpty {
                    Section {
                        ForEach(groupTabs) { TabRow(tab: $0) }
                    } header: {
                        Label(group.name, systemImage: "square.stack")
                            .foregroundStyle(group.colour.color)
                    }
                }
            }
            if !store.privateTabs.isEmpty {
                Section("Private") {
                    if store.privateLocked {
                        PrivateLockView(compact: true)
                    } else {
                        ForEach(store.privateTabs) { TabRow(tab: $0) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Tabs")
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("New Tab", systemImage: "plus.square.on.square") { store.newDefaultTab() }
                    Button("New Private Tab", systemImage: "hand.raised") { store.newTab(isPrivate: true) }
                    ForEach(profiles.groups) { group in
                        Button("New Tab in \(group.name)", systemImage: "square.stack") { store.newTab(groupID: group.id) }
                    }
                } label: {
                    Label("New Tab", systemImage: "plus")
                } primaryAction: {
                    store.newDefaultTab()
                }
                Button("All Tabs", systemImage: "square.grid.2x2") { ui.openTabOverview() }
                Button("Hide Sidebar", systemImage: "sidebar.left") {
                    withAnimation { ui.sidebarVisible = false }
                }
            }
        }
    }
}

private struct TabRow: View {
    let tab: BrowserTab
    @Environment(TabStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: tab.isPrivate ? "hand.raised" : "globe")
                .foregroundStyle(tab.isPrivate ? Color.purple : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.displayTitle).lineLimit(1)
                if tab.profile.usesProxy {
                    Text("\(tab.profile.flag) \(tab.profile.name)")
                        .font(.caption)
                        .foregroundStyle(Color.quietText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button {
                store.close(tab)
            } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Close \(tab.displayTitle)")
        }
        .tag(tab.id as UUID?)
        .contextMenu { TabMenu(tab: tab) }
    }
}

/// What can be done with a tab, from its row or, on Mac, its place in the strip.
struct TabMenu: View {
    let tab: BrowserTab
    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles

    var body: some View {
        if !tab.isPrivate {
            Menu("Move to Group", systemImage: "square.stack") {
                if tab.groupID != nil {
                    Button("No Group") { store.move(tab, to: nil) }
                }
                ForEach(profiles.groups.filter { $0.id != tab.groupID }) { group in
                    Button(group.name) { store.move(tab, to: group) }
                }
            }
        }
        if let url = tab.url {
            Button("Copy Address", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
        }
        Button("Close Tab", systemImage: "xmark", role: .destructive) { store.close(tab) }
    }
}
