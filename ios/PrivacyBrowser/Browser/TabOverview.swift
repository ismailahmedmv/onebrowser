import SwiftUI

/// The tab overview: every tab, sorted into groups, with private tabs last.
/// The chips along the top narrow it to one group or to private tabs.
struct TabOverview: View {
    enum Filter: Hashable {
        case all, privateTabs
        case group(UUID)
    }

    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var filter: Filter
    @State private var confirmCloseAll = false
    @State private var showNewTab = false
    @State private var showNewGroup = false
    @State private var editingGroup: TabGroup?

    init(startPrivate: Bool) {
        _filter = State(initialValue: startPrivate ? .privateTabs : .all)
    }

    private var visibleTabs: [BrowserTab] {
        switch filter {
        case .all: store.tabs + store.privateTabs
        case .privateTabs: store.privateTabs
        case .group(let id): store.tabs.filter { $0.groupID == id }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                chips
                if visibleTabs.isEmpty {
                    ContentUnavailableView(
                        filter == .privateTabs ? "No Private Tabs" : "No Tabs",
                        systemImage: filter == .privateTabs ? "hand.raised" : "square.on.square",
                        description: Text(filter == .privateTabs
                                          ? "Each private tab shares nothing with any other tab."
                                          : "Tap + to open a new tab.")
                    )
                    .padding(.top, 60)
                }
                LazyVStack(alignment: .leading, spacing: 24) {
                    if filter == .all, !store.ungroupedTabs.isEmpty {
                        TabGrid(tabs: store.ungroupedTabs, dismiss: dismiss)
                    }
                    ForEach(profiles.groups) { group in
                        if filter == .all || filter == .group(group.id) {
                            GroupSection(group: group, onEdit: { editingGroup = group }, dismiss: dismiss)
                        }
                    }
                    if filter == .all || filter == .privateTabs, !store.privateTabs.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(
                                title: "Private",
                                subtitle: "Each tab sealed off · \(store.privateTabs.count) tabs",
                                colour: .secondary,
                                symbol: "hand.raised.fill"
                            )
                            if store.privateLocked {
                                PrivateLockView(compact: true)
                            } else {
                                TabGrid(tabs: store.privateTabs, dismiss: dismiss)
                            }
                        }
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Group", systemImage: "plus.square.on.square") { showNewGroup = true }
                        .labelStyle(.titleAndIcon)
                        .accessibilityLabel("New Tab Group")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewGroup = true } label: {
                        Label("GrpA", systemImage: "plus.square.on.square").accessibilityLabel("Try A")
                    }.labelStyle(.titleAndIcon)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewGroup = true } label: {
                        Label { Text("GrpB").accessibilityLabel("Try B") } icon: { Image(systemName: "plus.square.on.square") }
                    }.labelStyle(.titleAndIcon)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewGroup = true } label: {
                        HStack { Image(systemName: "plus.square.on.square"); Text("GrpC") }
                    }.accessibilityLabel("Try C")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewGroup = true } label: { Text("GrpD").accessibilityLabel("Try D") }
                        .accessibilityLabel("Try D")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Close All", role: .destructive) { confirmCloseAll = true }
                        .disabled(visibleTabs.isEmpty)
                    Spacer()
                    Button { showNewTab = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New Tab")
                    Spacer()
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog("Close \(visibleTabs.count) tabs?", isPresented: $confirmCloseAll, titleVisibility: .visible) {
                Button("Close \(visibleTabs.count) Tabs", role: .destructive) {
                    for tab in visibleTabs { store.close(tab) }
                }
            }
            .sheet(isPresented: $showNewTab) {
                NewTabSheet(currentGroup: currentGroupID) { dismiss() }
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showNewGroup) {
                GroupEditor(existing: nil) { dismiss() }
            }
            .sheet(item: $editingGroup) { group in
                GroupEditor(existing: group) {}
            }
        }
        // This covers BrowserWindow's own cover: private tabs' pictures
        // mustn't show in the app switcher either.
        .overlay {
            if !Platform.isMac, scenePhase != .active, visibleTabs.contains(where: \.isPrivate) { PrivacyCover() }
        }
    }

    private var currentGroupID: UUID? {
        if case .group(let id) = filter { return id }
        return nil
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Chip(title: "All", count: store.tabs.count + store.privateTabs.count, selected: filter == .all) { filter = .all }
                ForEach(profiles.groups) { group in
                    Chip(title: group.name, colour: group.colour.color, selected: filter == .group(group.id)) {
                        filter = .group(group.id)
                    }
                }
                Chip(title: "Private", count: store.privateTabs.count, selected: filter == .privateTabs) { filter = .privateTabs }
                    .accessibilityIdentifier("privateChip")
            }
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }
}

