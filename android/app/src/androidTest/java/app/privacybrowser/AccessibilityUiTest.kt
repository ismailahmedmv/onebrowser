package app.privacybrowser

import androidx.compose.ui.test.junit4.accessibility.enableAccessibilityChecks
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.tryPerformAccessibilityChecks
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Google's Accessibility Test Framework (the checks behind Accessibility
 * Scanner) on the main screens: labels, touch-target size, contrast.
 * Run for every major release by tools/release/check.sh; needs an emulator
 * or a phone. Any failure names the element and the problem.
 */
@RunWith(AndroidJUnit4::class)
class AccessibilityUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Before fun enableChecks() {
        compose.enableAccessibilityChecks()
    }

    @Test fun startPage() {
        compose.onNodeWithText("One Browser").assertExists()
        compose.onRoot().tryPerformAccessibilityChecks()
    }

    @Test fun menuAndSettings() {
        compose.onNodeWithContentDescription("Menu and settings").performClick()
        compose.onRoot().tryPerformAccessibilityChecks()
        compose.onNodeWithText("Settings").performClick()
        compose.onNodeWithText("Shields and privacy").assertExists()
        compose.onRoot().tryPerformAccessibilityChecks()
    }

    @Test fun privateTab() {
        compose.onNodeWithContentDescription("Menu and settings").performClick()
        compose.onNodeWithText("New private tab").performClick()
        compose.onRoot().tryPerformAccessibilityChecks()
    }
}
