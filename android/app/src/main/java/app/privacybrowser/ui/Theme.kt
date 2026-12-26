package app.privacybrowser.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

val BrandGreen = Color(0xFF0B7A62)
val PrivatePurple = Color(0xFF7A4FC0)

private val Light = lightColorScheme(
    primary = BrandGreen,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE3F4EF),
    onPrimaryContainer = Color(0xFF00382C),
    surface = Color.White,
    surfaceContainer = Color(0xFFF4F7F6),
    surfaceContainerHigh = Color(0xFFE6ECEA),
)

private val Dark = darkColorScheme(
    primary = Color(0xFF7FE0C4),
    onPrimary = Color(0xFF00382C),
    primaryContainer = Color(0xFF00513F),
    onPrimaryContainer = Color(0xFFA6F4DC),
)

@Composable
fun OneBrowserTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, content = content)
}
