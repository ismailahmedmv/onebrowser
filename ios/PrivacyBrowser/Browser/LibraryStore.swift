import Foundation
import Observation

struct Bookmark: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var url: URL
    var added = Date()
}

struct HistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var url: URL
    var visited: Date
}

/// Bookmarks and history, kept on the device only, in Application Support.
/// Private tabs never add to history. History older than 90 days, or past
/// 5,000 entries, is dropped.
@MainActor
@Observable
final class LibraryStore {
    private(set) var bookmarks: [Bookmark] = []
    private(set) var history: [HistoryEntry] = []

    nonisolated static let historyDays = 90
    nonisolated static let historyLimit = 5_000

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Library", directoryHint: .isDirectory)) {
        self.folder = folder
        bookmarks = Self.read([Bookmark].self, from: folder.appending(path: "bookmarks.json")) ?? []
        history = Self.trimmed(Self.read([HistoryEntry].self, from: folder.appending(path: "history.json")) ?? [], now: .now)
    }

    // MARK: - Bookmarks

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bookmarks.contains { $0.url == url }
    }

    func toggleBookmark(url: URL, title: String) {
        if let index = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.insert(Bookmark(title: title.isEmpty ? (url.host() ?? url.absoluteString) : title, url: url), at: 0)
        }
        save()
    }

    func removeBookmarks(_ ids: Set<UUID>) {
        bookmarks.removeAll { ids.contains($0.id) }
        save()
    }

    func renameBookmark(_ id: UUID, to title: String) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[index].title = title
        save()
    }

    // MARK: - History

    /// Adds a visit. The same address visited again moves to the top.
    func recordVisit(url: URL, title: String, at date: Date = .now) {
        guard url.scheme == "https" || url.scheme == "http" else { return }
        history.removeAll { $0.url == url }
        history.insert(HistoryEntry(title: title, url: url, visited: date), at: 0)
        history = Self.trimmed(history, now: date)
        save()
    }

    /// Updates the title of the latest visit once the page has one.
    func updateTitle(url: URL, title: String) {
        guard !title.isEmpty, let index = history.firstIndex(where: { $0.url == url }), history[index].title != title else { return }
        history[index].title = title
        save()
    }

    func removeHistory(_ ids: Set<UUID>) {
        history.removeAll { ids.contains($0.id) }
        save()
    }

    func clearHistory() {
        history = []
        // At once, not half a second later: "Clear When Leaving" may be the
        // last thing the app does before iOS suspends it.
        saveTask?.cancel()
        Self.write(bookmarks, to: folder.appending(path: "bookmarks.json"))
        Self.write(history, to: folder.appending(path: "history.json"))
    }

    /// Bookmarks and history entries that match what's typed, for the address bar.
    func suggestions(for text: String, limit: Int = 6) -> [(title: String, url: URL)] {
        let query = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard query.count >= 2 else { return [] }
        var seen = Set<URL>()
        var out: [(String, URL)] = []
        let candidates = bookmarks.map { ($0.title, $0.url) } + history.map { ($0.title, $0.url) }
        for (title, url) in candidates where !seen.contains(url) {
            let address = url.absoluteString.lowercased()
            if title.lowercased().contains(query) || address.contains(query) {
                seen.insert(url)
                out.append((title, url))
                if out.count == limit { break }
            }
        }
        return out
    }

    // MARK: - Files

    nonisolated static func trimmed(_ entries: [HistoryEntry], now: Date) -> [HistoryEntry] {
        let cutoff = now.addingTimeInterval(-Double(historyDays) * 86_400)
        return Array(entries.filter { $0.visited >= cutoff }.prefix(historyLimit))
    }

    /// Writes both files shortly after the last change, off the main thread.
    private func save() {
        saveTask?.cancel()
        let bookmarks = bookmarks, history = history, folder = folder
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            Self.write(bookmarks, to: folder.appending(path: "bookmarks.json"))
            Self.write(history, to: folder.appending(path: "history.json"))
        }
    }

    nonisolated private static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    nonisolated private static func write<T: Encodable>(_ value: T, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
