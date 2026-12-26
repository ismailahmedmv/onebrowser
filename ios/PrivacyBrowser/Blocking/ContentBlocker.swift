import Foundation
import Observation
import WebKit

/// Loads the EasyList and EasyPrivacy rules (made by
/// tools/build_blocklists.py), compiles them into WebKit content rule lists
/// once (WebKit keeps the compiled copies on disk) and answers whether a host
/// is on the list, for the per-page count and for pop-ups.
///
/// The files are one set, described by rules-manifest.json: the downloaded
/// set (ListUpdater) is used when all of it is there and matches, and the set
/// in the app otherwise, never a mix of the two.
///
/// The rules are split into several lists: WebKit allows 150,000 rules in a
/// list, and a list that fails to compile then only loses its own rules.
/// Network lists block requests; cosmetic lists hide ad boxes on the page.
/// One blocker serves every window.
@MainActor
@Observable
final class ContentBlocker {
    enum Status: Equatable {
        case loading
        case ready(domains: Int)
        case failed(String)
    }

    struct ListInfo: Decodable, Sendable {
        let name: String
        let rules: Int
        /// First 16 digits of the SHA-256 of the list's file.
        let sha: String
    }

    private(set) var status: Status = .loading
    /// Compiled lists, in the order they're added to a web view.
    @ObservationIgnored private(set) var ruleLists: [WKContentRuleList] = []
    /// Goes up when `ruleLists` changes, so open tabs know to take the new ones.
    @ObservationIgnored private(set) var generation = 0
    /// Whether the lists in use were downloaded, rather than those in the app.
    @ObservationIgnored private(set) var usesDownloadedLists = false
    /// Lists that didn't compile, by name, for tests and Settings.
    @ObservationIgnored private(set) var failedLists: [String] = []
    @ObservationIgnored private var domains: Set<String> = []
    @ObservationIgnored private var popupDomains: Set<String> = []

    @ObservationIgnored private var loading: Task<Void, Never>?

    private nonisolated static let prefix = "onebrowser-"

    /// Loads the newest complete set of lists. Loads run one after another,
    /// so an older one can't replace a newer one. The lists in use stay in
    /// place until the new ones are ready.
    func load(from lists: ListUpdater? = nil) async {
        let previous = loading
        let task = Task {
            _ = await previous?.value
            await self.loadNow(from: lists)
        }
        loading = task
        await task.value
    }

    @ObservationIgnored private var giveUpWaiting: ContinuousClock.Instant?

    /// Waits until the first lists are ready, so the pages that come back at
    /// launch open without their ads. At most 3 seconds, for all pages
    /// together: compiling new lists can take longer than that.
    func waitForLists(atMost limit: Duration = .seconds(3)) async {
        let end = giveUpWaiting ?? (ContinuousClock.now + limit)
        giveUpWaiting = end
        while status == .loading, ContinuousClock.now < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func loadNow(from lists: ListUpdater?) async {
        guard let store = WKContentRuleListStore.default() else {
            status = .failed("WebKit's rule list store isn't available.")
            return
        }
        if let lists, let files = lists.downloadedBlocklist(), let set = await Self.read(files) {
            let compiled = await Self.compileAll(set, in: store)
            if compiled.failed.isEmpty {
                await use(set, compiled, downloaded: true, in: store)
                return
            }
        }
        guard let set = await Self.read({ Bundle.main.url(forResource: $0, withExtension: $1) }) else {
            if ruleLists.isEmpty { status = .failed("The blocklist is missing from the app.") }
            return
        }
        // Here a list that fails only loses its own rules.
        let compiled = await Self.compileAll(set, in: store)
        guard !compiled.lists.isEmpty else {
            if ruleLists.isEmpty { status = .failed("The blocklist didn't compile.") }
            return
        }
        await use(set, compiled, downloaded: false, in: store)
    }

    private func use(_ set: ListSet, _ compiled: Compiled, downloaded: Bool, in store: WKContentRuleListStore) async {
        domains = set.domains
        popupDomains = set.popups
        ruleLists = compiled.lists
        failedLists = compiled.failed
        usesDownloadedLists = downloaded
        generation += 1
        status = .ready(domains: domains.count)
        await Self.removeOldLists(keeping: Set(set.manifest.map(Self.identifier)), in: store)
    }

    /// True when the host or one of its parent domains is on the list.
    func isListed(_ host: String) -> Bool {
        Self.matches(host, in: domains)
    }

    /// True when a window a page opens to this address is an ad (a pop-up or pop-under).
    func isPopupListed(_ host: String) -> Bool {
        Self.matches(host, in: popupDomains) || Self.matches(host, in: domains)
    }

    private static func matches(_ host: String, in set: Set<String>) -> Bool {
        var candidate = Substring(host.lowercased())
        while true {
            if set.contains(String(candidate)) { return true }
            guard let dot = candidate.firstIndex(of: ".") else { return false }
            candidate = candidate[candidate.index(after: dot)...]
            if !candidate.contains(".") { return false }
        }
    }

    // MARK: - Reading a set of files

    /// Finds a file of a set by name and extension.
    typealias Files = @Sendable (_ name: String, _ ext: String) -> URL?

    struct ListSet: Sendable {
        let manifest: [ListInfo]
        let files: Files
        let domains: Set<String>
        let popups: Set<String>
    }

    /// Reads a set off the main thread (the domain sets hold about 100,000
    /// names), or nil if anything is missing or doesn't match its manifest.
    nonisolated static func read(_ files: @escaping Files) async -> ListSet? {
        await Task.detached(priority: .userInitiated) { () -> ListSet? in
            guard let manifestURL = files("rules-manifest", "json"),
                  let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode([ListInfo].self, from: data),
                  manifest.contains(where: { $0.name.hasPrefix("rules-network-") }),
                  manifest.allSatisfy({ rules(of: $0, files) != nil }) else { return nil }
            let domains = readSet(files("blocklist-domains", "txt"))
            let popups = readSet(files("popup-domains", "txt"))
            guard !domains.isEmpty, !popups.isEmpty else { return nil }
            return ListSet(manifest: manifest, files: files, domains: domains, popups: popups)
        }.value
    }

    /// A list's rules, or nil if the file isn't the one the manifest describes.
    private nonisolated static func rules(of info: ListInfo, _ files: Files) -> Data? {
        guard let url = files(info.name, "json"), let data = try? Data(contentsOf: url),
              !info.sha.isEmpty, ListUpdater.sha256(data).hasPrefix(info.sha) else { return nil }
        return data
    }

    private nonisolated static func readSet(_ url: URL?) -> Set<String> {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map(String.init))
    }

