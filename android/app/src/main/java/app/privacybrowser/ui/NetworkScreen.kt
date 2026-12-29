package app.privacybrowser.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import app.privacybrowser.browser.TabManager
import app.privacybrowser.network.BridgeMode
import app.privacybrowser.network.CountryProfile
import app.privacybrowser.network.CountryProfiles
import app.privacybrowser.network.DnsMode
import app.privacybrowser.network.NetworkEngine
import app.privacybrowser.network.ProfileKind
import app.privacybrowser.network.TorManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

private sealed interface NetPage {
    data object Main : NetPage
    data class Edit(val profile: CountryProfile, val isNew: Boolean) : NetPage
    data object Accounts : NetPage
    data object Tor : NetPage
    data object Dns : NetPage
}

/** Settings for country profiles, accounts, Tor and private DNS. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NetworkScreen(manager: TabManager, onBack: () -> Unit) {
    var page by remember { mutableStateOf<NetPage>(NetPage.Main) }
    val back = { if (page == NetPage.Main) onBack() else page = NetPage.Main }
    BackHandler(onBack = back)
    val title = when (val p = page) {
        NetPage.Main -> "Country profiles"
        is NetPage.Edit -> if (p.isNew) "Add ${p.profile.kind.displayName}" else p.profile.name
        NetPage.Accounts -> "Import an account"
        NetPage.Tor -> "Tor"
        NetPage.Dns -> "Private DNS"
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(title) },
                navigationIcon = {
                    IconButton(onClick = back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
                },
            )
        },
    ) { padding ->
        Column(Modifier.padding(padding).verticalScroll(rememberScrollState())) {
            when (val p = page) {
                NetPage.Main -> MainPage(manager, onOpen = { page = it })
                is NetPage.Edit -> EditPage(manager, p.profile, p.isNew, onDone = { page = NetPage.Main })
                NetPage.Accounts -> AccountsPage(manager, onDone = { page = NetPage.Main })
                NetPage.Tor -> TorPage(manager)
                NetPage.Dns -> DnsPage(manager)
            }
        }
    }
}

@Composable
private fun MainPage(manager: TabManager, onOpen: (NetPage) -> Unit) {
    val network = manager.network
    val profiles = network.profiles
    var choosingDefault by remember { mutableStateOf(false) }
    var choosingKind by remember { mutableStateOf(false) }
    var pasting by remember { mutableStateOf(false) }
    var addingRule by remember { mutableStateOf(false) }

    StatusLine(manager)
    ListItem(
        headlineContent = { Text("Default for new tabs") },
        supportingContent = { Text("${profiles.defaultProfile.flag} ${profiles.defaultProfile.name}") },
        modifier = Modifier.clickable { choosingDefault = true }.testTag("defaultProfile"),
    )
    if (!network.perTabProfiles) {
        Hint("This phone's WebView can't give each tab its own country, so every tab uses the default.")
    }

    Section("Your servers and proxies")
    if (profiles.customProfiles.isEmpty()) {
        Hint("Add your own proxy or server to browse from its country. One Browser never provides servers.")
    }
    profiles.customProfiles.forEach { profile ->
        ListItem(
            headlineContent = { Text("${profile.flag} ${profile.name}") },
            supportingContent = { Text(profile.subtitle) },
            modifier = Modifier.clickable { onOpen(NetPage.Edit(profile, isNew = false)) },
        )
    }
    Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedButton(onClick = { pasting = true }, modifier = Modifier.testTag("addFromLink")) { Text("Paste link") }
        OutlinedButton(onClick = { choosingKind = true }) { Text("Add server") }
        OutlinedButton(onClick = { onOpen(NetPage.Accounts) }) { Text("Account") }
    }

    Section("Network")
    ListItem(
        headlineContent = { Text("Tor") },
        supportingContent = { Text(torSummary(network.tor.state, profiles.torEnabled)) },
        modifier = Modifier.clickable { onOpen(NetPage.Tor) },
    )
    ListItem(
        headlineContent = { Text("Private DNS") },
        supportingContent = {
            Text(
                when {
                    profiles.dnsMode == DnsMode.System -> "Off, uses your network's DNS"
                    profiles.doh(network.engine.dnsPresets) == null -> "Not set up yet, uses your network's DNS"
                    profiles.dnsMode == DnsMode.Custom -> profiles.dnsCustomUrl
                    else -> network.engine.dnsPresets.firstOrNull { it.id == profiles.dnsPresetId }?.name ?: "On"
                },
            )
        },
        modifier = Modifier.clickable { onOpen(NetPage.Dns) },
    )

    Section("Sites that always use a profile")
    profiles.rules.forEach { rule ->
        val target = profiles.profile(rule.profileId)
        ListItem(
            headlineContent = { Text(rule.site) },
            supportingContent = { Text(target?.let { "${it.flag} ${it.name}" } ?: "Missing profile") },
            trailingContent = {
                IconButton(onClick = {
                    profiles.setRule(rule.site, null)
                    manager.applyNetworkChange()
                }) { Icon(Icons.Filled.Delete, contentDescription = "Remove rule for ${rule.site}") }
            },
        )
    }
    if (profiles.rules.any { profiles.profile(it.profileId)?.usesProxy == true }) {
        if (manager.network.perTabProfiles) {
            Hint("Everything a page of these sites loads goes the same way. The site opens with that profile's own cookies, so you may have to sign in to it again.")
        }
        Hint("While a site here uses a server or Tor, video calls and the camera are off in every tab, to help hide your real address from that site.")
    }
    TextButton(onClick = { addingRule = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Add site rule") }

    if (profiles.desktopSites.isNotEmpty()) {
        Section("Sites shown as on a computer")
        profiles.desktopSites.forEach { site ->
            ListItem(
                headlineContent = { Text(site) },
                trailingContent = {
                    IconButton(onClick = { profiles.setDesktop(false, site) }) {
                        Icon(Icons.Filled.Delete, contentDescription = "Stop desktop site for $site")
                    }
                },
            )
        }
    }

    if (choosingDefault) {
        CountryPickerDialog(
            manager = manager,
            selectedId = profiles.defaultProfileId,
            includeFollowDefault = false,
            onPick = {
                profiles.defaultProfileId = it ?: CountryProfile.DIRECT_ID
                manager.applyNetworkChange()
            },
            onDismiss = { choosingDefault = false },
        )
    }
    if (choosingKind) {
        AlertDialog(
            onDismissRequest = { choosingKind = false },
            title = { Text("Add a server") },
            text = {
                Column {
                    ProfileKind.addable.forEach { kind ->
                        ListItem(
                            headlineContent = { Text(kind.displayName) },
                            modifier = Modifier.clickable {
                                choosingKind = false
                                onOpen(NetPage.Edit(CountryProfile.new(kind, port = kind.defaultPort), isNew = true))
                            },
                        )
                    }
                }
            },
            confirmButton = { TextButton(onClick = { choosingKind = false }) { Text("Cancel") } },
        )
    }
    if (pasting) PasteLinkDialog(onDismiss = { pasting = false }, onParsed = { onOpen(NetPage.Edit(it, isNew = true)) })
    if (addingRule) AddRuleDialog(manager, onDismiss = { addingRule = false })
}

@Composable
private fun StatusLine(manager: TabManager) {
    val text = when (val s = manager.network.engine.state) {
        NetworkEngine.State.Stopped -> "Starting the network…"
        is NetworkEngine.State.Running -> null
        is NetworkEngine.State.Failed -> "Pages won't load: ${s.message}"
    } ?: if (!manager.network.engine.proxySupported) {
        "This phone's WebView is too old for country profiles. Update Android System WebView."
    } else {
        null
    }
    text?.let {
        Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp))
    }
}

@Composable
private fun PasteLinkDialog(onDismiss: () -> Unit, onParsed: (CountryProfile) -> Unit) {
    var link by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Paste a link") },
        text = {
            Column {
                Text("vless://, socks5://, http://, https://, ssh://, or host:port:user:password")
                OutlinedTextField(
                    value = link,
                    onValueChange = { link = it; error = null },
                    modifier = Modifier.fillMaxWidth().testTag("linkField"),
                    isError = error != null,
                    supportingText = error?.let { { Text(it) } },
                )
            }
        },
        confirmButton = {
            TextButton(onClick = {
                runCatching { NetworkEngine.parseLink(link.trim()) }
                    .onSuccess { onDismiss(); onParsed(it) }
                    .onFailure { error = it.message ?: "That link isn't one One Browser can read." }
            }) { Text("Next") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun AddRuleDialog(manager: TabManager, onDismiss: () -> Unit) {
    var site by remember { mutableStateOf("") }
    var picking by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Always use a profile for a site") },
        text = {
            OutlinedTextField(
                value = site,
                onValueChange = { site = it },
                label = { Text("Site, like bbc.co.uk") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
            )
        },
        confirmButton = { TextButton(onClick = { if (site.isNotBlank()) picking = true }) { Text("Choose profile") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
    if (picking) {
        CountryPickerDialog(
            manager = manager,
            selectedId = null,
            includeFollowDefault = false,
            onPick = { id ->
                manager.network.profiles.setRule(site, id ?: CountryProfile.DIRECT_ID)
                manager.applyNetworkChange()
                onDismiss()
            },
            onDismiss = { picking = false },
        )
    }
}

/** Picks a country profile. With [includeFollowDefault], null means "use the default". */
@Composable
fun CountryPickerDialog(
    manager: TabManager,
    selectedId: String?,
    onPick: (String?) -> Unit,
    onDismiss: () -> Unit,
    includeFollowDefault: Boolean = true,
) {
    val profiles = manager.network.profiles
    var choosingTor by remember { mutableStateOf(false) }
    if (choosingTor) {
        TorCountryDialog(profiles, selectedId, onPick = { onPick(it); onDismiss() }, onDismiss = { choosingTor = false })
        return
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Browse from") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (includeFollowDefault) {
                    val d = profiles.defaultProfile
                    PickRow("Default (${d.flag} ${d.name})", selectedId == null) { onPick(null); onDismiss() }
                }
                profiles.choices(selectedId).forEach { p ->
                    PickRow("${p.flag} ${p.name}", selectedId == p.id) { onPick(p.id); onDismiss() }
                }
                // Only for one tab: the default and site rules use the setting for all of Tor.
                if (includeFollowDefault && manager.network.perTabProfiles) {
                    TextButton(onClick = { choosingTor = true }, modifier = Modifier.testTag("chooseTorCountry")) { Text("Choose a Tor country…") }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } },
    )
}

