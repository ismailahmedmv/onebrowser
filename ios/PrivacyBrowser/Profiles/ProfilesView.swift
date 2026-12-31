import SwiftUI

/// Settings > Country Profiles: the user's own servers and accounts.
struct ProfilesView: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(AppNetwork.self) private var network
    @Environment(TabStore.self) private var store
    @State private var adding: ProfileKind?
    @State private var showPaste = false
    @State private var importing: AccountProvider?
    @State private var newRuleSite = ""

    var body: some View {
        @Bindable var profiles = profiles
        Form {
            if profiles.unreadable {
                Section {
                    Label("Your Saved Servers Can't Be Read", systemImage: "exclamationmark.triangle")
                    Button("Try Again") { store.readProfilesAgain() }
                    Button("Go On Without Them", role: .destructive) {
                        profiles.startOver()
                        store.applyNetworkChange(rebuildAll: true)
                    }
                } footer: {
                    Text("Pages don't load until your servers can be read, rather than going out without them. Restarting your device can help. Going on without them deletes them from this device.")
                }
            }
            Section {
                Picker("New Tabs Use", selection: $profiles.defaultProfileID) {
                    ForEach(profiles.choices(including: profiles.defaultProfileID)) { profile in
                        Text("\(profile.flag) \(profile.name)").tag(profile.id)
                    }
                }
                .disabled(profiles.unreadable)
            } footer: {
                Text("Each profile keeps its own cookies, so sites can't link what you do in different countries. If a profile's server can't be reached, its pages don't load rather than going out without it. In tabs that use a server or Tor, passkeys and video calls are off, to help hide your real address. Sign in there with a password, or open the site in a tab that uses Direct.")
            }

            Section("Profiles") {
                ForEach(profiles.profiles) { profile in
                    NavigationLink {
                        ProfileDetailView(profileID: profile.id)
                    } label: {
                        ProfileRow(profile: profile, status: network.status(of: profile))
                    }
                    .deleteDisabled(profile.kind == .direct || profile.kind == .tor)
                }
                .onDelete { offsets in
                    let all = profiles.profiles
                    for index in offsets where all[index].kind != .direct && all[index].kind != .tor {
                        let id = all[index].id
                        profiles.delete(id: id)
                        Task { await network.engine.removeData(for: id, groups: network.profiles.groups) }
                    }
                    store.applyNetworkChange()
                }
                Menu {
                    Button("Paste a Link", systemImage: "doc.on.clipboard") { showPaste = true }
                    Section("Add by Hand") {
                        ForEach(ProfileKind.addable) { kind in
                            Button(kind.name) { adding = kind }
                        }
                    }
                    Section("From an Account") {
                        ForEach(AccountProvider.allCases) { provider in
                            Button(provider.name) { importing = provider }
                        }
                    }
                } label: {
                    // The whole row opens the menu, not only the words.
                    Label("Add Profile", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("Add Profile")
                .disabled(profiles.unreadable)
            }

            Section {
                ForEach(profiles.rules) { rule in
                    LabeledContent(rule.site, value: profiles.profile(id: rule.profileId).map { "\($0.flag) \($0.name)" } ?? "Direct")
                }
                .onDelete { offsets in
                    profiles.rules.remove(atOffsets: offsets)
                    store.applyNetworkChange()
                }
                HStack {
                    TextField("Add a site, e.g. bbc.co.uk", text: $newRuleSite)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Menu("Add") {
                        ForEach(profiles.profiles) { profile in
                            Button("\(profile.flag) \(profile.name)") {
                                profiles.setRule(site: newRuleSite, profileID: profile.id)
                                newRuleSite = ""
                                store.applyNetworkChange()
                            }
                        }
                    }
                    .disabled(newRuleSite.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Sites That Always Use a Profile")
            } footer: {
                Text("These sites go through the chosen profile in every tab, for example a streaming site through your UK server, with everything their pages load. They open with that profile's own cookies, so you may have to sign in again. While a site here uses a server or Tor, video calls are off in every tab, to help hide your real address from that site.")
            }
        }
        .navigationTitle("Country Profiles")
        // Groups without a country of their own follow the default right away.
        .onChange(of: profiles.defaultProfileID) { _, _ in store.applyNetworkChange() }
        .sheet(item: $adding) { kind in
            NavigationStack {
                ProfileEditor(profile: BrowsingProfile(name: "", kind: kind, port: kind.defaultPort), isNew: true)
            }
        }
        .sheet(isPresented: $showPaste) {
            NavigationStack { PasteLinkView() }
        }
        .sheet(item: $importing) { provider in
            NavigationStack { AccountImportView(provider: provider) }
        }
    }
}

struct ProfileRow: View {
    let profile: BrowsingProfile
    var status: String?

    var body: some View {
        HStack(spacing: 12) {
            Text(profile.flag).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name.isEmpty ? profile.kind.name : profile.name)
                Text(status ?? profile.subtitle)
                    .font(.caption)
                    .foregroundStyle(status == nil ? Color.secondary : Color.orange)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One profile: test it, edit it, or open a tab with it.
struct ProfileDetailView: View {
    let profileID: String
    @Environment(ProfileStore.self) private var profiles
    @Environment(AppNetwork.self) private var network
    @Environment(TabStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var testing = false
    @State private var result: NetworkEngine.TestResult?
    @State private var editing = false

    var body: some View {
        if let profile = profiles.profile(id: profileID) {
            Form {
                Section {
                    LabeledContent("Type", value: profile.kind.name)
                    if let host = profile.host, let port = profile.port {
                        LabeledContent("Server", value: "\(host):\(port)")
                    }
                    if let country = profile.country {
                        LabeledContent("Country", value: "\(profile.flag) \(Locale.current.localizedString(forRegionCode: country) ?? country)")
                    }
                }
                Section {
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Label("Test Connection", systemImage: "bolt.horizontal")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing)
                    if let result { TestResultView(result: result, profile: profile) }
                } footer: {
                    Text("The test asks Cloudflare which address and country sites see.")
                }
                Section {
                    Button("Open a Tab with This Profile", systemImage: "plus.square.on.square") {
                        store.newTab(profileID: profile.id)
                        dismiss()
                    }
                    Button("Open a Private Tab with This Profile", systemImage: "hand.raised") {
                        store.newTab(isPrivate: true, profileID: profile.id)
                        dismiss()
                    }
                }
            }
            .navigationTitle("\(profile.flag) \(profile.name)")
            .toolbar {
                if profile.kind != .direct && profile.kind != .tor {
                    Button("Edit") { editing = true }
                }
            }
            .sheet(isPresented: $editing) {
                NavigationStack { ProfileEditor(profile: profile, isNew: false) }
            }
        }
    }

    private func runTest() async {
        testing = true
        result = nil
        result = await network.engine.test(profileID)
        testing = false
    }
}

struct TestResultView: View {
    let result: NetworkEngine.TestResult
    let profile: BrowsingProfile
    @Environment(ProfileStore.self) private var profiles
    @Environment(TabStore.self) private var store

    var body: some View {
        if result.ok {
            VStack(alignment: .leading, spacing: 4) {
                Label("Connected in \(result.latencyMs ?? 0) ms", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if let ip = result.ip { Text("Sites see \(ip)").font(.callout) }
                if let country = result.country {
                    Text("from \(BrowsingProfile.flag(for: country)) \(Locale.current.localizedString(forRegionCode: country) ?? country)")
                        .font(.callout)
                }
            }
        } else if let key = result.sshHostKey {
            VStack(alignment: .leading, spacing: 8) {
                Label("New server key", systemImage: "key")
                Text("The server's key is \(key). Check it matches your server (ssh-keygen -lf on the server), then trust it.")
                    .font(.callout)
                Button("Trust This Key") {
                    var trusted = profile
                    trusted.sshHostKey = key
                    profiles.update(trusted)
                    store.applyNetworkChange()
                }
            }
        } else {
            Label(result.error ?? "Couldn't connect.", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        }
    }
}

/// Adds or changes a profile by hand.
struct ProfileEditor: View {
    @State var profile: BrowsingProfile
    let isNew: Bool
    @Environment(ProfileStore.self) private var profiles
    @Environment(TabStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var portText = ""

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $profile.name)
                Picker("Country", selection: Binding(get: { profile.country ?? "" }, set: { profile.country = $0.isEmpty ? nil : $0 })) {
                    Text("Not Set").tag("")
                    ForEach(Countries.all, id: \.code) { country in
                        Text("\(BrowsingProfile.flag(for: country.code)) \(country.name)").tag(country.code)
                    }
                }
            } footer: {
                Text("The country is a label for you; the server decides where you appear.")
            }
            Section(profile.kind.name) {
                TextField("Server address", text: optional(\.host))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Port", text: $portText)
                    .keyboardType(.numberPad)
                if profile.kind != .vless {
                    TextField(profile.kind == .ssh ? "User name" : "User name (optional)", text: optional(\.username))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(profile.kind == .ssh ? "Password (or use a key)" : "Password (optional)", text: optional(\.password))
                }
                if profile.kind == .https {
                    TextField("Certificate name (optional)", text: optional(\.sni))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            if profile.kind == .ssh {
                Section {
                    TextEditor(text: optional(\.sshPrivateKey))
                        .font(.caption.monospaced())
                        .frame(minHeight: 100)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Key passphrase (if any)", text: optional(\.sshKeyPassphrase))
                } header: {
                    Text("Private Key (optional)")
                } footer: {
                    Text("Paste an OpenSSH private key. The first time you connect, the app shows the server's key for you to check and trust.")
                }
            }
            if profile.kind == .vless {
                VLESSFields(vless: Binding(get: { profile.vless ?? VLESSSettings() }, set: { profile.vless = $0 }))
            }
            Section {
                TextField("Sites that skip this profile, comma separated", text: Binding(
                    get: { (profile.bypass ?? []).joined(separator: ", ") },
                    set: { profile.bypass = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            } footer: {
                Text("For example your bank, so it sees your home address.")
            }
        }
        .navigationTitle(isNew ? "New \(profile.kind.name)" : "Edit Profile")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            portText = profile.port.map(String.init) ?? ""
            if isNew, profile.kind == .vless, profile.vless == nil {
                profile.vless = VLESSSettings(security: "reality")
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(!isValid)
            }
        }
    }

    private var isValid: Bool {
        guard let host = profile.host, !host.isEmpty, let port = Int(portText), (1...65535).contains(port) else { return false }
        switch profile.kind {
        case .ssh:
            return !(profile.username ?? "").isEmpty && (!(profile.password ?? "").isEmpty || !(profile.sshPrivateKey ?? "").isEmpty)
        case .vless:
            guard let v = profile.vless, !v.uuid.isEmpty else { return false }
            return v.security != "reality" || !(v.pbk ?? "").isEmpty
        default:
            return true
        }
    }

    private func save() {
        profile.port = Int(portText)
        profile.host = profile.host?.trimmingCharacters(in: .whitespaces)
        if profile.name.isEmpty { profile.name = profile.host ?? profile.kind.name }
        if isNew { profiles.add([profile]) } else { profiles.update(profile) }
        store.applyNetworkChange(rebuildAll: !isNew)
        dismiss()
    }

    private func optional(_ path: WritableKeyPath<BrowsingProfile, String?>) -> Binding<String> {
        Binding(get: { profile[keyPath: path] ?? "" }, set: { profile[keyPath: path] = $0.isEmpty ? nil : $0 })
    }
}

private struct VLESSFields: View {
    @Binding var vless: VLESSSettings

    var body: some View {
        Section {
            TextField("User ID (UUID)", text: $vless.uuid)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Picker("Security", selection: Binding(get: { vless.security ?? "none" }, set: { vless.security = $0 })) {
                Text("Reality").tag("reality")
                Text("TLS").tag("tls")
                Text("None").tag("none")
            }
            Picker("Transport", selection: Binding(get: { vless.type ?? "tcp" }, set: { vless.type = $0 })) {
                Text("TCP").tag("tcp")
                Text("XHTTP").tag("xhttp")
                Text("WebSocket").tag("ws")
                Text("gRPC").tag("grpc")
            }
            field("Flow, e.g. xtls-rprx-vision", \.flow)
            field("Server name (SNI)", \.sni)
            if vless.security == "reality" {
                field("Public key", \.pbk)
                field("Short ID", \.sid)
            }
            if ["ws", "xhttp"].contains(vless.type ?? "") {
                field("Path", \.path)
                field("Host", \.hostHeader)
            }
            if vless.type == "grpc" { field("Service name", \.serviceName) }
        } header: {
            Text("VLESS")
        } footer: {
            Text("Easiest is to paste the vless:// link from your server instead.")
        }
    }

    private func field(_ title: String, _ path: WritableKeyPath<VLESSSettings, String?>) -> some View {
        TextField(title, text: Binding(get: { vless[keyPath: path] ?? "" }, set: { vless[keyPath: path] = $0.isEmpty ? nil : $0 }))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }
}

/// Adds profiles from pasted links, one per line.
struct PasteLinkView: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(TabStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.callout.monospaced())
                    .frame(minHeight: 140)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("Links")
                Button("Paste from Clipboard", systemImage: "doc.on.clipboard") {
                    text = UIPasteboard.general.string ?? ""
                }
            } footer: {
                Text("vless://, socks5://, http://, https:// or ssh:// links, or host:port:user:password lines from Webshare and others. One per line.")
            }
            if let problem {
                Section { Text(problem).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Paste Links")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") { add() }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func add() {
        var added: [BrowsingProfile] = []
        for (number, line) in text.split(whereSeparator: \.isNewline).enumerated() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            do {
                added.append(try NetworkEngine.parseLink(line))
            } catch {
                problem = "Line \(number + 1): \(error.localizedDescription)"
                return
            }
        }
        profiles.add(added)
        store.applyNetworkChange()
        dismiss()
    }
}
