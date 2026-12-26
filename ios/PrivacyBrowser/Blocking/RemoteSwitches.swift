import Foundation

/// Switches that turn a fragile feature off for everyone without a new
/// release, for when a site change makes it break pages. They arrive in the
/// `switches` part of the signed onebrowser-lists manifest, which the app
/// already reads (see ListUpdater), so they add no request, no account and no
/// identifier. A switch that isn't listed is on; a switch only ever turns a
/// feature off, never on against the person's own setting.
enum RemoteSwitches {
    static let cookieBanners = "cookieBanners"
    static let fingerprint = "fingerprint"
    /// Video ads on every site (video-ads.js).
    static let videoAds = "videoAds"
    /// Only the script for YouTube's own player (youtube.js).
    static let youTube = "youtube"
    static let phishingWarnings = "phishingWarnings"

    private static let key = "remoteSwitches"

    static func isOn(_ name: String, defaults: UserDefaults = .standard) -> Bool {
        off(defaults: defaults)[name] ?? true
    }

    /// The switches that are off, as name to false.
    static func off(defaults: UserDefaults = .standard) -> [String: Bool] {
        defaults.dictionary(forKey: key) as? [String: Bool] ?? [:]
    }

    /// Replaces the stored switches with the manifest's (nil clears them all to on).
    static func save(_ switches: [String: Bool]?, defaults: UserDefaults = .standard) {
        let off = (switches ?? [:]).filter { !$0.value }
        if off.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(off, forKey: key) }
    }
}
