package io.github.maxwellflitton.comb.notes

import io.github.maxwellflitton.comb.Comb
import java.io.File

/**
 * Opens the notes in [directory], which is the app's `filesDir`. If there are none
 * yet, [copySample] first puts the sample that comes with the app into the directory
 * it is given.
 */
fun openVault(directory: File, copySample: (File) -> Unit): NotesClient {
    val root = File(directory, "notes")
    if (!root.exists()) {
        // Copying can stop half way, but renaming cannot.
        val unfinished = File(directory, "notes.unfinished")
        unfinished.deleteRecursively()
        copySample(unfinished)
        if (!unfinished.renameTo(root)) throw NotesException("Cannot create $root.")
    }
    return NotesClient(Comb.open(mapOf("backend" to "disk", "root" to root.path)))
}
