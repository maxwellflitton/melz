package io.github.maxwellflitton.comb.notes

import android.app.Application
import android.content.res.AssetManager
import java.io.File

class NotesApplication : Application() {
    /**
     * Open for as long as the app runs. The first use copies files, so it must not be
     * on the main thread. If it fails, the next use tries again.
     */
    val client by lazy { openVault(filesDir) { assets.copy("sample", it) } }
}

private fun AssetManager.copy(asset: String, target: File) {
    // Assets have no directories, only names with others below them.
    val children = list(asset).orEmpty()
    if (children.isEmpty()) {
        open(asset).use { source -> target.outputStream().use { source.copyTo(it) } }
    } else {
        target.mkdirs()
        children.forEach { copy("$asset/$it", File(target, it)) }
    }
}
