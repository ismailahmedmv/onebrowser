package app.privacybrowser.ui

import android.content.ActivityNotFoundException
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.privacybrowser.blocking.Site
import app.privacybrowser.browser.DownloadEntry
import app.privacybrowser.browser.TabManager
import java.text.DateFormat
import java.util.Date

/** Bookmarks, history and downloads. Tapping an entry opens it in the current tab. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(manager: TabManager, onBack: () -> Unit, onOpen: (String) -> Unit) {
    var section by rememberSaveable { mutableIntStateOf(0) }
    var search by rememberSaveable { mutableStateOf("") }
    var confirmClear by remember { mutableStateOf(false) }
    val library = manager.library
    val context = LocalContext.current
    BackHandler(onBack = onBack)

    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text("Clear all history?") },
            confirmButton = { TextButton(onClick = { library.clearHistory(); confirmClear = false }) { Text("Clear") } },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Cancel") } },
        )
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Library") },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
                },
                actions = {
                    if (section == 1 && library.history.isNotEmpty()) {
                        TextButton(onClick = { confirmClear = true }) { Text("Clear history") }
                    }
                },
            )
        },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            TabRow(selectedTabIndex = section) {
                listOf("Bookmarks", "History", "Downloads").forEachIndexed { index, label ->
                    Tab(selected = section == index, onClick = { section = index }, text = { Text(label) })
                }
            }
            OutlinedTextField(
                value = search,
                onValueChange = { search = it },
                placeholder = { Text("Search") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth().padding(12.dp),
            )
            val q = search.trim().lowercase()
            fun matches(vararg parts: String) = q.isEmpty() || parts.any { it.lowercase().contains(q) }
            LazyColumn(Modifier.fillMaxSize()) {
                when (section) {
                    0 -> {
                        val items = library.bookmarks.filter { matches(it.title, it.url) }
                        if (items.isEmpty()) item { Empty("No bookmarks yet. Add a page from the menu.") }
                        items(items, key = { it.id }) { b ->
                            EntryRow(b.title, Site.normalized(android.net.Uri.parse(b.url).host ?: b.url),
                                onClick = { onOpen(b.url) }, onDelete = { library.removeBookmark(b.id) })
                        }
                    }
                    1 -> {
                        val items = library.history.filter { matches(it.title, it.url) }
                        if (items.isEmpty()) item { Empty("Pages you visit in normal tabs show here. Private tabs keep no history.") }
                        val format = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT)
                        items(items, key = { it.id }) { h ->
                            EntryRow(h.title.ifBlank { h.url }, format.format(Date(h.visited)),
                                onClick = { onOpen(h.url) }, onDelete = { library.removeHistory(h.id) })
                        }
                    }
                    else -> {
                        val items = manager.downloads.items.filter { matches(it.fileName) }
                        if (items.isEmpty()) item { Empty("Files you download show here and in your phone's Downloads.") }
                        items(items, key = { it.id }) { d ->
                            DownloadRow(d, onOpen = {
                                manager.downloads.openIntent(d)?.let {
                                    try { context.startActivity(it) } catch (_: ActivityNotFoundException) {}
                                }
                            }, onRemove = { manager.downloads.remove(d) })
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Empty(text: String) {
    Text(text, Modifier.padding(24.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun EntryRow(title: String, detail: String, onClick: () -> Unit, onDelete: () -> Unit) {
    ListItem(
        headlineContent = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = { Text(detail, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        trailingContent = {
            IconButton(onClick = onDelete) { Icon(Icons.Filled.Delete, contentDescription = "Delete") }
        },
        modifier = Modifier.clickable(onClick = onClick),
    )
}

@Composable
private fun DownloadRow(entry: DownloadEntry, onOpen: () -> Unit, onRemove: () -> Unit) {
    ListItem(
        headlineContent = { Text(entry.fileName, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = {
            when (entry.state) {
                DownloadEntry.State.Running ->
                    if (entry.fraction < 0) LinearProgressIndicator(Modifier.fillMaxWidth())
                    else LinearProgressIndicator(progress = { entry.fraction }, modifier = Modifier.fillMaxWidth())
                DownloadEntry.State.Finished -> Text("Downloaded. Tap to open.")
                DownloadEntry.State.Failed -> Text(entry.error ?: "Failed", color = MaterialTheme.colorScheme.error)
            }
        },
        trailingContent = {
            IconButton(onClick = onRemove) {
                Icon(Icons.Filled.Close, contentDescription = if (entry.state == DownloadEntry.State.Running) "Cancel" else "Remove from list")
            }
        },
        modifier = Modifier.clickable(enabled = entry.state == DownloadEntry.State.Finished, onClick = onOpen),
    )
}
