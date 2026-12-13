package io.github.maxwellflitton.comb.notes

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.io.Serializable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val application = application as NotesApplication
        setContent {
            MaterialTheme(if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme()) {
                Surface(Modifier.fillMaxSize()) {
                    val client by load(Unit) { withContext(Dispatchers.IO) { application.client } }
                    Loaded(client) { Screens(it) }
                }
            }
        }
    }
}

/** Serializable so that Android can keep the list of open screens. */
sealed interface Screen : Serializable {
    data class Browse(val folder: String) : Screen
    data class ShowNote(val path: String) : Screen
    data class Edit(val path: String) : Screen
}

@Composable
private fun Screens(client: NotesClient) {
    // The last one is showing. The others are where Back leads.
    var open by rememberSaveable { mutableStateOf(arrayListOf<Screen>(Screen.Browse(""))) }
    val show = { screen: Screen -> open = ArrayList(open + screen) }
    val back = { open = ArrayList(open.dropLast(1)) }
    BackHandler(enabled = open.size > 1) { back() }

    // Keeps what each open screen remembers, such as a search and where it was
    // scrolled to.
    val states = rememberSaveableStateHolder()
    val depth = open.size
    states.SaveableStateProvider("$depth ${open.last()}") {
        when (val screen = open.last()) {
            is Screen.Browse -> BrowseScreen(client, screen.folder, show, back.takeIf { depth > 1 })
            is Screen.ShowNote -> NoteScreen(client, screen.path, show, back)
            is Screen.Edit -> EditScreen(client, screen.path, back)
        }
    }
}

/** Runs [work] when the screen appears and when [key] changes. Null until it is done. */
@Composable
fun <T> load(key: Any?, work: suspend () -> T) = produceState<Result<T>?>(null, key) {
    value = try {
        Result.success(work())
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        Result.failure(error)
    }
}

/** Shows [content], or that it is still loading, or why it could not be loaded. */
@Composable
fun <T : Any> Loaded(result: Result<T?>?, modifier: Modifier = Modifier, content: @Composable (T) -> Unit) {
    val value = result?.getOrNull()
    if (value != null) return Box(modifier) { content(value) }
    Box(modifier.fillMaxSize().padding(24.dp), Alignment.Center) {
        when (val error = result?.exceptionOrNull()) {
            null -> CircularProgressIndicator()
            else -> Text(error.message ?: error.toString(), color = MaterialTheme.colorScheme.error)
        }
    }
}

/** A row that can be tapped, unless [onClick] is null. */
@Composable
fun Row(title: String, detail: String? = null, icon: String? = null, onClick: (() -> Unit)?) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = detail?.let { { Text(it, maxLines = 3, overflow = TextOverflow.Ellipsis) } },
        leadingContent = icon?.let { { Text(it) } },
        modifier = if (onClick == null) Modifier else Modifier.clickable(onClick = onClick),
    )
}
