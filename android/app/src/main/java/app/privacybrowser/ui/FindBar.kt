package app.privacybrowser.ui

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.TabManager

/** Find on Page: a search field with the match count and up and down buttons. */
@Composable
fun FindBar(manager: TabManager, tab: BrowserTab, modifier: Modifier = Modifier) {
    val text = tab.findText ?: return
    val focus = remember { FocusRequester() }
    LaunchedEffect(tab.id) { focus.requestFocus() }
    Surface(modifier = modifier.fillMaxWidth(), tonalElevation = 3.dp) {
        Row(Modifier.padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(
                value = text,
                onValueChange = { manager.find(tab, it) },
                placeholder = { Text("Find on page") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { manager.findNext(tab, true) }),
                modifier = Modifier.weight(1f).focusRequester(focus),
            )
            if (text.isNotEmpty()) {
                Text(
                    if (tab.findCount == 0) "0" else "${tab.findActive + 1}/${tab.findCount}",
                    Modifier.padding(horizontal = 8.dp),
                    style = MaterialTheme.typography.labelMedium,
                )
            }
            IconButton(onClick = { manager.findNext(tab, false) }, enabled = tab.findCount > 0) {
                Icon(Icons.Filled.KeyboardArrowUp, contentDescription = "Previous match")
            }
            IconButton(onClick = { manager.findNext(tab, true) }, enabled = tab.findCount > 0) {
                Icon(Icons.Filled.KeyboardArrowDown, contentDescription = "Next match")
            }
            IconButton(onClick = { manager.endFind(tab) }) {
                Icon(Icons.Filled.Close, contentDescription = "Close Find on Page")
            }
        }
    }
}
