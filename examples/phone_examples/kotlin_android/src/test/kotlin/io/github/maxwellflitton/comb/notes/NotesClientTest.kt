package io.github.maxwellflitton.comb.notes

import io.github.maxwellflitton.comb.Comb
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class NotesClientTest {
    @get:Rule
    val temporary = TemporaryFolder()

    /** A client for these notes, in memory. */
    private fun client(vararg notes: Pair<String, String>): NotesClient {
        val seeded = notes.map { (key, body) -> mapOf("key" to key, "body" to body, "modified" to 1) }
        return NotesClient(Comb.open(mapOf("backend" to "memory", "notes" to seeded)))
    }

    @Test
    fun browseListsFoldersAndNotes() = runBlocking {
        val notes = client("a.md" to "", "b/c.md" to "---\ntitle: See\n---\n", "b/d/e.md" to "")
        val root = notes.browse("")
        assertEquals(listOf(Subfolder("b", 2)), root.folders)
        assertEquals(listOf(NoteRow("a.md", "a")), root.notes)
        val folder = notes.browse("b")
        assertEquals(listOf(Subfolder("b/d", 1)), folder.folders)
        assertEquals(listOf(NoteRow("b/c.md", "See")), folder.notes)
    }

    @Test
    fun noteHasLinksAndBacklinks() = runBlocking {
        val notes = client("a.md" to "To [[b]] and [[nowhere]]. #tag", "b.md" to "Back to [[a]].")
        val note = notes.note("a.md")
        assertEquals("To [[b]] and [[nowhere]]. #tag", note.body)
        assertEquals(listOf("tag"), note.tags)
        assertEquals(listOf(Link("b", "b.md"), Link("nowhere", null)), note.links)
        assertEquals(listOf(NoteRow("b.md", "b")), note.backlinks)
        assertEquals(1, note.backlinkCount)
    }

    @Test
    fun searchStaysInItsFolder() = runBlocking {
        val notes = client("a.md" to "a word", "b/c.md" to "another word", "b/d.md" to "nothing")
        assertEquals(listOf("a.md", "b/c.md"), notes.search("word", "").map { it.path })
        assertEquals(listOf(SearchHit("b/c.md", "c", listOf("another word"))), notes.search("word", "b"))
    }

    @Test
    fun savingReplacesTheNote() = runBlocking {
        val notes = client("a.md" to "old")
        val draft = notes.draft("a.md")
        assertEquals("old", draft.text)
        assertFalse(draft.hasProperties)
        notes.save(draft, "new")
        assertEquals("new", notes.note("a.md").body)
    }

    @Test
    fun savingAnOutdatedDraftIsAConflict() = runBlocking {
        val notes = client("a.md" to "old")
        val mine = notes.draft("a.md")
        val theirs = notes.draft("a.md")
        notes.save(theirs, "theirs")
        assertThrows(ConflictException::class.java) { runBlocking { notes.save(mine, "mine") } }
        assertEquals("theirs", notes.note("a.md").body)
    }

    @Test
    fun openingTheEditorChangesNothing() = runBlocking {
        val notes = client("a.md" to "---\nb: 1 # why\n---\ntext")
        assertEquals(notes.draft("a.md").version, notes.draft("a.md").version)
        assertEquals("text", notes.note("a.md").body)
    }

    @Test
    fun propertiesAreWrittenBack() = runBlocking {
        val source = """
            ---
            # A comment, which is lost.
            status: learning
            title: "Part 1: \"Start\" 🚀"
            tags: [project, "#zig", 'yes']
            date: 2026-09-01
            rating: 0.1
            size: 12345678.5
            priority: 1
            reviewed: yes
            owner:
            "a: b": [[1], []]
            ---
            # Body
        """.trimIndent()
        val expected = """
            ---
            title: "Part 1: \"Start\" 🚀"
            "a: b": [[1], []]
            date: 2026-09-01
            owner: null
            priority: 1
            rating: 0.1
            reviewed: true
            size: 12345678.5
            status: learning
            tags: [project, "#zig", "yes"]
            ---
            # Body
        """.trimIndent()
        val notes = client("a.md" to source)
        val draft = notes.draft("a.md")
        assertTrue(draft.hasProperties)
        assertEquals(expected, draft.text)
        // Reading what was written gives the same again.
        notes.save(draft, draft.text)
        assertEquals(expected, notes.draft("a.md").text)
    }

    @Test
    fun aShortenedNoteCannotBeEdited() {
        val notes = client("a.md" to "word ".repeat(20_000))
        assertThrows(NotesException::class.java) { runBlocking { notes.draft("a.md") } }
    }

    @Test
    fun aMissingNoteIsAnError() {
        val notes = client()
        assertThrows(NotesException::class.java) { runBlocking { notes.note("a.md") } }
        assertThrows(NotesException::class.java) { runBlocking { notes.draft("a.md") } }
    }

    @Test
    fun theSampleIsCopiedOnceOnly() = runBlocking {
        val sample = { target: File ->
            target.mkdirs()
            File(target, "index.md").writeText("sample")
        }
        val first = openVault(temporary.root, sample)
        assertEquals("sample", first.note("index.md").body)
        first.save(first.draft("index.md"), "mine")
        assertEquals("mine", openVault(temporary.root, sample).note("index.md").body)
    }
}
