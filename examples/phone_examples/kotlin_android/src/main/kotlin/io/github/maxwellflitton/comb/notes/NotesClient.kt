package io.github.maxwellflitton.comb.notes

import io.github.maxwellflitton.comb.Store
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * The app's only way to the notes: each function calls one or two of Comb's
 * tools and returns what a screen shows.
 *
 * Calls into the engine block, so they run on threads that are meant for that and
 * never on the main thread.
 */
class NotesClient(private val store: Store) {

    suspend fun browse(folder: String): Folder = withContext(Dispatchers.IO) {
        val reply = call("browse", "path" to folder)
        Folder(
            folders = reply.getJSONArray("dirs").objects().map {
                Subfolder(it.getString("path"), it.getInt("note_count"))
            },
            notes = reply.getJSONArray("notes").objects().map(::noteRow),
            hint = reply.stringOrNull("hint"),
        )
    }

    suspend fun search(query: String, folder: String): List<SearchHit> = withContext(Dispatchers.IO) {
        call("search", "query" to query, "path" to folder).getJSONArray("results").objects().map {
            SearchHit(it.getString("path"), it.getString("title"), it.getJSONArray("snippets").strings())
        }
    }

    suspend fun note(path: String): Note = withContext(Dispatchers.IO) {
        val note = call("get_note", "path" to path)
        val backlinks = call("backlinks", "path" to path)
        Note(
            title = note.getString("title"),
            tags = note.getJSONArray("tags").strings(),
            body = note.getString("body"),
            links = note.getJSONArray("links").objects().map {
                Link(it.getString("raw"), it.stringOrNull("resolved"))
            },
            backlinkCount = backlinks.getInt("count"),
            backlinks = backlinks.getJSONArray("results").objects().map(::noteRow),
        )
    }

    /** The text of a note for the editor, and the version to save it against. */
    suspend fun draft(path: String): Draft = withContext(Dispatchers.IO) {
        // In this order, a change made between the two calls is a conflict when
        // saving. In the other, saving would undo that change.
        val version = version(path)
        val note = call("get_note", "path" to path)
        val body = note.getString("body")
        // The engine shortens long notes. Saving one would lose the rest.
        if (Regex("""\[truncated: \d+ more chars]$""").containsMatchIn(body)) {
            throw NotesException("This note is too long to edit here.")
        }
        val frontmatter = note.getJSONObject("frontmatter")
        Draft(path, properties(frontmatter) + body, hasProperties = frontmatter.length() > 0, version)
    }

    /**
     * Replaces the note with [text]. Throws [ConflictException], and changes
     * nothing, if the note is no longer the one the draft was made from.
     */
    suspend fun save(draft: Draft, text: String) {
        withContext(Dispatchers.IO) {
            call("write_note", "path" to draft.path, "content" to text, "expected_version" to draft.version)
        }
    }

    /**
     * The tools that read do not return versions, but a conflict names the current
     * one. No version is empty, so this always conflicts and never writes.
     */
    private fun version(path: String): String {
        val message = try {
            call("write_note", "path" to path, "content" to "", "expected_version" to "")
            "The note has no version."
        } catch (conflict: ConflictException) {
            conflict.message
        }
        val start = "version conflict: $path is at version "
        if (!message.startsWith(start)) throw NotesException(message)
        return message.removePrefix(start).substringBefore(",")
    }

    private fun call(tool: String, vararg arguments: Pair<String, Any?>): JSONObject {
        val result = store.callTool(tool, mapOf(*arguments))
        if (!result.getBoolean("isError")) return result.getJSONObject("structuredContent")
        val text = result.getJSONArray("content").getJSONObject(0).getString("text")
        val message = text.removePrefix("Error executing tool $tool: ")
        throw if (message.startsWith("version conflict: ")) ConflictException(message) else NotesException(message)
    }
}

open class NotesException(override val message: String) : Exception(message)

/** The note was changed or deleted by someone else. */
class ConflictException(message: String) : NotesException(message)

private fun noteRow(json: JSONObject) = NoteRow(json.getString("path"), json.getString("title"))

private fun JSONObject.stringOrNull(name: String) = if (isNull(name)) null else getString(name)

private fun JSONArray.objects() = List(length()) { getJSONObject(it) }

private fun JSONArray.strings() = List(length()) { getString(it) }