/** The countries Tor can leave from. [onPick] gets the profile's id, such as "tor-de". */
@Composable
fun TorCountryDialog(profiles: CountryProfiles, selectedId: String?, onPick: (String) -> Unit, onDismiss: () -> Unit) {
    var search by remember { mutableStateOf("") }
    val json = profiles.torCountriesJson
    val all = remember(json) { profiles.torCountries }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Tor country") },
        text = {
            Column {
                OutlinedTextField(
                    value = search,
                    onValueChange = { search = it },
                    label = { Text("Search") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                LazyColumn(Modifier.weight(1f, fill = false)) {
                    items(all.filter { it.name.contains(search.trim(), ignoreCase = true) }, key = { it.code }) { country ->
                        val id = CountryProfile.tor(country.code).id
                        ListItem(
                            headlineContent = { Text("${CountryProfile.flag(country.code)} ${country.name}") },
                            supportingContent = country.detail?.let { { Text(it) } },
                            leadingContent = { RadioButton(selected = selectedId == id, onClick = null) },
                            modifier = Modifier.clickable { onPick(id); onDismiss() }.testTag("torCountry-${country.code}"),
                        )
                    }
                }
                Text(
                    if (all.any { it.exits != null }) {
                        "Countries where Tor has exits now. Choosing one turns Tor on if it's off."
                    } else {
                        "Tor hasn't connected yet, so some of these may have no exit. Choosing a country turns Tor on if it's off."
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 8.dp),
                )
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } },
    )
}

@Composable
private fun PickRow(label: String, selected: Boolean, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(label) },
        leadingContent = { RadioButton(selected = selected, onClick = null) },
        modifier = Modifier.clickable(onClick = onClick),
    )
}

