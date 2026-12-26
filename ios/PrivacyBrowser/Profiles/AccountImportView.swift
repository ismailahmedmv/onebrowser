import SwiftUI

/// Proxy and VPN services whose accounts the user can add.
enum AccountProvider: String, CaseIterable, Identifiable {
    case webshare, nordVPN, pia

    var id: String { rawValue }

    var name: String {
        switch self {
        case .webshare: "Webshare"
        case .nordVPN: "NordVPN"
        case .pia: "Private Internet Access"
        }
    }

    var help: String {
        switch self {
        case .webshare:
            "Use an API key from your Webshare dashboard (API > Keys). All the proxies in your plan are added, each with its country."
        case .nordVPN:
            "Use your NordVPN service credentials, not your email: Nord Account > NordVPN > Set up NordVPN manually > Service credentials. SOCKS5 servers are in the Netherlands, Sweden and the US; HTTPS servers cover most countries."
        case .pia:
            "Use the SOCKS5 user name and password from PIA's Client Control Panel > Downloads > VPN Settings (they start with x and differ from your login). PIA's SOCKS5 server is in the Netherlands."
        }
    }
}

struct AccountImportView: View {
    let provider: AccountProvider
    @Environment(ProfileStore.self) private var profiles
    @Environment(TabStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var user = ""
    @State private var password = ""
    @State private var nordHTTPS = false
    @State private var nordCountry = "DE"
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                if provider == .webshare {
                    SecureField("API key", text: $apiKey)
                } else {
                    TextField("User name", text: $user)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                }
            } footer: {
                Text(provider.help)
            }
            if provider == .nordVPN {
                Section {
                    Toggle("HTTPS Servers in a Country", isOn: $nordHTTPS)
                    if nordHTTPS {
                        Picker("Country", selection: $nordCountry) {
                            ForEach(Countries.all, id: \.code) { country in
                                Text("\(BrowsingProfile.flag(for: country.code)) \(country.name)").tag(country.code)
                            }
                        }
                    }
                } footer: {
                    Text(nordHTTPS ? "Adds NordVPN's three least busy HTTPS proxy servers in that country." : "Adds NordVPN's SOCKS5 servers.")
                }
            }
            if let problem {
                Section { Text(problem).foregroundStyle(.red) }
            }
        }
        .navigationTitle(provider.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if working {
                    ProgressView()
                } else {
                    Button("Add") { Task { await add() } }.disabled(!ready)
                }
            }
        }
    }

    private var ready: Bool {
        provider == .webshare ? !apiKey.isEmpty : !user.isEmpty && !password.isEmpty
    }

    private func add() async {
        working = true
        problem = nil
        defer { working = false }
        let account: NetworkEngine.Account
        switch provider {
        case .webshare: account = .webshare(apiKey: apiKey)
        case .nordVPN: account = nordHTTPS ? .nordHTTPS(user: user, password: password, country: nordCountry) : .nordSocks(user: user, password: password)
        case .pia: account = .pia(user: user, password: password)
        }
        do {
            let found = try await NetworkEngine.importAccount(account)
            profiles.add(found)
            store.applyNetworkChange()
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Country codes and names in the user's language, sorted by name.
enum Countries {
    struct Country {
        let code: String
        let name: String
    }

    static let all: [Country] = Locale.Region.isoRegions
        .map(\.identifier)
        .filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        .compactMap { code in
            guard let name = Locale.current.localizedString(forRegionCode: code) else { return nil }
            return Country(code: code, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}
