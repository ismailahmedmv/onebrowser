package app.privacybrowser.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.unit.dp
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.TabManager
import app.privacybrowser.network.NetworkEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.Locale

/** What sites see from this tab: address and country, and whether WebRTC, DNS and storage are private. */
@Composable
fun ConnectionCheckDialog(manager: TabManager, tab: BrowserTab, onDismiss: () -> Unit) {
    val network = manager.network
    val profile = manager.routeOf(tab)
    var result by remember { mutableStateOf<NetworkEngine.TestResult?>(null) }
    var run by remember { mutableStateOf(0) }
    LaunchedEffect(run) {
        result = null
        result = withContext(Dispatchers.IO) { network.engine.test(profile.id) }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("What sites see") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("${profile.flag} ${profile.name}", style = MaterialTheme.typography.titleSmall)
                val r = result
                when {
                    r == null -> CircularProgressIndicator()
                    r.ok -> {
                        Text("Address: ${r.ip ?: "unknown"}")
                        Text("Country: ${r.country?.let { Locale("", it).displayCountry } ?: "unknown"}")
                    }
                    else -> Text(r.error ?: "The check didn't finish.", color = MaterialTheme.colorScheme.error)
                }
                Text("WebRTC: " + when {
                    !network.mayUseProxy(tab.countryId, tab.groupId, ruleId = tab.ruleId) -> "on (Direct)"
                    tab.scriptsOffForLeak -> "off (JavaScript is off in this tab)"
                    else -> "off in this tab"
                })
                Text("DNS: " + when {
                    network.profiles.doh(network.engine.dnsPresets) != null -> "private DNS"
                    profile.usesProxy -> "through the server"
                    else -> "your network's DNS"
                })
                Text("Cookies and storage: " + when {
                    tab.isPrivate -> "thrown away when the tab closes"
                    tab.groupId != null -> "kept for this group only"
                    tab.countryId != null || tab.ruleId != null -> "kept for this country only"
                    else -> "normal"
                })
                Text(
                    "The address check asks Cloudflare's trace page, through this tab's route.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
        dismissButton = { TextButton(onClick = { run++ }) { Text("Check again") } },
    )
}