// region Edit a profile

@Composable
private fun EditPage(manager: TabManager, original: CountryProfile, isNew: Boolean, onDone: () -> Unit) {
    val scope = rememberCoroutineScope()
    var json by remember(original) { mutableStateOf(JSONObject(original.json.toString())) }
    var testResult by remember { mutableStateOf<NetworkEngine.TestResult?>(null) }
    var testing by remember { mutableStateOf(false) }
    val kind = ProfileKind.fromKey(json.optString("kind"))
    fun edit(block: JSONObject.() -> Unit) { json = JSONObject(json.toString()).apply(block) }
    Field("Name", json.optString("name")) { v -> edit { put("name", v) } }
    Field("Country code (like GB)", json.optString("country")) { v ->
        edit { put("country", v.uppercase().filter { it in 'A'..'Z' }.take(2)) }
    }
    Field("Server address", json.optString("host"), keyboard = KeyboardType.Uri) { v -> edit { put("host", v.trim()) } }
    Field("Port", json.optInt("port").takeIf { it > 0 }?.toString().orEmpty(), keyboard = KeyboardType.Number) { v ->
        edit { put("port", v.filter(Char::isDigit).take(5).toIntOrNull() ?: 0) }
    }
    if (kind != ProfileKind.Vless) {
        Field("User name", json.optString("username")) { v -> edit { put("username", v) } }
        Field("Password", json.optString("password"), secret = true) { v -> edit { put("password", v) } }
    }
    if (kind == ProfileKind.Ssh) {
        Field("Private key (optional)", json.optString("sshPrivateKey"), singleLine = false) { v -> edit { put("sshPrivateKey", v) } }
        Field("Key passphrase", json.optString("sshKeyPassphrase"), secret = true) { v -> edit { put("sshKeyPassphrase", v) } }
        json.optString("sshHostKey").ifBlank { null }?.let { Hint("Trusted server key: $it") }
    }
    if (kind == ProfileKind.Https) {
        Field("Certificate name (optional)", json.optString("sni")) { v -> edit { put("sni", v.trim()) } }
    }
    if (kind == ProfileKind.Vless) {
        val v = json.optJSONObject("vless") ?: JSONObject()
        fun vedit(key: String, value: String) = edit { put("vless", JSONObject(v.toString()).put(key, value.trim())) }
        Field("UUID", v.optString("uuid")) { vedit("uuid", it) }
        Field("Security (reality, tls or none)", v.optString("security")) { vedit("security", it) }
        Field("SNI", v.optString("sni")) { vedit("sni", it) }
        Field("Reality public key", v.optString("pbk")) { vedit("pbk", it) }
        Field("Short ID", v.optString("sid")) { vedit("sid", it) }
        Field("Flow", v.optString("flow")) { vedit("flow", it) }
        Field("Fingerprint", v.optString("fp")) { vedit("fp", it) }
        Field("Transport (tcp, ws, grpc, xhttp)", v.optString("type")) { vedit("type", it) }
    }
    Field("Sites that skip this profile (comma separated)", joinBypass(json)) { v ->
        edit { put("bypass", org.json.JSONArray(v.split(',').map(String::trim).filter(String::isNotEmpty))) }
    }

    val profile = CountryProfile(json)
    val problem = when {
        profile.host == null -> "Enter the server address."
        profile.port == null -> "Enter the port."
        kind == ProfileKind.Vless && json.optJSONObject("vless")?.optString("uuid").isNullOrBlank() -> "Enter the UUID."
        // The engine refuses all settings if one profile is incomplete (netcore/config.go).
        kind == ProfileKind.Vless && json.optJSONObject("vless")?.optString("security") == "reality" &&
            json.optJSONObject("vless")?.optString("pbk").isNullOrBlank() -> "Enter the Reality public key."
        kind == ProfileKind.Ssh && json.optString("username").isBlank() -> "Enter the user name."
        kind == ProfileKind.Ssh && json.optString("password").isEmpty() && json.optString("sshPrivateKey").isBlank() ->
            "Enter a password or a private key."
        (profile.port ?: 0) > 65535 -> "The port can't be higher than 65535."
        else -> null
    }
    problem?.let { Hint(it) }

    Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(
            enabled = problem == null,
            onClick = {
                manager.network.profiles.save(profile)
                manager.applyNetworkChange()
                onDone()
            },
            modifier = Modifier.testTag("saveProfile"),
        ) { Text("Save") }
        OutlinedButton(
            enabled = problem == null && !testing,
            onClick = {
                // Save first, since the engine tests what it is running.
                manager.network.profiles.save(profile)
                manager.applyNetworkChange()
                testing = true
                scope.launch {
                    testResult = withContext(Dispatchers.IO) { manager.network.engine.test(profile.id) }
                    testing = false
                }
            },
        ) { Text(if (testing) "Testing…" else "Test") }
    }
    testResult?.let { r ->
        if (r.ok) {
            Hint("Works: ${r.ip ?: "connected"}${r.country?.let { " in ${CountryProfile.flag(it)} $it" } ?: ""}, ${r.latencyMs} ms")
            if (json.optString("country").isBlank() && r.country != null) {
                TextButton(onClick = { edit { put("country", r.country) } }, modifier = Modifier.padding(horizontal = 8.dp)) {
                    Text("Use ${CountryProfile.flag(r.country)} ${r.country} as this profile's country")
                }
            }
        } else if (r.sshHostKey != null) {
            Hint("This server's key is ${r.sshHostKey}. Check it matches your server before trusting it.")
            TextButton(onClick = {
                edit { put("sshHostKey", r.sshHostKey) }
                testResult = null
            }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Trust this key") }
        } else {
            Text(r.error ?: "It didn't connect.", color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(horizontal = 16.dp))
        }
    }
    if (!isNew) {
        HorizontalDivider(Modifier.padding(vertical = 8.dp))
        TextButton(
            onClick = {
                manager.network.profiles.delete(original.id)
                manager.applyNetworkChange()
                onDone()
            },
            modifier = Modifier.padding(horizontal = 8.dp),
        ) { Text("Delete profile", color = MaterialTheme.colorScheme.error) }
    }
}

