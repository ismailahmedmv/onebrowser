package app.privacybrowser

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Start-up, the main screens and back navigation. Needs an emulator or a phone. */
@RunWith(AndroidJUnit4::class)
class BrowserUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test fun startsOnTheStartPage() {
        compose.onNodeWithText("One Browser").assertIsDisplayed()
        compose.onNodeWithText("Search or type a web address").assertIsDisplayed()
        compose.onNodeWithContentDescription("Menu and settings").performClick()
        compose.onNodeWithContentDescription("Back").assertIsNotEnabled()
        compose.onNodeWithContentDescription("Forward").assertIsNotEnabled()
    }

    @Test fun settingsOpensAndBackReturns() {
        compose.onNodeWithContentDescription("Menu and settings").performClick()
        compose.onNodeWithText("Settings").performClick()
        compose.onNodeWithText("Shields and privacy").assertIsDisplayed()
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithText("One Browser").assertIsDisplayed()
    }

    @Test fun newPrivateTabFromTheMenu() {
        compose.onNodeWithContentDescription("Menu and settings").performClick()
        compose.onNodeWithText("New private tab").performClick()
        compose.onNodeWithText("Search privately or type a web address").assertIsDisplayed()
    }
}
