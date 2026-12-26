package app.privacybrowser.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.privacybrowser.browser.TabManager

/** Covers a private tab after the app was left, when "Lock private tabs" is on. */
@Composable
fun PrivateLockScreen(manager: TabManager) {
    val unlock = {
        manager.host?.authenticate("Unlock your private tabs") { ok -> if (ok) manager.unlockPrivateTabs() }
            ?: manager.unlockPrivateTabs()
    }
    LaunchedEffect(Unit) { unlock() }
    Surface(Modifier.fillMaxSize()) {
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Icon(Icons.Filled.Lock, contentDescription = null, tint = PrivatePurple, modifier = Modifier.size(48.dp))
            Text("Private tabs are locked", style = MaterialTheme.typography.titleMedium)
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Button(onClick = { unlock() }, colors = ButtonDefaults.buttonColors(containerColor = PrivatePurple)) {
                    Text("Unlock")
                }
                OutlinedButton(onClick = {
                    manager.tabs.lastOrNull()?.let(manager::select) ?: manager.newTab()
                }) { Text("Normal tabs") }
            }
        }
    }
}
