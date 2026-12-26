package app.privacybrowser.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.privacybrowser.blocking.Site
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.TabManager

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShieldsSheet(manager: TabManager, tab: BrowserTab, onDismiss: () -> Unit, onOpenSettings: () -> Unit) {
    val settings = manager.settings
    val host = tab.host
    var checking by remember { mutableStateOf(false) }
    if (checking) ConnectionCheckDialog(manager, tab) { checking = false }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState()) {
        Column(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 24.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(host?.let(Site::normalized) ?: "Shields", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            if (host != null) {
                Text(
                    "${tab.blockedCount} blocked here",
                    style = MaterialTheme.typography.headlineMedium,
                    color = MaterialTheme.colorScheme.primary,
                    fontWeight = FontWeight.Bold,
                )
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Shields for this site", style = MaterialTheme.typography.bodyLarge)
                        Text(
                            if (settings.blockTrackers) "Site broken? Turn Shields off and the page reloads." else "Blocking is off for all sites in Settings.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Switch(
                        checked = settings.blockTrackers && settings.shieldsUp(host, tab.isPrivate),
                        onCheckedChange = { manager.setShields(it, tab) },
                        enabled = settings.blockTrackers,
                    )
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Allow pop-ups on this site", style = MaterialTheme.typography.bodyLarge)
                        Text(
                            if (settings.blockPopups) "Ad pop-ups stay blocked while Shields are on." else "Pop-ups are allowed on all sites in Settings.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Switch(
                        checked = !settings.blockPopups || settings.popupsAllowed(host, tab.isPrivate),
                        onCheckedChange = { manager.setPopupsAllowed(it, tab) },
                        enabled = settings.blockPopups,
                    )
                }
                HorizontalDivider()
                Text(
                    if (tab.isSecure) "Connection is secure (HTTPS)." else "Connection is not secure.",
                    style = MaterialTheme.typography.bodyMedium,
                )
                if (tab.blockedHosts.isNotEmpty()) {
                    Text("Blocked on this page", style = MaterialTheme.typography.titleSmall)
                    tab.blockedHosts.entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key })
                        .take(30)
                        .forEach { (blockedHost, count) ->
                            Row {
                                Text(blockedHost, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                                Text("$count", style = MaterialTheme.typography.bodySmall)
                            }
                        }
                }
                TextButton(onClick = { checking = true }) { Text("Check what sites see") }
            } else {
                Text("Shields block ads and trackers on every site you open.")
            }
            Text(
                "${settings.totalBlocked} blocked since you installed One Browser",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = onOpenSettings) { Text("Blocking settings") }
                TextButton(onClick = onDismiss) { Text("Done") }
            }
        }
    }
}
