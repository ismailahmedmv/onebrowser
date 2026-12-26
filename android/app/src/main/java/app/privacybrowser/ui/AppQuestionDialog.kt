package app.privacybrowser.ui

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import app.privacybrowser.browser.AppQuestion

/** Asks before a page in a private tab, or one with its own route, opens another app. */
@Composable
fun AppQuestionDialog(question: AppQuestion, onAnswer: (Boolean) -> Unit) {
    AlertDialog(
        onDismissRequest = { onAnswer(false) },
        title = { Text("Open another app?") },
        text = {
            Text(
                "${question.site} wants to open ${question.kind} in another app. That app may use your normal " +
                    "connection, so it could show your real address.\n\nIf you cancel, reload the page to be asked again.",
            )
        },
        confirmButton = { TextButton(onClick = { onAnswer(true) }) { Text("Open app") } },
        dismissButton = { TextButton(onClick = { onAnswer(false) }) { Text("Cancel") } },
    )
}
