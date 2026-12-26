package app.privacybrowser.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import app.privacybrowser.BuildConfig
import app.privacybrowser.browser.TabManager
import app.privacybrowser.settings.CrashReporting
import app.privacybrowser.settings.SearchEngine

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(manager: TabManager, onBack: () -> Unit, onOpenNetwork: () -> Unit = {}) {
    val settings = manager.settings
    val context = LocalContext.current
    var chooseEngine by remember { mutableStateOf(false) }
    var confirmClear by remember { mutableStateOf(false) }
    var about by remember { mutableStateOf<String?>(null) }
    when (about) {
        "privacy" -> return PrivacyPolicyScreen(onBack = { about = null })
        "licenses" -> return LicensesScreen(onBack = { about = null })
    }
    BackHandler(onBack = onBack)

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Shields and privacy") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { padding ->
        Column(
            Modifier
                .padding(padding)
                .verticalScroll(rememberScrollState()),
        ) {
            SectionTitle("Search")
            ListItem(
                headlineContent = { Text("Search engine") },
                supportingContent = { Text(settings.searchEngine.displayName) },
                modifier = Modifier.clickable { chooseEngine = true },
            )

            SectionTitle("Blocking")
            SwitchRow("Block trackers and ads", settings.blockTrackers) { settings.blockTrackers = it }
            SwitchRow("Block pop-ups", settings.blockPopups) {
                settings.blockPopups = it
                manager.applyPopupSetting()
            }
            SwitchRow("Clean tracking links", settings.cleanTrackingLinks) { settings.cleanTrackingLinks = it }
            SwitchRow("HTTPS only", settings.httpsOnly) { settings.httpsOnly = it }
            Text(
                if (manager.blocker.domainCount > 0) {
                    "${manager.blocker.domainCount} ad and tracker domains on the list."
                } else {
                    "Loading the blocklist…"
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )

            SectionTitle("Protection")
            SwitchRow("Reject cookie pop-ups", settings.rejectCookieBanners) {
                settings.rejectCookieBanners = it
                manager.applyPageScriptSettings()
            }
            SwitchRow("Fingerprint protection", settings.fingerprintProtection) {
                settings.fingerprintProtection = it
                manager.applyPageScriptSettings()
            }
            SwitchRow("Block video ads", settings.blockVideoAds, "Removes ads from video players on websites") {
                settings.blockVideoAds = it
                manager.applyPageScriptSettings()
            }
            SwitchRow("Warn about dangerous sites", settings.warnDangerousSites) { settings.warnDangerousSites = it }

            SectionTitle("Tabs and data")
            SwitchRow("Reopen tabs at launch", settings.restoreTabs) { settings.restoreTabs = it }
            SwitchRow("Clear when leaving the app", settings.clearOnExit) { settings.clearOnExit = it }
            SwitchRow("Lock private tabs", settings.lockPrivateTabs) { settings.lockPrivateTabs = it }
            Text(
                "Clear when leaving closes every tab and deletes cookies, site data and history each time you leave. " +
                    "Lock private tabs asks for your fingerprint, face or screen lock to see private tabs after you leave.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )

            if (settings.shieldsDownSites.isNotEmpty()) {
                SectionTitle("Shields off")
                settings.shieldsDownSites.forEach { site ->
                    ListItem(
                        headlineContent = { Text(site) },
                        trailingContent = {
                            IconButton(onClick = { settings.setShields(true, site, isPrivate = false) }) {
                                Icon(Icons.Filled.Delete, contentDescription = "Turn Shields back on for $site")
                            }
                        },
                    )
                }
            }

            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            ListItem(
                headlineContent = { Text("Clear browsing data", color = MaterialTheme.colorScheme.error) },
                supportingContent = { Text("Cookies, cache and site data from normal tabs") },
                modifier = Modifier.clickable { confirmClear = true },
            )

            if (CrashReporting.isAvailable) {
                SectionTitle("Help fix bugs")
                SwitchRow("Send crash reports", settings.sendCrashReports) {
                    settings.sendCrashReports = it
                    CrashReporting.apply(context, it)
                }
                Text(
                    "When One Browser crashes, sends the developer what went wrong in the app's code, the app version " +
                        "and your device model. Never the sites you visit, what you type, your servers or your IP address.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                )
            }

            SectionTitle("Network")
            val network = manager.network
            ListItem(
                headlineContent = { Text("Country profiles, Tor and private DNS") },
                supportingContent = {
                    val p = network.profiles.defaultProfile
                    Text("Default: ${p.flag} ${p.name}")
                },
                modifier = Modifier.clickable(onClick = onOpenNetwork),
            )

            SectionTitle("About")
            ListItem(
                headlineContent = { Text("Version") },
                supportingContent = { Text("${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})") },
            )
            ListItem(
                headlineContent = { Text("Privacy policy") },
                modifier = Modifier.clickable { about = "privacy" },
            )
            ListItem(
                headlineContent = { Text("Open-source licenses") },
                modifier = Modifier.clickable { about = "licenses" },
            )
        }
    }

    if (chooseEngine) {
        AlertDialog(
            onDismissRequest = { chooseEngine = false },
            title = { Text("Search engine") },
            text = {
                Column {
                    SearchEngine.entries.forEach { engine ->
                        ListItem(
                            headlineContent = { Text(engine.displayName) },
                            leadingContent = {
                                RadioButton(selected = engine == settings.searchEngine, onClick = null)
                            },
                            modifier = Modifier.clickable {
                                settings.searchEngine = engine
                                chooseEngine = false
                            },
                        )
                    }
                }
            },
            confirmButton = { TextButton(onClick = { chooseEngine = false }) { Text("Close") } },
        )
    }
    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text("Clear browsing data?") },
            text = { Text("You'll be signed out of websites.") },
            confirmButton = {
                TextButton(onClick = {
                    manager.clearBrowsingData()
                    confirmClear = false
                }) { Text("Clear") }
            },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.labelLarge,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 4.dp),
    )
}

@Composable
private fun SwitchRow(label: String, checked: Boolean, summary: String? = null, onChange: (Boolean) -> Unit) {
    ListItem(
        headlineContent = { Text(label) },
        supportingContent = summary?.let { { Text(it) } },
        trailingContent = { Switch(checked = checked, onCheckedChange = onChange) },
        modifier = Modifier.clickable { onChange(!checked) },
    )
}