private fun joinBypass(json: JSONObject): String {
    val a = json.optJSONArray("bypass") ?: return ""
    return (0 until a.length()).joinToString(", ") { a.getString(it) }
}

@Composable
private fun Field(
    label: String,
    value: String,
    secret: Boolean = false,
    singleLine: Boolean = true,
    keyboard: KeyboardType = KeyboardType.Text,
    onChange: (String) -> Unit,
) {
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        label = { Text(label) },
        singleLine = singleLine,
        visualTransformation = if (secret) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
        keyboardOptions = KeyboardOptions(keyboardType = if (secret) KeyboardType.Password else keyboard),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
    )
}

// endregion

// region Accounts

private enum class Provider(val label: String) { Webshare("Webshare"), NordSocks("NordVPN (SOCKS5)"), NordHttps("NordVPN (HTTPS)"), Pia("Private Internet Access") }

@Composable
private fun AccountsPage(manager: TabManager, onDone: () -> Unit) {
    val scope = rememberCoroutineScope()
    var provider by remember { mutableStateOf(Provider.Webshare) }
    var key by remember { mutableStateOf("") }
    var user by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var country by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    Hint("Use an account you already pay for. One Browser lists its servers as profiles; nothing is bought here.")
    Provider.entries.forEach { p -> PickRow(p.label, provider == p) { provider = p; error = null } }
    when (provider) {
        Provider.Webshare -> Field("API key", key, secret = true) { key = it }
        else -> {
            Hint(
                when (provider) {
                    Provider.Pia -> "Your PIA user name and password."
                    else -> "Your NordVPN service credentials (Nord Account > NordVPN > Manual setup), not your email."
                },
            )
            Field("User name", user) { user = it }
            Field("Password", password, secret = true) { password = it }
            if (provider == Provider.NordHttps) Field("Country code (like GB)", country) { country = it.uppercase().take(2) }
        }
    }
    Button(
        enabled = !busy,
        onClick = {
            busy = true
            error = null
            val account = when (provider) {
                Provider.Webshare -> NetworkEngine.Account.Webshare(key.trim())
                Provider.NordSocks -> NetworkEngine.Account.NordSocks(user.trim(), password)
                Provider.NordHttps -> NetworkEngine.Account.NordHttps(user.trim(), password, country)
                Provider.Pia -> NetworkEngine.Account.Pia(user.trim(), password)
            }
            scope.launch {
                val result = withContext(Dispatchers.IO) { runCatching { NetworkEngine.importAccount(account) } }
                busy = false
                result.onSuccess { found ->
                    if (found.isEmpty()) {
                        error = "The account has no servers."
                    } else {
                        manager.network.profiles.add(found)
                        manager.applyNetworkChange()
                        onDone()
                    }
                }.onFailure { error = it.message ?: "Couldn't sign in." }
            }
        },
        modifier = Modifier.padding(16.dp),
    ) { Text(if (busy) "Importing…" else "Import servers") }
    error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(horizontal = 16.dp)) }
}

