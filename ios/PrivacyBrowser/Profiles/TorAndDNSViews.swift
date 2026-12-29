import SwiftUI

/// Settings > Tor.
struct TorSettingsView: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(AppNetwork.self) private var network
    @Environment(TabStore.self) private var store
    @State private var customText = ""
    @State private var problem: String?

    var body: some View {
        @Bindable var profiles = profiles
        Form {
            Section {
                Toggle("Tor", isOn: $profiles.torEnabled)
                if profiles.torEnabled {
                    LabeledContent("Status", value: statusText)
                    if case .starting(let progress, _) = network.tor.state {
                        ProgressView(value: Double(progress), total: 100)
                    }
                }
            } footer: {
                Text("Tor sends a tab through three volunteer computers, so sites don't see your address and no single one sees both you and the site. It's slower. Use it in a tab by choosing the Tor profile.\n\nTor is a trademark of The Tor Project (torproject.org). One Browser is not endorsed or sponsored by, or affiliated with, the Tor Project.")
            }
            .onChange(of: profiles.torEnabled) { _, _ in store.applyNetworkChange() }

            if profiles.torEnabled {
                Section {
                    Picker("Exit Country", selection: $profiles.torExitCountry) {
                        Text("Any Country").tag("")
                        ForEach(Countries.all, id: \.code) { country in
                            Text("\(BrowsingProfile.flag(for: country.code)) \(country.name)").tag(country.code.lowercased())
                        }
                    }
                    .onChange(of: profiles.torExitCountry) { _, _ in store.applyNetworkChange(rebuildAll: true) }
                    Button("New Tor Address", systemImage: "arrow.triangle.2.circlepath") {
                        network.tor.newIdentity()
                    }
                } footer: {
                    Text("Choosing a country makes Tor slower, and some countries have few exits.")
                }

                Section {
                    Picker("Bridges", selection: $profiles.bridgeMode) {
                        ForEach(BridgeMode.allCases) { mode in Text(mode.name).tag(mode) }
                    }
                    .onChange(of: profiles.bridgeMode) { _, mode in
                        if mode.isBuiltin { Task { await TorBridges.refresh(); store.applyNetworkChange() } }
                        else { store.applyNetworkChange() }
                    }
                    if profiles.bridgeMode == .custom {
                        TextEditor(text: $customText)
                            .font(.caption.monospaced())
                            .frame(minHeight: 100)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Use These Bridges") { saveCustom() }
                    }
                    if let problem { Text(problem).foregroundStyle(.red) }
                } header: {
                    Text("Bridges")
                } footer: {
                    Text("Use a bridge where Tor is blocked. Snowflake works in most places. For your own bridges, get them at bridges.torproject.org or from @GetBridgesBot on Telegram and paste the lines here.")
                }
            }
        }
        .navigationTitle("Tor")
        .onAppear { customText = profiles.customBridges }
    }

    private var statusText: String {
        if let problem = network.tor.problem { return problem }
        return switch network.tor.state {
        case .off: "Off"
        case .starting(let progress, let summary): summary.isEmpty ? "Connecting \(progress)%" : "\(summary) (\(progress)%)"
        case .ready: "Connected"
        case .failed(let message): message
        }
    }

    private func saveCustom() {
        do {
            _ = try TorBridges.lines(for: .custom, custom: customText)
            profiles.customBridges = customText
            problem = nil
            store.applyNetworkChange()
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// The countries Tor can leave from, for a tab group.
struct TorCountryList: View {
    @Binding var profileID: String
    @Environment(AppNetwork.self) private var network
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let known = network.tor.exitCountries
        List {
            Section {
                ForEach(TorCountries.list(known).filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, id: \.code) { country in
                    let id = BrowsingProfile.tor(country: country.code).id
                    Button {
                        profileID = id
                        dismiss()
                    } label: {
                        HStack {
                            Text("\(BrowsingProfile.flag(for: country.code)) \(country.name)").foregroundStyle(Color.primary)
                            Spacer()
                            if let detail = country.detail { Text(detail).font(.caption).foregroundStyle(Color.quietText) }
                            if id == profileID { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityAddTraits(id == profileID ? .isSelected : [])
                    .accessibilityIdentifier("torCountry-\(country.code)")
                }
            } footer: {
                Text(known.isEmpty
                    ? "Tor hasn't connected yet, so some of these may have no exit. Choosing a country turns Tor on if it's off."
                    : "Countries where Tor has exits now. Choosing one turns Tor on if it's off.")
            }
        }
        .searchable(text: $search)
        .navigationTitle("Tor Country")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The same choice as a menu, for the tab that's open.
struct TorCountryMenu: View {
    let choose: (String) -> Void
    @Environment(AppNetwork.self) private var network

    var body: some View {
        Menu("Tor Country") {
            ForEach(TorCountries.list(network.tor.exitCountries), id: \.code) { country in
                Button("\(BrowsingProfile.flag(for: country.code)) \(country.name)") { choose(country.code) }
            }
        }
    }
}

enum TorCountries {
    struct Row {
        var code: String
        var name: String
        var detail: String?
    }

    /// Countries with exits by name, or all countries while Tor hasn't said.
    static func list(_ known: [TorExitCountry]) -> [Row] {
        guard !known.isEmpty else { return Countries.all.map { Row(code: $0.code, name: $0.name) } }
        let exits = Dictionary(known.map { ($0.code.uppercased(), $0) }) { first, _ in first }
        return Countries.all.compactMap { country in
            exits[country.code].map { Row(code: country.code, name: country.name, detail: $0.detail) }
        }
    }
}

/// Settings > Private DNS.
struct PrivateDNSView: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(AppNetwork.self) private var network
    @Environment(TabStore.self) private var store
    @State private var startingURL: String?

    var body: some View {
        @Bindable var profiles = profiles
        Form {
            Section {
                Picker("Private DNS", selection: $profiles.dnsMode) {
                    Text("Off (Your Network's DNS)").tag(DNSMode.system)
                    Text("A DNS Service").tag(DNSMode.preset)
                    Text("Custom Address").tag(DNSMode.custom)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } footer: {
                Text("Private DNS looks up sites over an encrypted connection, so your network and internet provider can't see or change which sites you visit. Tabs using a proxy, server or Tor already look sites up at the far end.")
            }
            if profiles.dnsMode == .preset {
                Section("Service") {
                    Picker("Service", selection: $profiles.dnsPresetID) {
                        ForEach(network.engine.dnsPresets) { preset in
                            VStack(alignment: .leading) {
                                Text(preset.name)
                                Text(preset.detail).font(.caption).foregroundStyle(Color.quietText)
                            }
                            .tag(preset.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if network.engine.dnsPresets.first(where: { $0.id == profiles.dnsPresetID })?.needsId == true {
                        TextField("NextDNS configuration ID", text: $profiles.nextDNSID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            }
            if profiles.dnsMode == .custom {
                Section {
                    TextField("https://dns.example/dns-query", text: $profiles.dnsCustomURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } footer: {
                    Text("A DNS-over-HTTPS address.")
                }
            }
        }
        .navigationTitle("Private DNS")
        .onAppear { startingURL = profiles.dohURL(presets: network.engine.dnsPresets)?.url }
        .onDisappear {
            if profiles.dohURL(presets: network.engine.dnsPresets)?.url != startingURL {
                store.applyNetworkChange(rebuildAll: true)
            }
        }
    }
}