extension TabGroup.Colour {
    var color: Color {
        switch self {
        case .teal: .teal
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .green: .green
        }
    }

    var name: String { rawValue.capitalized }
}

private struct Chip: View {
    let title: String
    var count: Int?
    var colour: Color?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let colour { Circle().fill(colour).frame(width: 8, height: 8) }
                Text(title)
                if let count { Text("\(count)").foregroundStyle(Color.quietText) }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SectionHeader: View {
    let title: String
    let subtitle: String
    let colour: Color
    var symbol = "square.stack.fill"

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(colour)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(Color.quietText)
            }
            Spacer()
        }
    }
}

private struct GroupSection: View {
    let group: TabGroup
    let onEdit: () -> Void
    let dismiss: DismissAction
    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles

    var body: some View {
        let tabs = store.tabs(in: group)
        let profile = profiles.profile(for: group)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionHeader(
                    title: group.name,
                    subtitle: "\(profile.flag) \(profile.name) · \(tabs.count) tabs",
                    colour: group.colour.color
                )
                Menu {
                    Button("New Tab in Group", systemImage: "plus") {
                        store.newTab(groupID: group.id)
                        dismiss()
                    }
                    Button("Edit Group", systemImage: "pencil", action: onEdit)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .accessibilityLabel("\(group.name) options")
            }
            if tabs.isEmpty {
                Text("No open tabs. Logins are kept for next time.")
                    .font(.footnote).foregroundStyle(Color.quietText)
            } else {
                TabGrid(tabs: tabs, dismiss: dismiss)
            }
        }
        .padding(12)
        .background(group.colour.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct TabGrid: View {
    let tabs: [BrowserTab]
    let dismiss: DismissAction
    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 14)], spacing: 16) {
            ForEach(tabs) { tab in
                TabCard(
                    tab: tab,
                    isSelected: tab.id == store.selectedID,
                    onSelect: {
                        store.select(tab)
                        dismiss()
                    },
                    onClose: { store.close(tab) }
                )
                .contextMenu {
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
                    Button("Close Tab", systemImage: "xmark", role: .destructive) { store.close(tab) }
                }
            }
        }
    }
}

// MARK: - New tab

/// The + menu: a new tab, a tab in a group, a new group, or a private tab
/// through a chosen country.
struct NewTabSheet: View {
    var currentGroup: UUID?
    let onOpen: () -> Void
    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var close
    @State private var showNewGroup = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            List {
                Section {
                    row("New Tab", detail: "Main browser data · \(profiles.defaultProfile.name)", symbol: "plus.square") {
                        store.newTab()
                    }
                    .accessibilityIdentifier("newTabRow")
                    ForEach(profiles.groups) { group in
                        let profile = profiles.profile(for: group)
                        row("New Tab in \(group.name)",
                            detail: "Shares the group's logins · \(profile.flag) \(profile.name)",
                            symbol: "square.stack.fill", tint: group.colour.color) {
                            store.newTab(groupID: group.id)
                        }
                    }
                    Button {
                        showNewGroup = true
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text("New Group…")
                                Text("Pick a name, colour and country").font(.caption).foregroundStyle(Color.quietText)
                            }
                        } icon: { Image(systemName: "plus.rectangle.on.folder") }
                    }
                }
                Section {
                    ForEach(profiles.profiles) { profile in
                        row("New Private Tab · \(profile.flag) \(profile.name)",
                            detail: nil, symbol: "hand.raised.fill") {
                            store.newTab(isPrivate: true, profileID: profile.id)
                        }
                        .accessibilityIdentifier("newPrivateTab-\(profile.id)")
                    }
                    Toggle("Always open new tabs as private", isOn: $settings.alwaysPrivate)
                        .accessibilityIdentifier("alwaysPrivate")
                } header: {
                    Text("Private")
                } footer: {
                    Text("Each private tab gets its own empty cookie jar, even next to another private tab. Closing it deletes everything it saw.")
                }
            }
            .navigationTitle("New Tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { close() } }
            }
            .sheet(isPresented: $showNewGroup) {
                GroupEditor(existing: nil) {
                    close()
                    onOpen()
                }
            }
        }
    }

    private func row(_ title: String, detail: String?, symbol: String, tint: Color = .accentColor, action: @escaping () -> Void) -> some View {
        Button {
            action()
            close()
            onOpen()
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(Color.quietText) }
                }
            } icon: { Image(systemName: symbol).foregroundStyle(tint) }
        }
    }
}

