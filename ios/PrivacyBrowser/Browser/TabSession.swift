import Foundation

/// One normal tab as it's kept between launches. Private tabs are never saved.
struct SavedTab: Codable, Equatable {
    var url: URL?
    var title: String
    var profileID: String
    var groupID: UUID?
    /// The profile a site rule had put it on (ProfileStore.ruleAfter).
    var ruleProfileID: String?
    /// WebKit's back and forward history for the tab (WKWebView.interactionState).
    var state: Data?
}

/// The open tabs when the app last went to the background.
struct SavedSession: Codable, Equatable {
    var tabs: [SavedTab]
    /// Index in `tabs` of the tab that was showing.
    var selected: Int?
}

/// Reads and writes the saved tabs in Application Support. The file is
/// protected with the device passcode and left out of backups.
enum TabSessionFile {
    static var defaultURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return folder.appending(path: "tabs.plist")
    }

    static func load(from url: URL = defaultURL) -> SavedSession? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(SavedSession.self, from: data)
    }

    static func save(_ session: SavedSession, to url: URL = defaultURL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(session).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            var file = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
        } catch {
            // Losing the saved tabs is better than stopping the app.
        }
    }

    static func remove(at url: URL = defaultURL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes the saved tabs of every window, closed ones too.
    static func removeAll(in folder: URL = defaultURL.deletingLastPathComponent()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "plist" {
            let name = file.deletingPathExtension().lastPathComponent
            if name == "tabs" || name.hasPrefix("tabs-") { remove(at: file) }
        }
    }
}
