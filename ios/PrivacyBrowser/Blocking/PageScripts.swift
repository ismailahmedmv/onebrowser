import WebKit

/// Scripts that run in pages for privacy: cookie pop-up rejection,
/// fingerprint protection and video ad removal. Their source is in
/// tools/pagescripts (copied into Resources/PageScripts by sync.sh).
@MainActor
enum PageScripts {
    /// Made fresh at each launch, so fingerprint answers change between sessions.
    private static let seed = UInt32.random(in: 1...UInt32.max)

    private static func source(_ name: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private static let cookieBanners: WKUserScript? = source("cookie-banners").map {
        // In a world the page can't see; clicking and styling still work there.
        WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    }

    private static let fingerprint: WKUserScript? = source("fingerprint").map {
        // Must be in the page's own world, before its scripts, to change what they see.
        WKUserScript(source: $0.replacingOccurrences(of: "__ONE_SEED__", with: String(seed)),
                     injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Ads in video players on any site, in frames too, where most players are.
    private static let videoAds: WKUserScript? = source("video-ads").map {
        WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// For YouTube's own player, also where other sites embed it, which needs
    /// its own way of skipping ads. The script does nothing on other sites.
    private static let youTube: WKUserScript? = source("youtube").map {
        WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// The scripts the settings ask for, for a site whose Shields are up,
    /// less any a remote switch has turned off.
    static func scripts(for settings: AppSettings) -> [WKUserScript] {
        var out: [WKUserScript] = []
        let on = { (name: String) in RemoteSwitches.isOn(name) }
        if settings.rejectCookieBanners, on(RemoteSwitches.cookieBanners), let s = cookieBanners { out.append(s) }
        if settings.fingerprintProtection, on(RemoteSwitches.fingerprint), let s = fingerprint { out.append(s) }
        if settings.blockVideoAds, on(RemoteSwitches.videoAds), let s = videoAds { out.append(s) }
        if settings.blockVideoAds, on(RemoteSwitches.youTube), let s = youTube { out.append(s) }
        return out
    }
}
