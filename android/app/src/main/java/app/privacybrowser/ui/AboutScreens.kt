package app.privacybrowser.ui

import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import org.json.JSONObject

/** One library or data set in legal/app/licenses.json (built by tools/build_licenses.py). */
data class OpenSourceItem(
    val name: String,
    val version: String?,
    val license: String,
    val url: String,
    val text: String,
)

/** Reads the bundled list and keeps the items shipped in the Android app, in the file's order. */
fun loadOpenSourceItems(context: Context): List<OpenSourceItem> = runCatching {
    val root = JSONObject(context.assets.open("licenses.json").bufferedReader().use { it.readText() })
    val texts = root.getJSONObject("texts")
    val items = root.getJSONArray("items")
    (0 until items.length()).map { items.getJSONObject(it) }
        .filter { item ->
            val platforms = item.getJSONArray("platforms")
            (0 until platforms.length()).any { platforms.getString(it) == "android" }
        }
        .map { item ->
            OpenSourceItem(
                name = item.getString("name"),
                version = item.optString("version").ifEmpty { null },
                license = item.getString("license"),
                url = item.getString("url"),
                text = texts.optString(item.getString("text")),
            )
        }
}.getOrDefault(emptyList())

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AboutScaffold(title: String, onBack: () -> Unit, content: @Composable (Modifier) -> Unit) {
    BackHandler(onBack = onBack)
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(title) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { padding -> content(Modifier.padding(padding).fillMaxSize()) }
}

@Composable
fun LicensesScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val items = remember { loadOpenSourceItems(context) }
    var open by remember { mutableStateOf<OpenSourceItem?>(null) }

    open?.let { item ->
        AboutScaffold(item.name, onBack = { open = null }) { modifier ->
            SelectionContainer(modifier) {
                Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp)) {
                    item.version?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Text(item.url, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                    Text(
                        item.text,
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace,
                        modifier = Modifier.padding(top = 12.dp),
                    )
                }
            }
        }
        return
    }

    AboutScaffold("Open-source licenses", onBack = onBack) { modifier ->
        LazyColumn(modifier) {
            item {
                Text(
                    "One Browser is built with these open-source projects and data. Thank you to everyone who makes them.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(16.dp),
                )
            }
            items(items, key = { it.name }) { item ->
                ListItem(
                    headlineContent = { Text(item.name) },
                    supportingContent = { Text(item.license) },
                    modifier = Modifier.clickable { open = item },
                )
            }
        }
    }
}

/** Shows the privacy policy bundled in the app (legal/app/privacy-policy.md). */
@Composable
fun PrivacyPolicyScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val lines = remember {
        runCatching { context.assets.open("privacy-policy.md").bufferedReader().use { it.readLines() } }
            .getOrDefault(listOf("The privacy policy didn't load."))
            .filter { it.isNotBlank() }
    }
    AboutScaffold("Privacy policy", onBack = onBack) { modifier ->
        Column(modifier.verticalScroll(rememberScrollState()).padding(16.dp)) {
            lines.forEach { line ->
                when {
                    line.startsWith("# ") -> Text(line.removePrefix("# "), style = MaterialTheme.typography.headlineSmall)
                    line.startsWith("## ") -> Text(
                        line.removePrefix("## "),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(top = 16.dp),
                    )
                    line.startsWith("- ") -> Text("•  " + line.removePrefix("- "), modifier = Modifier.padding(top = 6.dp))
                    else -> Text(line, modifier = Modifier.padding(top = 8.dp))
                }
            }
        }
    }
}
