package app.privacybrowser.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.CreateNewFolder
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Public
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.TabManager
import app.privacybrowser.network.CountryProfile
import app.privacybrowser.network.GroupColour
import app.privacybrowser.network.TabGroup

private sealed interface TabFilter {
    data object All : TabFilter
    data object Private : TabFilter
    data class Group(val id: String) : TabFilter
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun TabsScreen(manager: TabManager, onDone: () -> Unit) {
    val profiles = manager.network.profiles
    var filter by remember { mutableStateOf<TabFilter>(if (manager.selected?.isPrivate == true) TabFilter.Private else TabFilter.All) }
    var showNewTab by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<TabGroup?>(null) }
    var creating by remember { mutableStateOf(false) }
    var confirmCloseAll by remember { mutableStateOf(false) }
    BackHandler(onBack = onDone)

    val visible: List<BrowserTab> = when (val f = filter) {
        TabFilter.All -> manager.tabs + manager.privateTabs
        TabFilter.Private -> manager.privateTabs.toList()
        is TabFilter.Group -> manager.tabs.filter { it.groupId == f.id }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Tabs") },
                actions = {
                    if (manager.groupsSupported) {
                        TextButton(onClick = { creating = true }) {
                            Icon(Icons.Filled.Add, contentDescription = null)
                            Text("Group")
                        }
                    }
                    TextButton(onClick = { confirmCloseAll = true }, enabled = visible.isNotEmpty()) { Text("Close all") }
                    TextButton(onClick = onDone) { Text("Done") }
                },
            )
        },
        floatingActionButton = {
            ExtendedFloatingActionButton(
                onClick = { showNewTab = true },
                icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                text = { Text("New tab") },
                containerColor = if (filter == TabFilter.Private) PrivatePurple else MaterialTheme.colorScheme.primary,
                contentColor = Color.White,
                modifier = Modifier.testTag("newTabButton"),
            )
        },
    ) { padding ->
        LazyVerticalGrid(
            columns = GridCells.Adaptive(minSize = 160.dp),
            contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 0.dp, bottom = 96.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(padding).fillMaxSize(),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Row(
                    Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FilterChip(filter == TabFilter.All, { filter = TabFilter.All },
                        label = { Text("All · ${manager.tabs.size + manager.privateTabs.size}") })
                    profiles.groups.forEach { group ->
                        FilterChip(filter == TabFilter.Group(group.id), { filter = TabFilter.Group(group.id) },
                            label = { Text(group.name) },
                            leadingIcon = { Dot(Color(group.colour.argb)) })
                    }
                    FilterChip(filter == TabFilter.Private, { filter = TabFilter.Private },
                        label = { Text("Private · ${manager.privateTabs.size}") },
                        modifier = Modifier.testTag("privateChip"))
                }
            }
            if (visible.isEmpty()) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Text(
                        if (filter == TabFilter.Private) "No private tabs. Each one shares nothing with any other tab." else "No tabs",
                        textAlign = TextAlign.Center,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(top = 60.dp),
                    )
                }
            }
            fun section(header: (@Composable () -> Unit)?, list: List<BrowserTab>) {
                if (header != null) item(span = { GridItemSpan(maxLineSpan) }) { header() }
                items(list, key = { it.id }) { tab ->
                    TabCard(
                        manager = manager,
                        tab = tab,
                        selected = tab.id == manager.selectedId,
                        onSelect = {
                            manager.select(tab)
                            onDone()
                        },
                        onClose = { manager.close(tab) },
                    )
                }
            }
            if (filter == TabFilter.All) {
                val loose = manager.tabs.filter { it.groupId == null }
                if (loose.isNotEmpty()) section(null, loose)
            }
            profiles.groups.forEach { group ->
                if (filter == TabFilter.All || filter == TabFilter.Group(group.id)) {
                    val list = manager.tabsIn(group)
                    val profile = profiles.profileFor(group)
                    section({
                        GroupHeader(
                            title = group.name,
                            subtitle = "${profile.flag} ${profile.name} · ${list.size} tabs",
                            colour = Color(group.colour.argb),
                            onNewTab = {
                                manager.newTab(groupId = group.id)
                                onDone()
                            },
                            onEdit = { editing = group },
                        )
                    }, list)
                }
            }
            if ((filter == TabFilter.All || filter == TabFilter.Private) && manager.privateTabs.isNotEmpty()) {
                section({
                    GroupHeader(
                        title = "Private",
                        subtitle = if (manager.privateTabsIsolated) {
                            "Each tab sealed off · ${manager.privateTabs.size} tabs"
                        } else {
                            "Update Android System WebView to keep their cookies apart"
                        },
                        colour = PrivatePurple,
                    )
                }, manager.privateTabs.toList())
            }
        }
    }

    if (showNewTab) {
        NewTabSheet(
            manager = manager,
            onNewGroup = { showNewTab = false; creating = true },
            onDismiss = { showNewTab = false },
            onOpened = { showNewTab = false; onDone() },
        )
    }
    if (creating) {
        GroupEditorDialog(manager, existing = null, onDismiss = { creating = false }, onCreated = onDone)
    }
    editing?.let { group ->
        GroupEditorDialog(manager, existing = group, onDismiss = { editing = null }, onCreated = {})
    }
    if (confirmCloseAll) {
        AlertDialog(
            onDismissRequest = { confirmCloseAll = false },
            title = { Text("Close ${visible.size} tabs?") },
            confirmButton = {
                TextButton(onClick = {
                    visible.forEach(manager::close)
                    confirmCloseAll = false
                }) { Text("Close") }
            },
            dismissButton = { TextButton(onClick = { confirmCloseAll = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Dot(colour: Color) {
    Box(Modifier.size(10.dp).clip(CircleShape).background(colour))
}

@Composable
private fun GroupHeader(
    title: String,
    subtitle: String,
    colour: Color,
    onNewTab: (() -> Unit)? = null,
    onEdit: (() -> Unit)? = null,
) {
    Row(
        Modifier.fillMaxWidth().padding(top = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(width = 4.dp, height = 36.dp).clip(RoundedCornerShape(2.dp)).background(colour))
        Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        onNewTab?.let {
            IconButton(onClick = it) { Icon(Icons.Filled.Add, contentDescription = "New tab in $title") }
        }
        onEdit?.let {
            IconButton(onClick = it) { Icon(Icons.Filled.Edit, contentDescription = "Edit $title") }
        }
    }
}

/** The new tab menu: a tab, a tab in a group, a new group, or a private tab through a chosen country. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NewTabSheet(manager: TabManager, onNewGroup: () -> Unit, onDismiss: () -> Unit, onOpened: () -> Unit) {
    val profiles = manager.network.profiles
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            ListItem(
                headlineContent = { Text("New tab") },
                supportingContent = { Text("Main browser data · ${profiles.defaultProfile.name}") },
                leadingContent = { Icon(Icons.Filled.Add, contentDescription = null) },
                modifier = Modifier.clickable { manager.newTab(); onOpened() }.testTag("newTabRow"),
            )
            profiles.groups.forEach { group ->
                val p = profiles.profileFor(group)
                ListItem(
                    headlineContent = { Text("New tab in ${group.name}") },
                    supportingContent = { Text("Shares the group's logins · ${p.flag} ${p.name}") },
                    leadingContent = { Dot(Color(group.colour.argb)) },
                    modifier = Modifier.clickable { manager.newTab(groupId = group.id); onOpened() },
                )
            }
            if (manager.groupsSupported) {
                ListItem(
                    headlineContent = { Text("New group…") },
                    supportingContent = { Text("Pick a name, colour and country") },
                    leadingContent = { Icon(Icons.Filled.CreateNewFolder, contentDescription = null) },
                    modifier = Modifier.clickable(onClick = onNewGroup),
                )
            }
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            Text(
                "New private tab",
                style = MaterialTheme.typography.titleSmall,
                modifier = Modifier.padding(horizontal = 16.dp),
            )
            Text(
                "Shares nothing with any other tab. Each private tab gets its own empty cookie jar, " +
                    "even next to another private tab. Closing it deletes everything it saw.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
            Row(
                Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                val choices = if (manager.network.perTabProfiles) profiles.profiles else listOf(profiles.defaultProfile)
                choices.forEach { p ->
                    AssistChip(
                        onClick = {
                            manager.newTab(isPrivate = true, countryId = p.id)
                            onOpened()
                        },
                        label = { Text("${p.flag} ${p.name}") },
                        leadingIcon = { Icon(Icons.Filled.VisibilityOff, contentDescription = null, tint = PrivatePurple) },
                        modifier = Modifier.testTag("newPrivateTab-${p.id}"),
                    )
                }
            }
            ListItem(
                headlineContent = { Text("Always open new tabs as private") },
                trailingContent = {
                    Switch(
                        checked = manager.settings.alwaysPrivate,
                        onCheckedChange = { manager.settings.alwaysPrivate = it },
                        modifier = Modifier.testTag("alwaysPrivate"),
                    )
                },
            )
        }
    }
}

/** Makes a group, or edits or deletes one. */
@Composable
fun GroupEditorDialog(manager: TabManager, existing: TabGroup?, onDismiss: () -> Unit, onCreated: () -> Unit) {
    val profiles = manager.network.profiles
    var name by remember { mutableStateOf(existing?.name.orEmpty()) }
    var colour by remember { mutableStateOf(existing?.colour ?: GroupColour.Teal) }
    var profileId by remember { mutableStateOf(existing?.profileId) }
    var choosingTor by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (existing == null) "New group" else "Edit group") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("Name") },
                    placeholder = { Text("UK Streaming") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth().testTag("groupName"),
                )
                Text("Colour", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 12.dp, bottom = 6.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    GroupColour.entries.forEach { option ->
                        Box(
                            Modifier
                                .size(30.dp)
                                .clip(CircleShape)
                                .background(Color(option.argb))
                                .border(if (colour == option) 3.dp else 0.dp, MaterialTheme.colorScheme.onSurface, CircleShape)
                                .clickable { colour = option }
                                .semantics { contentDescription = option.name },
                        )
                    }
                }
                Text("Country", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 12.dp))
                val d = profiles.defaultProfile
                CountryRow("Default (${d.flag} ${d.name})", profileId == null) { profileId = null }
                profiles.choices(profileId).forEach { p -> CountryRow("${p.flag} ${p.name}", profileId == p.id) { profileId = p.id } }
                TextButton(onClick = { choosingTor = true }, modifier = Modifier.testTag("chooseTorCountry")) { Text("Choose a Tor country…") }
                if (CountryProfile.torCountry(profileId) != null) {
                    Text(
                        "If Tor has no exit in this country, pages don't open. They never use another country or your own address.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text(
                    "Tabs in this group share cookies, logins and site data with each other only. Other groups, " +
                        "ungrouped tabs and private tabs can't see them. New tabs opened from a tab in this group join the group.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 8.dp),
                )
                if (existing != null) {
                    TextButton(onClick = { confirmDelete = true }) {
                        Text("Delete group and its logins", color = MaterialTheme.colorScheme.error)
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                if (existing == null) {
                    manager.createGroup(name, colour, profileId)
                    onCreated()
                } else {
                    manager.updateGroup(existing.copy(name = name.trim().ifEmpty { existing.name }, colour = colour, profileId = profileId))
                }
                onDismiss()
            }, modifier = Modifier.testTag("saveGroup")) { Text(if (existing == null) "Create" else "Save") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
    if (choosingTor) {
        TorCountryDialog(profiles, profileId, onPick = { profileId = it }, onDismiss = { choosingTor = false })
    }
    if (confirmDelete && existing != null) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text("Delete ${existing.name}?") },
            text = { Text("Its tabs close and its cookies and logins are deleted.") },
            confirmButton = {
                TextButton(onClick = {
                    manager.deleteGroup(existing)
                    confirmDelete = false
                    onDismiss()
                }) { Text("Delete", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun CountryRow(label: String, selected: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected = selected, onClick = onClick)
        Text(label)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun TabCard(manager: TabManager, tab: BrowserTab, selected: Boolean, onSelect: () -> Unit, onClose: () -> Unit) {
    val group = manager.network.profiles.group(tab.groupId)
    val accent = when {
        tab.isPrivate -> PrivatePurple
        group != null -> Color(group.colour.argb)
        else -> MaterialTheme.colorScheme.primary
    }
    // Locked private tabs show neither their name nor a picture of their page.
    val locked = tab.isPrivate && manager.privateLocked
    val title = if (locked) "Private tab" else tab.displayTitle
    var menu by remember { mutableStateOf(false) }
    Box {
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            if (!tab.isPrivate && manager.groupsSupported) {
                if (group != null) {
                    DropdownMenuItem(text = { Text("Move out of ${group.name}") }, onClick = { menu = false; manager.move(tab, null) })
                }
                manager.network.profiles.groups.filter { it.id != tab.groupId }.forEach { g ->
                    DropdownMenuItem(text = { Text("Move to ${g.name}") }, onClick = { menu = false; manager.move(tab, g) })
                }
            }
            DropdownMenuItem(text = { Text("Close tab") }, onClick = { menu = false; onClose() })
        }
    Card(
        modifier = Modifier.combinedClickable(onClick = onSelect, onLongClick = { menu = true }),
        shape = RoundedCornerShape(16.dp),
        border = if (selected) BorderStroke(3.dp, accent) else BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(start = 12.dp, top = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Surface(shape = CircleShape, color = accent, modifier = Modifier.size(22.dp)) {
                Box(contentAlignment = Alignment.Center) {
                    Text(
                        title.take(1).uppercase(),
                        color = Color.White,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
            Text(
                title,
                modifier = Modifier.weight(1f).padding(horizontal = 8.dp),
                style = MaterialTheme.typography.labelLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            IconButton(onClick = onClose) {
                Icon(Icons.Filled.Close, contentDescription = "Close ${title}")
            }
        }
        Box(
            Modifier.fillMaxWidth().height(180.dp),
            contentAlignment = Alignment.Center,
        ) {
            val preview = tab.preview.takeUnless { locked }
            if (preview != null) {
                Image(
                    bitmap = preview,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    alignment = Alignment.TopCenter,
                    modifier = Modifier.fillMaxSize(),
                )
            } else {
                Icon(
                    if (tab.isPrivate) Icons.Filled.VisibilityOff else Icons.Filled.Public,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(40.dp),
                )
            }
        }
    }
    }
}
