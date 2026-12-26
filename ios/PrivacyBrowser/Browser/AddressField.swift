import SwiftUI

/// The address and search field, with the shield button and reload or stop.
struct AddressField: View {
    let tab: BrowserTab
    var onShields: () -> Void

    @Environment(TabStore.self) private var store
    @Environment(WindowUI.self) private var ui
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onShields) {
                Image(systemName: tab.shieldsUp ? "shield.lefthalf.filled" : "shield.slash")
                    .foregroundStyle(tab.shieldsUp ? Color.accentColor : Color.secondary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(tab.shieldsUp ? "Shields are on" : "Shields are off")

            if !focused, tab.profile.usesProxy {
                Text(tab.profile.flag)
                    .font(.callout)
                    .accessibilityLabel("Profile \(tab.profile.name)")
            }

            if !focused, tab.url != nil {
                Image(systemName: tab.isSecure ? "lock.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(tab.isSecure ? Color.secondary : Color.orange)
                    .accessibilityLabel(tab.isSecure ? "Secure connection" : "Not secure")
            }

            TextField(tab.isPrivate ? "Search privately or enter website" : "Search or enter website", text: $text)
                .focused($focused)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .multilineTextAlignment(focused ? .leading : .center)
                .onSubmit {
                    store.open(text, in: tab)
                    focused = false
                }

            if focused, !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("Clear")
            } else if tab.isLoading {
                Button { tab.stop() } label: {
                    Image(systemName: "xmark").frame(width: 32, height: 32)
                }
                .accessibilityLabel("Stop Loading")
            } else if tab.url != nil {
                Button { tab.reload() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 32, height: 32)
                }
                .accessibilityLabel("Reload")
            }
        }
        .font(.body)
        .padding(.horizontal, 8)
        .frame(minHeight: 46)
        .coralGlass(cornerRadius: 23)
        .overlay(alignment: .bottom) {
            if tab.isLoading {
                ProgressView(value: tab.progress)
                    .progressViewStyle(.linear)
                    .padding(.horizontal, 18)
                    .offset(y: -2)
                    .accessibilityHidden(true)
            }
        }
        .tint(tab.isPrivate ? Color.purple : Color.accentColor)
        .onAppear { text = tab.displayAddress }
        // Command-L, or Open Location in the Mac's File menu.
        .onChange(of: ui.focusAddressRequest) { _, _ in focused = true }
        .onChange(of: focused) { _, isFocused in
            text = isFocused ? (tab.url?.absoluteString ?? "") : tab.displayAddress
        }
        .onChange(of: tab.url) { _, _ in
            if !focused { text = tab.displayAddress }
        }
    }
}
