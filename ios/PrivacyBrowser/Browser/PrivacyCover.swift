import SwiftUI

/// Covers the screen while the app isn't active, so private pages don't
/// show in the app switcher.
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
            VStack(spacing: 12) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.purple)
                Text("One Browser")
                    .font(.headline)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