// endregion

// region Tor and DNS

private fun torSummary(state: TorManager.State, enabled: Boolean): String = when {
    !enabled -> "Off"
    state is TorManager.State.Ready -> "Connected"
    state is TorManager.State.Starting -> "Connecting, ${state.progress}%"
    state is TorManager.State.Failed -> "Problem: ${state.message}"
    else -> "Off"
}

@Composable
private fun TorPage(manager: TabManager) {
    val network = manager.network
    val profiles = network.profiles
    val scope = rememberCoroutineScope()
    var exit by remember { mutableStateOf(profiles.torExitCountry) }
    var bridges by remember { mutableStateOf(profiles.customBridges) }

    ListItem(
        headlineContent = { Text("Use Tor") },
        supportingContent = { Text(torSummary(network.tor.state, profiles.torEnabled)) },
        trailingContent = {
            Switch(checked = profiles.torEnabled, onCheckedChange = {
                profiles.torEnabled = it
                manager.applyNetworkChange()
            })
        },
    )
    Hint("Tor is a profile like any other: pick it for a tab or make it the default.")
    Hint("Tor is a trademark of The Tor Project (torproject.org). One Browser is not endorsed or sponsored by, or affiliated with, the Tor Project.")
    network.tor.problem?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(horizontal = 16.dp)) }

    Section("Exit country")
    Field("Country code, or empty for any", exit) { exit = it.uppercase().filter { c -> c in 'A'..'Z' }.take(2) }
    TextButton(onClick = {
        profiles.torExitCountry = exit
        manager.applyNetworkChange()
    }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Apply") }

    Section("Bridges")
    Hint("Bridges help where Tor is blocked.")
    BridgeMode.entries.forEach { mode ->
        PickRow(mode.displayName, profiles.bridgeMode == mode) {
            profiles.bridgeMode = mode
            manager.applyNetworkChange()
        }
    }
    if (profiles.bridgeMode == BridgeMode.Custom) {
        Field("Bridge lines, one per line", bridges, singleLine = false) { bridges = it }
        TextButton(onClick = {
            profiles.customBridges = bridges
            manager.applyNetworkChange()
        }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Save bridges") }
    } else if (profiles.bridgeMode != BridgeMode.None) {
        TextButton(onClick = {
            scope.launch {
                if (withContext(Dispatchers.IO) { network.refreshBridges() }) manager.applyNetworkChange()
            }
        }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Get newer bridges") }
    }

    if (profiles.torEnabled) {
        HorizontalDivider(Modifier.padding(vertical = 8.dp))
        TextButton(onClick = { network.tor.newIdentity() }, modifier = Modifier.padding(horizontal = 8.dp)) {
            Text("New Tor address")
        }
    }
}

@Composable
private fun DnsPage(manager: TabManager) {
    val network = manager.network
    val profiles = network.profiles
    var custom by remember { mutableStateOf(profiles.dnsCustomUrl) }
    var nextId by remember { mutableStateOf(profiles.nextDnsId) }
    fun choose(mode: DnsMode, preset: String? = null) {
        profiles.dnsMode = mode
        preset?.let { profiles.dnsPresetId = it }
        manager.applyNetworkChange()
    }

    Hint("Private DNS looks up sites over an encrypted connection. Server and Tor profiles look up sites on their side.")
    if (profiles.dnsMode != DnsMode.System && profiles.doh(network.engine.dnsPresets) == null) {
        Text(
            "Private DNS isn't on yet: enter and save " +
                (if (profiles.dnsMode == DnsMode.Custom) "an address that starts with https://" else "your configuration ID") + " below.",
            color = MaterialTheme.colorScheme.error,
            modifier = Modifier.padding(horizontal = 16.dp),
        )
    }
    PickRow("Off (your network's DNS)", profiles.dnsMode == DnsMode.System) { choose(DnsMode.System) }
    network.engine.dnsPresets.forEach { preset ->
        ListItem(
            headlineContent = { Text(preset.name) },
            supportingContent = { Text(preset.detail) },
            leadingContent = {
                RadioButton(selected = profiles.dnsMode == DnsMode.Preset && profiles.dnsPresetId == preset.id, onClick = null)
            },
            modifier = Modifier.clickable { choose(DnsMode.Preset, preset.id) },
        )
        if (preset.needsId && profiles.dnsMode == DnsMode.Preset && profiles.dnsPresetId == preset.id) {
            Field("NextDNS configuration ID", nextId) { nextId = it.filter(Char::isLetterOrDigit) }
            TextButton(onClick = {
                profiles.nextDnsId = nextId
                manager.applyNetworkChange()
            }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Save") }
        }
    }
    PickRow("Custom DNS over HTTPS", profiles.dnsMode == DnsMode.Custom) { choose(DnsMode.Custom) }
    if (profiles.dnsMode == DnsMode.Custom) {
        Field("https://…/dns-query", custom, keyboard = KeyboardType.Uri) { custom = it.trim() }
        TextButton(onClick = {
            profiles.dnsCustomUrl = custom
            manager.applyNetworkChange()
        }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Save") }
    }
}

// endregion

@Composable
private fun Section(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.labelLarge,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 4.dp),
    )
}

@Composable
private fun Hint(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
    )
}
