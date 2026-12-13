package io.github.maxwellflitton.comb.notes

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteScreen(client: NotesClient, path: String, show: (Screen) -> Unit, back: () -> Unit) {
    // Runs when the screen appears, so again when the editor closes.
    val note by load(path) { client.note(path) }

    Scaffold(topBar = {
        TopAppBar(
            title = {
                Text(note?.getOrNull()?.title ?: path.fileName, maxLines = 1, overflow = TextOverflow.Ellipsis)
            },
            navigationIcon = { TextButton(back) { Text("Back") } },
            actions = { TextButton({ show(Screen.Edit(path)) }, enabled = note?.isSuccess == true) { Text("Edit") } },
        )
    }) { padding ->
        Loaded(note, Modifier.padding(padding)) { NoteContents(it, show) }
    }
}

@Composable
private fun NoteContents(note: Note, show: (Screen) -> Unit) {
    LazyColumn {
        item {
            Column(Modifier.padding(16.dp)) {
                SelectionContainer { Text(note.body) }
                if (note.tags.isNotEmpty()) {
                    Text(
                        note.tags.joinToString(" ") { "#$it" },
                        Modifier.padding(top = 16.dp),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
        item { Heading("Links") }
        if (note.links.isEmpty()) item { Row("None", onClick = null) }
        items(note.links) { link ->
            if (link.resolved == null) {
                Row(link.raw, "No such note", onClick = null)
            } else {
                Row(link.raw, link.resolved) { show(Screen.ShowNote(link.resolved)) }
            }
        }
        item { Heading("Backlinks (${note.backlinkCount})") }
        if (note.backlinkCount == 0) item { Row("None", onClick = null) }
        items(note.backlinks) { source ->
            Row(source.title, source.path) { show(Screen.ShowNote(source.path)) }
        }
    }
}

@Composable
private fun Heading(text: String) {
    HorizontalDivider()
    Text(
        text,
        Modifier.padding(start = 16.dp, top = 16.dp),
        style = MaterialTheme.typography.titleSmall,
        color = MaterialTheme.colorScheme.primary,
    )
}