    // MARK: - WebKit store

    private struct Compiled {
        var lists: [WKContentRuleList] = []
        var failed: [String] = []
    }

    /// A new list gets a new identifier, so new rules compile again.
    private nonisolated static func identifier(_ info: ListInfo) -> String { "\(prefix)\(info.name)-\(info.sha)" }

    /// The set's compiled lists, compiling the ones WebKit doesn't have yet.
    private static func compileAll(_ set: ListSet, in store: WKContentRuleListStore) async -> Compiled {
        var compiled = Compiled()
        for info in set.manifest {
            let identifier = Self.identifier(info)
            if let existing = await Self.lookUp(identifier, in: store) {
                compiled.lists.append(existing)
                continue
            }
            // Checked again: an update may have replaced the file since.
            let files = set.files
            let json = await Task.detached(priority: .userInitiated) {
                Self.rules(of: info, files).map { String(decoding: $0, as: UTF8.self) }
            }.value
            guard let json, let list = try? await Self.compile(json, identifier: identifier, in: store) else {
                compiled.failed.append(info.name)
                continue
            }
            compiled.lists.append(list)
        }
        return compiled
    }

    private static func lookUp(_ identifier: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    private static func compile(_ json: String, identifier: String, in store: WKContentRuleListStore) async throws -> WKContentRuleList {
        try await withCheckedThrowingContinuation { continuation in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                if let list {
                    continuation.resume(returning: list)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.featureUnsupported))
                }
            }
        }
    }

    /// Removes compiled lists from older versions of the app, so they don't take up space.
    private static func removeOldLists(keeping keep: Set<String>, in store: WKContentRuleListStore) async {
        let identifiers: [String] = await withCheckedContinuation { continuation in
            store.getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0 ?? []) }
        }
        for identifier in identifiers where !keep.contains(identifier)
            && (identifier.hasPrefix(prefix) || identifier.hasPrefix("coral-blocklist-")) {
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
    }
}

/// Watches which resources a page asks for, from an isolated script world
/// the page can't see, so the shield can count blocked trackers. WebKit
/// doesn't report what a rule list blocked, so this count is close, not exact.
@MainActor
enum ResourceWatcher {
    static let messageName = "coralResources"

    static let script = WKUserScript(
        source: source,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true,
        in: .defaultClient
    )

    private static let source = """
    (() => {
      const seen = new Set();
      let queue = [];
      let timer = null;
      const flush = () => {
        timer = null;
        if (!queue.length) return;
        const hosts = queue;
        queue = [];
        window.webkit.messageHandlers.\(messageName).postMessage({ hosts });
      };
      const add = (value) => {
        if (!value || typeof value !== 'string') return;
        let url;
        try { url = new URL(value, document.baseURI); } catch (e) { return; }
        if (url.protocol !== 'http:' && url.protocol !== 'https:') return;
        const key = url.hostname + url.pathname;
        if (seen.has(key)) return;
        seen.add(key);
        queue.push(url.hostname);
        if (!timer) timer = setTimeout(flush, 400);
      };
      const scan = (el) => {
        if (!(el instanceof Element)) return;
        switch (el.tagName) {
          case 'SCRIPT': case 'IMG': case 'IFRAME': case 'SOURCE':
          case 'VIDEO': case 'AUDIO': case 'EMBED':
            add(el.getAttribute('src')); break;
          case 'OBJECT': add(el.getAttribute('data')); break;
          case 'LINK': {
            const rel = (el.getAttribute('rel') || '').toLowerCase();
            if (rel.includes('stylesheet') || rel.includes('preload') || rel.includes('prefetch')) add(el.getAttribute('href'));
            break;
          }
        }
      };
      const selector = 'script[src],img[src],iframe[src],link[href],source[src],video[src],audio[src],embed[src],object[data]';
      const scanTree = (node) => {
        scan(node);
        if (node.querySelectorAll) node.querySelectorAll(selector).forEach(scan);
      };
      new MutationObserver((mutations) => {
        for (const m of mutations) {
          if (m.type === 'attributes') scan(m.target);
          else m.addedNodes.forEach(scanTree);
        }
      }).observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'href', 'data'] });
      if (document.documentElement) scanTree(document.documentElement);
    })();
    """
}

/// WKUserContentController keeps its handlers alive, so this breaks the cycle.
@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
