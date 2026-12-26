package app.privacybrowser

import app.privacybrowser.blocking.FilterEngine
import app.privacybrowser.blocking.PopupPolicy
import app.privacybrowser.blocking.PopupPolicy.Decision
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class PopupPolicyTest {
    private fun decide(
        host: String,
        listed: Boolean = false,
        popupsBlocked: Boolean = true,
        onLink: Boolean = false,
        userGesture: Boolean = true,
    ) = PopupPolicy.decide(host, "shop.example", listed, popupsBlocked, onLink, userGesture)

    @Test fun signInWindowsOpenFromAButton() {
        PopupPolicy.signInHosts.forEach { assertEquals(it, Decision.Allow, decide(it)) }
        assertEquals(Decision.Allow, decide("Accounts.Google.com"))
    }

    @Test fun signInWindowsNeedATap() {
        PopupPolicy.signInHosts.forEach { assertEquals(it, Decision.Offer, decide(it, userGesture = false)) }
    }

    @Test fun onlyTheExactHostCounts() {
        listOf(
            "google.com", "evil.accounts.google.com", "accounts.google.com.evil.example", "xaccounts.google.com",
            "gist.github.com", "facebook.com", "ads.x.com", "paypal.com", "stripe.com",
        ).forEach { assertEquals(it, Decision.Offer, decide(it)) }
    }

    @Test fun listedHostsAreAlwaysStopped() {
        assertEquals(Decision.Block, decide("accounts.google.com", listed = true))
        assertEquals(Decision.Block, decide("ads.example", listed = true, onLink = true))
        assertEquals(Decision.Block, decide("ads.example", listed = true, popupsBlocked = false))
    }

    @Test fun otherWindows() {
        assertEquals("pop-under", Decision.Offer, decide("casino.example"))
        assertEquals("link", Decision.Allow, decide("casino.example", onLink = true))
        assertEquals("same site", Decision.Allow, decide("login.shop.example"))
        assertEquals("allowed on this site", Decision.Allow, decide("casino.example", popupsBlocked = false))
    }

    /** The lists that ship with the app must not stop the windows this lets through. */
    @Test fun bundledListsLeaveSignInAlone() {
        val engine = FilterEngine().apply { File("src/main/assets/filters.txt").useLines { load(it) } }
        PopupPolicy.signInHosts.forEach {
            assertFalse(it, engine.shouldBlockPopup("https://$it/login?client_id=1", it, "https://shop.example/", "shop.example", true))
        }
        assertTrue(engine.shouldBlockPopup("https://doubleclick.net/x", "doubleclick.net", "https://shop.example/", "shop.example", true))
    }
}
