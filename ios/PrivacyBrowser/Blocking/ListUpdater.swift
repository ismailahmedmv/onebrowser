import CryptoKit
import Foundation
import Observation

/// Keeps the blocklists and the phishing list fresh. Once a day it reads
/// the small manifest from the public onebrowser-lists repo (rebuilt on the
/// Mac with tools/publish_lists.sh) and downloads only the files that
/// changed, and takes the remote switches from it (RemoteSwitches), through
/// the default country profile's route. The manifest counts only if one of
/// the keys in the app signed it and it isn't older than the last one. Files
/// are checked against the SHA-256 in it and replace the old ones together,
/// once all have arrived; until the first update, the lists bundled in the
/// app are used.
@MainActor
@Observable
final class ListUpdater {
    static let base = URL(string: "https://raw.githubusercontent.com/ismailahmedmv/onebrowser-lists/published/v1/")!
    static let interval: TimeInterval = 86_400
    /// After a check that failed.
    static let retryAfter: TimeInterval = 3_600

    private(set) var lastUpdate: Date?
    private(set) var lastError: String?
    /// Goes up after files change, so the blockers know to reload.
    private(set) var generation = 0

    @ObservationIgnored let folder: URL
    @ObservationIgnored private let defaults: UserDefaults
    /// Any of these may sign the manifest. With none, nothing is downloaded.
    @ObservationIgnored private let keys: [P256.Signing.PublicKey]
    @ObservationIgnored private var running = false
    @ObservationIgnored private var lastTry: Date?

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Lists", directoryHint: .isDirectory),
         defaults: UserDefaults = .standard, keys: [P256.Signing.PublicKey] = ListUpdater.bundledKeys()) {
        self.folder = folder
        self.defaults = defaults
        self.keys = keys
        if keys.isEmpty || defaults.object(forKey: Self.builtKey) == nil {
            // Anything here came without a signature, or there's no key to
            // trust: back to what's in the app.
            try? FileManager.default.removeItem(at: folder)
            RemoteSwitches.save(nil, defaults: defaults)
            defaults.removeObject(forKey: "listsUpdated")
        }
        lastUpdate = defaults.object(forKey: "listsUpdated") as? Date
    }

    /// When the newest manifest accepted so far was built.
    private static let builtKey = "listsBuilt"

    /// The keys in lists/list-keys.txt, which is in the app.
    nonisolated static func bundledKeys() -> [P256.Signing.PublicKey] {
        guard let url = Bundle.main.url(forResource: "list-keys", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return keys(in: text)
    }

    /// One base64 key per line. Comments and anything else that isn't a key are left out.
    nonisolated static func keys(in text: String) -> [P256.Signing.PublicKey] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            Data(base64Encoded: line.trimmingCharacters(in: .whitespaces))
                .flatMap { try? P256.Signing.PublicKey(derRepresentation: $0) }
        }
    }

    /// The JSON in a signed manifest: the first line is the signature, and
    /// every byte after it is what was signed. Nil if none of the keys signed it.
    nonisolated static func verified(_ file: Data, keys: [P256.Signing.PublicKey]) -> Data? {
        guard let lineEnd = file.firstIndex(of: UInt8(ascii: "\n")),
              let der = Data(base64Encoded: Data(file[..<lineEnd])),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: der) else { return nil }
        let json = Data(file[file.index(after: lineEnd)...])
        return keys.contains { $0.isValidSignature(signature, for: json) } ? json : nil
    }

    /// The downloaded copy of a list ("ios/rules-network-1.json",
    /// "common/phishing.bin"), or the one in the app if there's none yet.
    func url(for name: String) -> URL? {
        let local = folder.appending(path: name)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        let file = (name as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension
        return Bundle.main.url(forResource: (file as NSString).deletingPathExtension, withExtension: ext)
    }

    /// Where the downloaded blocklist's files are, or nil if there's no
    /// complete download. For ContentBlocker, which must not mix downloaded
    /// files with those in the app.
    func downloadedBlocklist() -> ContentBlocker.Files? {
        let folder = folder.appending(path: "ios", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: folder.appending(path: "rules-manifest.json").path) else { return nil }
        return { name, ext in
            let file = "\(name).\(ext)"
            // The names come from a downloaded file: nothing outside the folder.
            return Self.isSafe("ios/" + file) ? folder.appending(path: file) : nil
        }
    }

    /// Checks for new lists and switches if the last check was a day or more
    /// ago, and after a failed one not again within the hour.
    func updateIfDue(using session: @autoclosure () -> URLSession, now: Date = .now) async {
        // A time in the future (the clock was wrong) doesn't count.
        if let lastUpdate, (0..<Self.interval).contains(now.timeIntervalSince(lastUpdate)) { return }
        if let lastTry, (0..<Self.retryAfter).contains(now.timeIntervalSince(lastTry)) { return }
        lastTry = now
        await update(using: session())
    }

    func update(using session: URLSession) async {
        guard !running, !keys.isEmpty else { return }
        running = true
        defer { running = false }
        do {
            let (data, response) = try await session.data(from: Self.base.appending(path: "manifest.signed"))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.status }
            guard let json = Self.verified(data, keys: keys) else { throw UpdateError.signature }
            let manifest = try Manifest(json: json)
            guard manifest.format == 1 else { throw UpdateError.format }
            // An old one, signed too, could bring back a bad list or switch.
            let newest = defaults.object(forKey: Self.builtKey) as? Date ?? .distantPast
            guard let built = manifest.built, built >= newest else { throw UpdateError.old }
            defaults.set(built, forKey: Self.builtKey)
            RemoteSwitches.save(manifest.switches, defaults: defaults)
            // New files wait here until all have arrived, so a download that
            // stops halfway changes nothing (and carries on next time).
            let staging = folder.appending(path: "New", directoryHint: .isDirectory)
            var arrived: [String] = []
            for (name, entry) in manifest.files.sorted(by: { $0.key < $1.key })
            where name.hasPrefix("ios/") || name.hasPrefix("common/") {
                guard Self.isSafe(name) else { continue }
                let local = folder.appending(path: name)
                if await Self.matches(local, entry.sha256) { continue }
                let staged = staging.appending(path: name)
                if await Self.matches(staged, entry.sha256) {
                    arrived.append(name)
                    continue
                }
                let (file, fileResponse) = try await session.data(from: Self.base.appending(path: name))
                guard (fileResponse as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.status }
                guard Self.sha256(file) == entry.sha256 else { throw UpdateError.checksum(name) }
                try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.write(to: staged, options: .atomic)
                arrived.append(name)
            }
            if !arrived.isEmpty { try install(arrived, from: staging) }
            try? FileManager.default.removeItem(at: staging)
            lastUpdate = .now
            defaults.set(lastUpdate, forKey: "listsUpdated")
            lastError = nil
            if !arrived.isEmpty { generation += 1 }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Puts files that have all arrived in place. The rules manifest is taken
    /// away first and put back last: without it the downloaded blocklist
    /// doesn't count, so an app stopped in the middle uses the bundled one.
    func install(_ names: [String], from staging: URL) throws {
        let files = FileManager.default
        let manifestName = "ios/rules-manifest.json"
        let manifestURL = folder.appending(path: manifestName)
        var manifest = try? Data(contentsOf: manifestURL)
        if names.contains(manifestName) { manifest = try Data(contentsOf: staging.appending(path: manifestName)) }
        if names.contains(where: { $0.hasPrefix("ios/") }), files.fileExists(atPath: manifestURL.path) {
            try files.removeItem(at: manifestURL)
        }
        for name in names where name != manifestName {
            let local = folder.appending(path: name)
            try files.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: staging.appending(path: name)).write(to: local, options: .atomic)
        }
        if let manifest {
            try files.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manifest.write(to: manifestURL, options: .atomic)
        }
    }

    /// Whether the file is there with this SHA-256; read off the main thread.
    private nonisolated static func matches(_ url: URL, _ sha: String) async -> Bool {
        await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return false }
            return sha256(data) == sha
        }.value
    }

    struct Manifest: Decodable {
        struct Entry: Decodable { var sha256: String; var size: Int }
        var format: Int
        /// When it was made, as in "2027-01-04T05:00:00Z".
        var built: Date?
        var files: [String: Entry]
        /// Features turned off remotely (RemoteSwitches); missing means all on.
        var switches: [String: Bool]?

        init(json: Data) throws {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            self = try decoder.decode(Manifest.self, from: json)
        }
    }

    enum UpdateError: LocalizedError {
        case status, signature, format, old, checksum(String)
        var errorDescription: String? {
            switch self {
            case .status: "The list server didn't answer."
            case .signature: "The lists aren't signed by One Browser."
            case .old: "The lists are older than the ones from before."
            case .format: "The lists are in a newer format; update One Browser."
            case .checksum(let name): "\(name) arrived damaged."
            }
        }
    }

    nonisolated static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Only simple relative names, so a bad manifest can't write outside the folder.
    nonisolated static func isSafe(_ name: String) -> Bool {
        !name.contains("..") && !name.hasPrefix("/") && name.range(of: "^[a-z]+/[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }
}

/// Known phishing and malware hosts, as sorted 8-byte SHA-256 prefixes
/// (see onebrowser-lists/tools/build_phishing.py).
struct PhishingList: Sendable {
    private let hashes: [UInt64]

    init(data: Data?) {
        guard let data, data.count % 8 == 0 else { hashes = []; return }
        hashes = data.withUnsafeBytes { raw in
            (0..<(data.count / 8)).map { UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self)) }
        }
    }

    var count: Int { hashes.count }

    /// True if the host or any domain above it is on the list.
    func contains(host: String) -> Bool {
        guard !hashes.isEmpty else { return false }
        var name = host.lowercased()
        if name.hasPrefix("www.") { name.removeFirst(4) }
        var parts = name.split(separator: ".")
        while parts.count >= 2 {
            if Self.binarySearch(hashes, Self.hash(parts.joined(separator: "."))) { return true }
            parts.removeFirst()
        }
        return false
    }

    static func hash(_ host: String) -> UInt64 {
        let digest = Array(SHA256.hash(data: Data(host.utf8)))
        return digest[0..<8].reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func binarySearch(_ array: [UInt64], _ value: UInt64) -> Bool {
        var low = 0, high = array.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if array[mid] == value { return true }
            if array[mid] < value { low = mid + 1 } else { high = mid - 1 }
        }
        return false
    }
}
