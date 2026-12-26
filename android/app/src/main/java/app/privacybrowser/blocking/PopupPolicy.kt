package app.privacybrowser.blocking

/**
 * Decides what happens to the first page of a window that a site opens.
 * PopupPolicy.swift has the same rules and the same list.
 */
object PopupPolicy {
    enum class Decision {
        Allow,
        /** An ad: stopped without a word. */
        Block,
        /** Looks like a pop-under: stopped, and offered in case it was wanted. */
        Offer,
    }

    /**
     * Sign-in and payment pages that sites open from a button, not a link.
     * Only these exact hosts, so nothing else on the same domain gets by.
     */
    val signInHosts = setOf(
        "accounts.google.com",
        "appleid.apple.com",
        "login.microsoftonline.com",
        "login.live.com",
        "www.facebook.com",
        "m.facebook.com",
        "github.com",
        "www.paypal.com",
        "api.twitter.com",
        "x.com",
        "checkout.stripe.com",
    )

    fun isSignInHost(host: String): Boolean = host.lowercase() in signInHosts

    /**
     * @param listed the address is on the ad lists
     * @param popupsBlocked pop-ups are blocked on the opener's site
     * @param onLink the person tapped a link
     * @param userGesture the person tapped something
     */
    fun decide(
        host: String,
        openerHost: String,
        listed: Boolean,
        popupsBlocked: Boolean,
        onLink: Boolean,
        userGesture: Boolean,
    ): Decision = when {
        listed -> Decision.Block
        !popupsBlocked || onLink || Site.base(host) == Site.base(openerHost) -> Decision.Allow
        userGesture && isSignInHost(host) -> Decision.Allow
        else -> Decision.Offer
    }
}
