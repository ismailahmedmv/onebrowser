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
