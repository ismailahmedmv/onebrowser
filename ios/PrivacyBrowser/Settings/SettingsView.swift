import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(TabStore.self) private var store
    @Environment(ContentBlocker.self) private var blocker
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @State private var clearing = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section("Search") {
                    Picker("Search Engine", selection: $settings.searchEngine) {
                        ForEach(SearchEngine.allCases) { engine in
                            Text(engine.name).tag(engine)
                        }
                    }
                }

                if Platform.canBeDefaultBrowser {
                    Section {
                        if let link = Platform.defaultBrowserSettings {
                            Button("Default Browser") { UIApplication.shared.open(link) }
                        } else {
                            Text("Default Browser")
                        }
                    } footer: {
                        Text(Platform.isMac
                             ? "To open links from other apps here, choose One Browser in System Settings > Desktop & Dock > Default web browser."
                             : "Opens the Settings app. Choose One Browser there to open links from other apps here.")
                    }
                }

                Section {
                    Toggle("Block Trackers and Ads", isOn: $settings.blockTrackers)
                    Toggle("Block Pop-ups", isOn: $settings.blockPopups)
                    Toggle("Clean Tracking Links", isOn: $settings.cleanTrackingLinks)
                    Toggle("HTTPS Only", isOn: $settings.httpsOnly)
                } header: {
                    Text("Blocking")
                } footer: {
                    Text(blockerStatus)
                }

                Section {
                    Toggle("Reject Cookie Pop-ups", isOn: $settings.rejectCookieBanners)
                    Toggle("Fingerprint Protection", isOn: $settings.fingerprintProtection)
                    Toggle(isOn: $settings.blockVideoAds) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Block Video Ads")
                            Text("Removes ads from video players on websites.")
                                .font(.caption)
                                .foregroundStyle(Color.quietText)
                        }
                    }
                    Toggle("Warn About Dangerous Sites", isOn: $settings.warnDangerousSites)
                } header: {
                    Text("Protection")
                } footer: {
                    Text("Fingerprint protection gives sites slightly different answers each session, so they can't recognise your device. These apply to new pages.")
                }

                Section {
                    Toggle("Reopen Tabs at Launch", isOn: $settings.restoreTabs)
                    Toggle("Clear When Leaving the App", isOn: $settings.clearOnExit)
                    Toggle("Lock Private Tabs", isOn: $settings.lockPrivateTabs)
                } header: {
                    Text("Tabs and Data")
                } footer: {
                    Text("Clear When Leaving closes every tab and deletes cookies, site data and history each time you leave One Browser. Lock Private Tabs asks for Face ID, Touch ID or your passcode to see private tabs after you leave.")
                }

                if !settings.shieldsDownSites.isEmpty {
                    Section("Shields Off") {
                        ForEach(settings.shieldsDownSites, id: \.self) { site in
                            Text(site)
                        }
                        .onDelete { offsets in
                            settings.shieldsDownSites.remove(atOffsets: offsets)
                            store.applyBlockingToAllTabs()
                        }
                    }
                }

                Section {
                    Button("Clear Browsing Data", role: .destructive) { confirmClear = true }
                        .disabled(clearing)
                } footer: {
                    Text("Removes cookies, cache and site data from normal tabs, in every country profile. Private tabs never keep any.")
                }

                Section {
                    NavigationLink {
                        ProfilesView()
                    } label: {
                        LabeledContent {
                            Text("\(profiles.defaultProfile.flag) \(profiles.defaultProfile.name)")
                        } label: {
                            Label("Country Profiles", systemImage: "globe")
                        }
                    }
                    NavigationLink {
                        PrivateDNSView()
                    } label: {
                        LabeledContent {
                            Text(profiles.dnsMode == .system ? "Off" : "On")
                        } label: {
                            Label("Private DNS", systemImage: "lock.shield")
                        }
                    }
                    NavigationLink {
                        TorSettingsView()
                    } label: {
                        LabeledContent {
                            Text(profiles.torEnabled ? "On" : "Off")
                        } label: {
                            Label("Tor", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                    }
                } header: {
                    Text("Network")
                } footer: {
                    Text("Use your own proxy or server, Tor and encrypted DNS. One Browser never sends your browsing through servers of its own.")
                }

                Section("About") {
                    LabeledContent("Version", value: Self.version)
                    NavigationLink("Privacy Policy") { PrivacyPolicyView() }
                    NavigationLink("Open-Source Licenses") { LicensesView() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Clear browsing data?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Browsing Data", role: .destructive) {
                    clearing = true
                    Task {
                        await store.clearBrowsingData()
                        clearing = false
                    }
                }
            } message: {
                Text("You'll be signed out of websites.")
            }
            .onChange(of: settings.blockTrackers) { _, _ in store.applyBlockingToAllTabs() }
            .onChange(of: settings.blockPopups) { _, _ in store.applyBlockingToAllTabs() }
            .onChange(of: settings.rejectCookieBanners) { _, _ in store.applyBlockingToAllTabs() }
            .onChange(of: settings.fingerprintProtection) { _, _ in store.applyBlockingToAllTabs() }
            .onChange(of: settings.blockVideoAds) { _, _ in store.applyBlockingToAllTabs() }
        }
    }

    private var blockerStatus: String {
        switch blocker.status {
        case .loading: "Loading the blocklist…"
        case .ready(let domains): "\(domains.formatted()) ad and tracker domains on the list. HTTPS Only applies to new tabs and new pages."
        case .failed(let message): "The blocklist didn't load: \(message)"
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
