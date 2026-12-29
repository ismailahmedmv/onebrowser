import SwiftUI

/// Shows what sites see from this tab: the address and country they see,
/// and whether WebRTC, DNS and storage are kept private.
struct ConnectionCheckView: View {
    let tab: BrowserTab
    @Environment(AppNetwork.self) private var network
    @State private var result: NetworkEngine.TestResult?
    @State private var checking = false

    var body: some View {
        Form {
            Section {
                if checking {
                    HStack { ProgressView(); Text("Checking through \(tab.profile.name)…") }
                } else if let result {
                    if result.ok {
                        LabeledContent("Address sites see", value: result.ip ?? "Unknown")
                        LabeledContent("Country sites see", value: result.country.map(Self.countryName) ?? "Unknown")
                    } else {
                        Label(result.error ?? "The check didn't finish.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                Button("Check Again") { Task { await check() } }.disabled(checking)
            } header: {
                Text("\(tab.profile.flag) \(tab.profile.name)")
            } footer: {
                Text("Asks Cloudflare's trace page, through this tab's route, which address it sees.")
            }
            Section("Protection in This Tab") {
                LabeledContent("WebRTC", value: tab.webRTCOff ? "Off in this tab" : "On (Direct)")
                LabeledContent("Passkeys", value: tab.passkeysOff ? "Off in this tab" : "On")
                LabeledContent("DNS", value: network.privateDNSOn ? "Private DNS" : tab.profile.usesProxy ? "Through the server" : "Your network's DNS")
                LabeledContent("Cookies and storage", value: tab.isPrivate ? "Thrown away when the tab closes" : tab.groupID != nil ? "Kept for this group only" : tab.profile.usesProxy ? "Kept for this country only" : "Normal")
            }
        }
        .navigationTitle("What Sites See")
        .navigationBarTitleDisplayMode(.inline)
        .task { await check() }
    }

    private func check() async {
        checking = true
        result = await network.engine.test(tab.profile.id)
        checking = false
    }

    private static func countryName(_ code: String) -> String {
        let name = Locale.current.localizedString(forRegionCode: code) ?? code
        let flag = code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(String.init).joined()
        return "\(flag) \(name)"
    }
}
