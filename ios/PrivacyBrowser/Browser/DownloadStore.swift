import Foundation
import Observation
import WebKit

/// One file being downloaded, or downloaded.
@MainActor
@Observable
final class DownloadItem: Identifiable {
    enum State: Equatable {
        case running
        case finished
        case failed(String)
    }

    let id = UUID()
    let sourceURL: URL?
    private(set) var fileName: String
    private(set) var fileURL: URL?
    private(set) var fraction = 0.0
    fileprivate(set) var state: State = .running
    @ObservationIgnored fileprivate var download: WKDownload?
    @ObservationIgnored fileprivate var progressObservation: NSKeyValueObservation?

    init(sourceURL: URL?, fileName: String) {
        self.sourceURL = sourceURL
        self.fileName = fileName
    }

    fileprivate func setDestination(_ url: URL) {
        fileURL = url
        fileName = url.lastPathComponent
    }

    fileprivate func setFraction(_ value: Double) { fraction = value }

    func cancel() {
        download?.cancel { _ in }
        state = .failed("Cancelled")
    }
}

/// Downloads go to the app's Downloads folder, which also shows in the
/// Files app under One Browser. They go through the tab's data store, so a
/// tab's country, Tor or private DNS route applies to its downloads too.
@MainActor
@Observable
final class DownloadStore: NSObject {
    private(set) var items: [DownloadItem] = []

    static var folder: URL {
        #if targetEnvironment(macCatalyst)
        // ~/Downloads, like any Mac app (sandbox entitlement files.downloads.read-write).
        return URL.downloadsDirectory
        #else
        return URL.documentsDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
        #endif
    }

    /// One list for every window, so a download shows wherever you look.
    static let shared = DownloadStore()

    func track(_ download: WKDownload) {
        let item = DownloadItem(sourceURL: download.originalRequest?.url, fileName: download.originalRequest?.url?.lastPathComponent ?? "Download")
        item.download = download
        item.progressObservation = download.progress.observe(\.fractionCompleted) { [weak item] progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in item?.setFraction(value) }
        }
        download.delegate = self
        items.insert(item, at: 0)
    }

    /// Takes a finished download off the list and deletes its file.
    func remove(_ item: DownloadItem) {
        if item.state == .running { item.cancel() }
        if let url = item.fileURL { try? FileManager.default.removeItem(at: url) }
        items.removeAll { $0.id == item.id }
    }

    /// Finished files only: running and failed downloads stay listed.
    func clearFinished() {
        items.removeAll { $0.state == .finished }
    }

    fileprivate func item(for download: WKDownload) -> DownloadItem? {
        items.first { $0.download === download }
    }

    /// A name that isn't taken yet in the Downloads folder: "file (2).pdf".
    nonisolated static func uniqueURL(for suggested: String, in folder: URL, exists: (URL) -> Bool) -> URL {
        let cleaned = suggested
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.isEmpty || cleaned.hasPrefix(".") ? "Download" + cleaned : cleaned
        var candidate = folder.appending(path: name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while exists(candidate) {
            let next = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            candidate = folder.appending(path: next)
            n += 1
        }
        return candidate
    }
}

extension DownloadStore: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = Self.uniqueURL(for: suggestedFilename, in: folder) { FileManager.default.fileExists(atPath: $0.path) }
        item(for: download)?.setDestination(url)
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = item(for: download) else { return }
        item.state = .finished
        item.setFraction(1)
        item.progressObservation = nil
        item.download = nil
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = item(for: download) else { return }
        if item.state == .running { item.state = .failed(error.localizedDescription) }
        item.progressObservation = nil
        item.download = nil
    }
}
