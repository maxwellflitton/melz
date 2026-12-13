package io.github.maxwellflitton.comb.notes

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BrowseScreen(client: NotesClient, folder: String, show: (Screen) -> Unit, back: (() -> Unit)?) {
    var query by rememberSaveable { mutableStateOf("") }
    // Also runs on coming back to this screen, when titles may have changed.
    val contents by load(folder) { client.browse(folder) }
    val hits by load(query) {
        if (query.isBlank()) return@load null
        delay(200) // Typing on cancels this.
        client.search(query, folder)
    }

    Scaffold(topBar = {
        TopAppBar(
            title = { Text(if (folder.isEmpty()) "Notes" else folder.fileName) },
            navigationIcon = { if (back != null) TextButton(back) { Text("Back") } },
        )
    }) { padding ->
        Column(Modifier.padding(padding).consumeWindowInsets(padding).imePadding()) {
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text(if (folder.isEmpty()) "Search notes" else "Search in ${folder.fileName}") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            )
            if (query.isBlank()) {
                Loaded(contents) { FolderContents(it, show) }
            } else {
                Loaded(hits) { found ->
                    LazyColumn {
                        items(found) { hit ->
                            Row(hit.title, hit.snippets.firstOrNull() ?: hit.path) { show(Screen.ShowNote(hit.path)) }
                        }
                        if (found.isEmpty()) item { Row("No notes found", onClick = null) }
                    }
                }
            }
        }
    }
}

@Composable
private fun FolderContents(contents: Folder, show: (Screen) -> Unit) {
    LazyColumn {
        items(contents.folders) {
            val count = if (it.noteCount == 1) "1 note" else "${it.noteCount} notes"
            Row(it.path.fileName, count, icon = "📁") { show(Screen.Browse(it.path)) }
        }
        items(contents.notes) {
            Row(it.title, icon = "📄") { show(Screen.ShowNote(it.path)) }
        }
        contents.hint?.let { hint -> item { Row("More", hint, onClick = null) } }
    }
}
