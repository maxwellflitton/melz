package io.github.maxwellflitton.comb.notes

import java.io.Serializable

// What the screens show.

/** [hint] says so if some entries were left out. */
data class Folder(val folders: List<Subfolder>, val notes: List<NoteRow>, val hint: String?)

data class Subfolder(val path: String, val noteCount: Int)

data class NoteRow(val path: String, val title: String)

data class SearchHit(val path: String, val title: String, val snippets: List<String>)

/** [backlinkCount] is all of them, even if [backlinks] was cut short. */
data class Note(
    val title: String,
    val tags: List<String>,
    val body: String,
    val links: List<Link>,
    val backlinkCount: Int,
    val backlinks: List<NoteRow>,
)

/**
 * [raw] is the link as written in the note, and [resolved] the path of the note it
 * leads to, or null if there is none.
 */
data class Link(val raw: String, val resolved: String?)

/** Serializable so that turning the phone does not lose it. */
data class Draft(
    val path: String,
    val text: String,
    val hasProperties: Boolean,
    val version: String,
) : Serializable

/** The last part of a path, without `.md`. */
val String.fileName: String get() = substringAfterLast('/').removeSuffix(".md")
