import SwiftUI

/// Shown over private tabs after the app was left, when Lock Private Tabs is on.
struct PrivateLockView: View {
    /// Small, inside the tab overview; otherwise it covers the screen.
    let compact: Bool
    @Environment(TabStore.self) private var store
    @State private var asked = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: compact ? 28 : 44))
                .foregroundStyle(.purple)
                .accessibilityHidden(true)
            Text("Private tabs are locked")
                .font(.headline)
            HStack {
                Button("Unlock") { Task { await store.unlockPrivateTabs() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                if !compact {
                    Button("Normal Tabs") {
                        if let tab = store.tabs.last { store.select(tab) } else { store.newTab() }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity)
        .padding(compact ? 24 : 0)
        .background(Color(uiColor: .systemBackground))
        .task {
            // Ask once by itself when it first appears full screen.
            guard !compact, !asked else { return }
            asked = true
            await store.unlockPrivateTabs()
        }
    }
}
