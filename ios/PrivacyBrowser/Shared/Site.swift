import Foundation

/// Small helpers for hosts and sites.
enum Site {
    /// Lowercased host without a leading "www.".
    static func normalized(_ host: String) -> String {
        let lower = host.lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }

    /// A rough registrable domain ("news.bbc.co.uk" -> "bbc.co.uk").
    /// Good enough to tell first-party from third-party requests.
    static func base(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let secondLevel = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go"]
        let n = labels.count
        if labels[n - 1].count == 2, secondLevel.contains(labels[n - 2]) {
            return labels[(n - 3)...].joined(separator: ".")
        }
        return labels[(n - 2)...].joined(separator: ".")
    }

    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".localhost") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || parts[0] == 127
            || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1]))
    }
}

/// Turns what the user typed into a web address or a search.
enum AddressParser {
    static func url(from input: String, engine: SearchEngine) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", url.host() != nil {
            return url
        }
        if !text.contains(" "), looksLikeHost(text), let url = URL(string: "https://" + text), url.host() != nil {
            return url
        }
        return engine.searchURL(for: text)
    }

    static func looksLikeHost(_ text: String) -> Bool {
        let hostAndPort = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        let host = hostAndPort.split(separator: ":").first.map(String.init) ?? hostAndPort
        if host.lowercased() == "localhost" { return true }
        // Keep empty labels, so "a..com" or ".com" isn't taken for a host (matches Android).
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 4, labels.allSatisfy({ Int($0) != nil }) { return true }
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isLetter }) else { return false }
        return labels.allSatisfy { !$0.isEmpty }
    }
}

/// HTTPS Only: gives http addresses their https version, and notices a site
/// that keeps sending the browser back to http.
struct HTTPSUpgrade {
    /// Hosts tried over https in the load that's going on.
    private var hosts: Set<String> = []
    private var last: (url: URL, at: Date)?

    /// The secure address to open instead, or nil if the site just sent the
    /// browser back from it: by a redirect, or from the page it opened.
    mutating func secure(_ url: URL, now: Date = .now) -> URL? {
        guard let host = url.host()?.lowercased(), !hosts.contains(host) else { return nil }
        if let last, last.url == url, now.timeIntervalSince(last.at) < 10 { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        if components.port == 80 { components.port = nil }
        guard let secure = components.url else { return nil }
        hosts.insert(host)
        last = (url, now)
        return secure
    }

    /// True if this host is being tried over https now.
    func isTrying(_ host: String) -> Bool { hosts.contains(host.lowercased()) }

    /// A page opened, so the load is over.
    mutating func opened() { hosts = [] }
}

/// Removes tracking parameters such as utm_source and fbclid from links.
enum LinkCleaner {
    private static let names: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid",
        "twclid", "ttclid", "li_fat_id", "igshid", "mc_cid", "mc_eid", "_hsenc", "_hsmi",
        "mkt_tok", "vero_id", "vero_conv", "oly_anon_id", "oly_enc_id", "wickedid",
        "rb_clickid", "s_cid", "_openstat", "srsltid",
    ]
    private static let prefixes = ["utm_"]

    static func isTracking(_ name: String) -> Bool {
        let lower = name.lowercased()
        return names.contains(lower) || prefixes.contains { lower.hasPrefix($0) }
    }

    /// The cleaned address, or nil when there was nothing to remove.
    static func clean(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.percentEncodedQueryItems, !items.isEmpty else { return nil }
        let kept = items.filter { !isTracking($0.name) }
        guard kept.count != items.count else { return nil }
        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return components.url
    }
}
