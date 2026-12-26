import QuickLook
import SwiftUI

/// Bookmarks, history and downloads in one sheet.
struct LibraryView: View {
    enum Section: String, CaseIterable, Identifiable {
        case bookmarks = "Bookmarks"
        case history = "History"
        case downloads = "Downloads"
        var id: String { rawValue }
    }

    @State var section: Section = .bookmarks
    /// Opens an address in the current tab.
    let open: (URL) -> Void
    @Environment(TabStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var preview: URL?
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                switch section {
                case .bookmarks: bookmarks
                case .history: history
                case .downloads: downloads
                }
            }
            .overlay { emptyState }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(section.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $section) {
                        ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if section == .history, !store.library.history.isEmpty {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Clear History", role: .destructive) { confirmClear = true }
                    }
                }
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { store.library.clearHistory() }
            }
            .quickLookPreview($preview)
        }
    }

    private func matches(_ title: String, _ url: URL) -> Bool {
        search.isEmpty || title.localizedCaseInsensitiveContains(search) || url.absoluteString.localizedCaseInsensitiveContains(search)
    }

    @ViewBuilder private var bookmarks: some View {
        let items = store.library.bookmarks.filter { matches($0.title, $0.url) }
        ForEach(items) { bookmark in
            row(title: bookmark.title, url: bookmark.url, detail: Site.normalized(bookmark.url.host() ?? ""))
        }
        .onDelete { offsets in store.library.removeBookmarks(Set(offsets.map { items[$0].id })) }
    }

    @ViewBuilder private var history: some View {
        let items = store.library.history.filter { matches($0.title, $0.url) }
        ForEach(items) { entry in
            row(title: entry.title.isEmpty ? entry.url.absoluteString : entry.title, url: entry.url,
                detail: entry.visited.formatted(.relative(presentation: .named)))
        }
        .onDelete { offsets in store.library.removeHistory(Set(offsets.map { items[$0].id })) }
    }

    @ViewBuilder private var downloads: some View {
        let items = store.downloads.items.filter { search.isEmpty || $0.fileName.localizedCaseInsensitiveContains(search) }
        ForEach(items) { item in
            DownloadRow(item: item) { preview = item.fileURL }
        }
        .onDelete { offsets in offsets.map { items[$0] }.forEach(store.downloads.remove) }
        if !items.isEmpty {
            Text("Downloaded files are also in the Files app, under On My iPhone > One Browser > Downloads.")
                .font(.footnote)
                .foregroundStyle(Color.quietText)
        }
    }

    private func row(title: String, url: URL, detail: String) -> some View {
        Button {
            open(url)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(Color.quietText).lineLimit(1)
            }
        }
        .contextMenu {
            Button("Open in New Tab", systemImage: "plus.square.on.square") {
                store.newDefaultTab(url: url)
                dismiss()
            }
            Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
            ShareLink(item: url)
        }
    }

    @ViewBuilder private var emptyState: some View {
        let empty: Bool = switch section {
        case .bookmarks: store.library.bookmarks.isEmpty
        case .history: store.library.history.isEmpty
        case .downloads: store.downloads.items.isEmpty
        }
        if empty {
            ContentUnavailableView {
                Label("No \(section.rawValue)", systemImage: section == .bookmarks ? "book" : section == .history ? "clock" : "arrow.down.circle")
            } description: {
                switch section {
                case .bookmarks: Text("Add a page from the More menu.")
                case .history: Text("Pages you visit in normal tabs show here. Private tabs keep no history.")
                case .downloads: Text("Files you download show here.")
                }
            }
        }
    }
}

private struct DownloadRow: View {
    let item: DownloadItem
    let preview: () -> Void

    var body: some View {
        HStack {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.fileName).lineLimit(1)
                switch item.state {
                case .running: ProgressView(value: item.fraction)
                case .finished: Text("Downloaded").font(.caption).foregroundStyle(Color.quietText)
                case .failed(let message): Text(message).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if item.state == .running {
                Button("Cancel", systemImage: "xmark.circle.fill") { item.cancel() }.labelStyle(.iconOnly)
            } else if item.state == .finished, let url = item.fileURL {
                ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if item.state == .finished { preview() } }
    }

    private var icon: String {
        switch item.state {
        case .running: "arrow.down.circle"
        case .finished: "doc"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        if case .failed = item.state { return .red }
        return .accentColor
    }
}
