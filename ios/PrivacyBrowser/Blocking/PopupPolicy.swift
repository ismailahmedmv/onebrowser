import Foundation

/// What happens to a window a page opens: shown, stopped, or stopped with an
/// offer to open it. Keep the rules and `signInHosts` in step with
/// PopupPolicy.kt in the Android app.
enum PopupPolicy {
    enum Decision: Equatable {
        case open
        /// An ad: stopped without a word.
        case block
        /// Probably a pop-under: stopped, with a banner in case it was wanted.
        case offer
    }

    /// Sign-in and payment windows, which sites open from a button and talk
    /// to through `window.opener`. Exact host names, never their subdomains.
    static let signInHosts: Set<String> = [
        "accounts.google.com", "appleid.apple.com",
        "login.microsoftonline.com", "login.live.com",
        "www.facebook.com", "m.facebook.com",
        "github.com", "www.paypal.com",
        "api.twitter.com", "x.com",
        "checkout.stripe.com",
    ]

    /// - Parameters:
    ///   - target: the host the window goes to.
    ///   - openerHost: the site of the page that opened it, if known.
    ///   - tappedLink: the person tapped a link to open it.
    ///   - popupsBlocked: "Block Pop-ups" is on for the opener's site.
    ///   - isListed: the target is on the ad lists.
    static func decide(target: String, openerHost: String?, tappedLink: Bool, popupsBlocked: Bool, isListed: Bool) -> Decision {
        if isListed { return .block }
        if signInHosts.contains(target.lowercased()) { return .open }
        // Another site, without a tap on a link: how pop-unders work.
        if popupsBlocked, !tappedLink, let openerHost, Site.base(of: target) != Site.base(of: openerHost) { return .offer }
        return .open
    }
}
