import SwiftUI

/// One library or data set in legal/app/licenses.json (built by tools/build_licenses.py).
struct OpenSourceItem: Decodable, Identifiable, Hashable {
    let name: String
    let version: String?
    let license: String
    let url: String
    let platforms: [String]
    let text: String

    var id: String { name }
}

struct OpenSourceList: Decodable {
    let items: [OpenSourceItem]
    let texts: [String: String]

    static func load(bundle: Bundle = .main) -> OpenSourceList? {
        guard let url = bundle.url(forResource: "licenses", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(OpenSourceList.self, from: data)
    }

    /// The items shipped in the iOS app, in the file's order.
    var iosItems: [OpenSourceItem] {
        items.filter { $0.platforms.contains("ios") }
    }
}

struct LicensesView: View {
    @State private var list = OpenSourceList.load()

    var body: some View {
        Group {
            if let list {
                List {
                    Section {
                        ForEach(list.iosItems) { item in
                            NavigationLink(value: item) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                    Text(item.license)
                                        .font(.caption)
                                        .foregroundStyle(Color.quietText)
                                }
                            }
                        }
                    } footer: {
                        Text("One Browser is built with these open-source projects and data. Thank you to everyone who makes them.")
                    }
                }
                .navigationDestination(for: OpenSourceItem.self) { item in
                    LicenseTextView(item: item, text: list.texts[item.text] ?? "")
                }
            } else {
                ContentUnavailableView("Licenses unavailable", systemImage: "doc.text")
            }
        }
        .navigationTitle("Open-Source Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseTextView: View {
    let item: OpenSourceItem
    let text: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let version = item.version {
                    Text(version).font(.caption).foregroundStyle(Color.quietText)
                }
                if let url = URL(string: item.url) {
                    Link(item.url, destination: url).font(.footnote)
                }
                Text(text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Shows the privacy policy bundled in the app (legal/app/privacy-policy.md), so it
/// reads the same offline as on the web.
struct PrivacyPolicyView: View {
    private let lines = PrivacyPolicyView.loadLines()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    line
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func loadLines() -> [Text] {
        guard let url = Bundle.main.url(forResource: "privacy-policy", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else {
            return [Text("The privacy policy didn't load.")]
        }
        return markdown.split(separator: "\n", omittingEmptySubsequences: true).map { raw in
            let line = String(raw)
            if line.hasPrefix("# ") { return Text(line.dropFirst(2)).font(.title2.bold()) }
            if line.hasPrefix("## ") { return Text(line.dropFirst(3)).font(.headline) }
            if line.hasPrefix("- ") { return Text("•  ") + Text(line.dropFirst(2)) }
            return Text(line)
        }
    }
}
