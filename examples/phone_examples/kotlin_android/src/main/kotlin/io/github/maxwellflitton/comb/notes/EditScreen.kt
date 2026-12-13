package io.github.maxwellflitton.comb.notes

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EditScreen(client: NotesClient, path: String, close: () -> Unit) {
    // Null while loading.
    var draft by rememberSaveable { mutableStateOf<Draft?>(null) }
    var text by rememberSaveable { mutableStateOf("") }
    var loadError by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    var conflict by rememberSaveable { mutableStateOf(false) }
    var saveError by rememberSaveable { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(draft == null) {
        if (draft != null) return@LaunchedEffect
        try {
            val loaded = client.draft(path)
            text = loaded.text
            draft = loaded
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            loadError = error.message ?: error.toString()
        }
    }

    fun save(draft: Draft) {
        saving = true
        scope.launch {
            try {
                client.save(draft, text)
                close()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: ConflictException) {
                conflict = true
            } catch (error: Exception) {
                saveError = error.message ?: error.toString()
            } finally {
                saving = false
            }
        }
    }

    Scaffold(topBar = {
        TopAppBar(
            title = { Text(path.fileName, maxLines = 1) },
            navigationIcon = { TextButton(close) { Text("Cancel") } },
            actions = {
                TextButton({ draft?.let(::save) }, enabled = draft != null && !saving) { Text("Save") }
            },
        )
    }) { padding ->
        Column(Modifier.padding(padding).consumeWindowInsets(padding).imePadding()) {
            loadError?.let { Text(it, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error) }
            if (draft?.hasProperties == true) {
                Text(
                    "Saving rewrites the properties between the --- lines. Comments in them are lost.",
                    Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            TextField(
                value = text,
                onValueChange = { text = it },
                enabled = draft != null && !saving,
                textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                // Corrections would change links and code.
                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
                modifier = Modifier.fillMaxSize(),
            )
        }
    }

    if (conflict) {
        AlertDialog(
            onDismissRequest = { conflict = false },
            title = { Text("This note has changed") },
            text = { Text("Something else changed it after you opened it. Your text has not been saved.") },
            confirmButton = { TextButton({ conflict = false }) { Text("Keep editing") } },
            dismissButton = {
                TextButton({ conflict = false; draft = null }) { Text("Discard mine and reload") }
            },
        )
    }
    saveError?.let { message ->
        AlertDialog(
            onDismissRequest = { saveError = null },
            title = { Text("Not saved") },
            text = { Text(message) },
            confirmButton = { TextButton({ saveError = null }) { Text("OK") } },
        )
    }
}
