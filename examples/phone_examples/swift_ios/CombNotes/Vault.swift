import Comb
import Foundation

/// Opens the notes in `directory`, which is the app's Documents directory. If
/// there are none yet, it first copies in the sample that comes with the app.
func openVault(in directory: URL = .documentsDirectory) throws -> NotesClient {
    let files = FileManager.default
    let root = directory.appending(path: "Notes")
    if !files.fileExists(atPath: root.path(percentEncoded: false)) {
        guard let sample = Bundle.main.url(forResource: "basic", withExtension: nil) else {
            throw NotesError.failed("The app has no sample notes.")
        }
        // Copying can stop half way, but moving cannot.
        let unfinished = directory.appending(path: "Notes.unfinished")
        try? files.removeItem(at: unfinished)
        try files.copyItem(at: sample, to: unfinished)
        try files.moveItem(at: unfinished, to: root)
    }
    let config = ["backend": "disk", "root": root.path(percentEncoded: false)]
    return NotesClient(store: try Comb.Store(config: config))
}
