import SwiftUI

/// What a new tab shows before a site is opened.
struct StartPage: View {
    let isPrivate: Bool
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: isPrivate ? "hand.raised.fill" : "shield.lefthalf.filled")
                    .font(.system(size: 52))
                    .foregroundStyle(isPrivate ? Color.purple : Color.accentColor)
                    .padding(.top, 80)
                    .accessibilityHidden(true)
                Text(isPrivate ? "Private Browsing" : "One Browser")
                    .font(.title.bold())
                Text(isPrivate
                     ? "This tab keeps no history, cookies or site data. Closing it forgets everything."
                     : "Ads and trackers are blocked on every site.")
                    .font(.body)
                    .foregroundStyle(Color.quietText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                if !isPrivate, settings.totalBlocked > 0 {
                    LabeledContent("Blocked so far", value: settings.totalBlocked.formatted())
                        .padding()
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal, 32)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
    }
}

/// Shown instead of the page when it couldn't load.
struct PageProblemView: View {
    let tab: BrowserTab

    var body: some View {
        Group {
            if let fallback = tab.insecureFallback {
                ContentUnavailableView {
                    Label("Not a Secure Site", systemImage: "lock.slash")
                } description: {
                    Text("\(fallback.host() ?? "This site") doesn't offer a secure connection. HTTPS Only is on, so One Browser stopped before opening it.")
                } actions: {
                    Button("Continue to Site") { tab.continueInsecure() }
                        .buttonStyle(.bordered)
                }
            } else if let error = tab.loadError {
                ContentUnavailableView {
                    Label("Can't Open This Page", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { tab.reload() }
                        .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}
