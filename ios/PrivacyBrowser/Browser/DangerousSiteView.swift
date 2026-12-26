import SwiftUI

/// Shown instead of a page that's on the phishing and malware list.
struct DangerousSiteView: View {
    let tab: BrowserTab

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 56))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text("This site may be dangerous")
                .font(.title2.bold())
            Text("\(tab.dangerWarning?.host() ?? "This site") is on a list of sites that steal passwords or card details, or spread malware. Going back is safest.")
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.quietText)
            Button("Go Back") { tab.leaveDangerousSite() }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            Button("Open Anyway") { tab.continueToDangerousSite() }
                .font(.footnote)
        }
        .padding(32)
        .frame(maxWidth: 520, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}
