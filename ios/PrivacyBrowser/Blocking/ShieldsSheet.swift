import SwiftUI

/// The shield panel for the site in the current tab.
struct ShieldsSheet: View {
    let tab: BrowserTab
    @Binding var showSettings: Bool

    @Environment(TabStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let host = tab.host {
                    Section {
                        Toggle(isOn: Binding(
                            get: { settings.shieldsUp(for: host, isPrivate: tab.isPrivate) },
                            set: { store.setShields($0, for: tab) }
                        )) {
                            Label("Shields for This Site", systemImage: "shield.lefthalf.filled")
                        }
                        .disabled(!settings.blockTrackers)
                    } header: {
                        Text(Site.normalized(host))
                    } footer: {
                        Text(settings.blockTrackers
                             ? "If the site doesn't work, turn Shields off. The page reloads."
                             : "Blocking is off for all sites in Settings.")
                    }
                    Section {
                        Toggle(isOn: Binding(
                            get: { !settings.popupsBlocked(for: host, isPrivate: tab.isPrivate) },
                            set: { store.setPopupsAllowed($0, for: tab) }
                        )) {
                            Label("Allow Pop-ups", systemImage: "rectangle.on.rectangle")
                        }
                        .disabled(!settings.blockPopups)
                    } footer: {
                        Text(settings.blockPopups
                             ? "Pop-ups stay blocked on other sites. Ad pop-ups are blocked while Shields are on."
                             : "Pop-ups are allowed on all sites in Settings.")
                    }
                    Section("This Page") {
                        LabeledContent("Trackers and ads blocked", value: tab.blockedCount.formatted())
                        LabeledContent("Connection", value: tab.isSecure ? "Secure (HTTPS)" : "Not secure")
                        NavigationLink("Check What Sites See") { ConnectionCheckView(tab: tab) }
                    }
                    if !tab.blockedHosts.isEmpty {
                        Section("Blocked on This Page") {
                            ForEach(tab.blockedHosts.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }, id: \.key) { host, count in
                                LabeledContent(host, value: count.formatted())
                            }
                        }
                    }
                } else {
                    Section {
                        Text("Shields block ads and trackers on every site you open.")
                    }
                }
                Section {
                    LabeledContent("Blocked since you installed One Browser", value: settings.totalBlocked.formatted())
                    Button {
                        dismiss()
                        showSettings = true
                    } label: {
                        // Like the rows in Settings: blue text is hard to read on a half-height sheet.
                        HStack {
                            Text("Blocking Settings")
                                .foregroundStyle(Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.quietText)
                        }
                    }
                }
            }
            .navigationTitle("Shields")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
