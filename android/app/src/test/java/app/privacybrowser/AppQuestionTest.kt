package app.privacybrowser

import app.privacybrowser.browser.AppQuestion
import org.junit.Assert.assertEquals
import org.junit.Test

class AppQuestionTest {
    @Test fun namesTheKindOfLink() {
        assertEquals("a phone link", AppQuestion.linkKind("TEL"))
        assertEquals("an email link", AppQuestion.linkKind("mailto"))
        assertEquals("a “tg:” link", AppQuestion.linkKind("tg"))
        assertEquals("a link", AppQuestion.linkKind(null))
    }

    /** The scheme comes from the page, so it can't be used to write a message of its own. */
    @Test fun showsOnlyARealScheme() {
        for (scheme in listOf("safe link, tap Open app", "a\nb", "", "1a", "x".repeat(40))) {
            assertEquals(scheme, "a link", AppQuestion.linkKind(scheme))
        }
    }
}