// MARK: - New or edit group

struct GroupEditor: View {
    let existing: TabGroup?
    let onCreate: () -> Void
    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var colour = TabGroup.Colour.teal
    @State private var profileID = ""
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("UK Streaming", text: $name)
                        .accessibilityIdentifier("groupName")
                }
                Section("Colour") {
                    HStack(spacing: 14) {
                        ForEach(TabGroup.Colour.allCases, id: \.self) { option in
                            Button {
                                colour = option
                            } label: {
                                Circle()
                                    .fill(option.color)
                                    .frame(width: 30, height: 30)
                                    .overlay(Circle().strokeBorder(.primary, lineWidth: colour == option ? 3 : 0))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.name)
                            .accessibilityAddTraits(colour == option ? .isSelected : [])
                        }
                    }
                }
                Section {
                    Picker("Country", selection: $profileID) {
                        Text("Default (\(profiles.defaultProfile.flag) \(profiles.defaultProfile.name))").tag("")
                        ForEach(profiles.choices(including: profileID)) { profile in
                            Text("\(profile.flag) \(profile.name)").tag(profile.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    NavigationLink("Choose a Tor Country…") {
                        TorCountryList(profileID: $profileID)
                    }
                    .accessibilityIdentifier("chooseTorCountry")
                } header: {
                    Text("Country")
                } footer: {
                    if BrowsingProfile.torCountry(id: profileID) != nil {
                        Text("If Tor has no exit in this country, pages don't open. They never use another country or your own address.")
                    }
                }
                Section {
                    Label("Tabs share logins and cookies", systemImage: "person.2")
                } footer: {
                    Text("Tabs in this group share cookies, logins and site data with each other only. Other groups, ungrouped tabs and private tabs can't see them. New tabs opened from a tab in this group join the group.")
                }
                if existing != nil {
                    Section {
                        Button("Delete Group", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Group" : "Edit Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? "Create" : "Save") { save() }
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog("Delete this group?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Group and Its Logins", role: .destructive) {
                    guard let existing else { return }
                    Task {
                        await store.deleteGroup(existing)
                        dismiss()
                    }
                }
            } message: {
                Text("Its tabs close and its cookies and logins are deleted.")
            }
            .onAppear {
                guard let existing else { return }
                name = existing.name
                colour = existing.colour
                profileID = existing.profileID ?? ""
            }
        }
    }

    private func save() {
        let chosen = profileID.isEmpty ? nil : profileID
        if var group = existing {
            group.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? group.name : name
            group.colour = colour
            group.profileID = chosen
            store.updateGroup(group)
        } else {
            store.createGroup(name: name, colour: colour, profileID: chosen)
            onCreate()
        }
        dismiss()
    }
}

// MARK: - Tab card

private struct TabCard: View {
    let tab: BrowserTab
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                preview
                    .frame(height: 200)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color(.separator), lineWidth: isSelected ? 3 : 0.5)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onSelect)
                    // A button for VoiceOver, which can't use a tap gesture.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tab.profile.usesProxy ? "\(tab.displayTitle), \(tab.profile.name)" : tab.displayTitle)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction(.default, onSelect)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.45))
                }
                .padding(8)
                .accessibilityLabel("Close \(tab.displayTitle)")
            }
            HStack(spacing: 4) {
                if tab.profile.usesProxy { Text(tab.profile.flag).font(.caption) }
                Text(tab.displayTitle)
                    .font(.footnote)
                    .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var preview: some View {
        if let snapshot = tab.snapshot {
            Image(uiImage: snapshot)
                .resizable()
                .scaledToFill()
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ZStack {
                Color(.secondarySystemGroupedBackground)
                Image(systemName: tab.isPrivate ? "hand.raised" : "globe")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
