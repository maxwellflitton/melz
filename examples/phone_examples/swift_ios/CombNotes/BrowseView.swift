import SwiftUI

struct BrowseView: View {
    let client: NotesClient
    let folder: String

    @State private var contents: Folder?
    @State private var query = ""
    /// `nil` when not searching.
    @State private var hits: [SearchHit]?
    @State private var error: (any Error)?

    var body: some View {
        List {
            if let hits {
                ForEach(hits, id: \.path) { hit in
                    NavigationLink(value: Route.note(hit.path)) {
                        Row(title: hit.title, detail: hit.snippets.first ?? hit.path)
                    }
                }
            } else if let contents {
                ForEach(contents.dirs, id: \.path) { dir in
                    NavigationLink(value: Route.folder(dir.path)) {
                        Label(dir.path.fileName, systemImage: "folder").badge(dir.note_count)
                    }
                }
                ForEach(contents.notes, id: \.path) { note in
                    NavigationLink(value: Route.note(note.path)) {
                        Label(note.title, systemImage: "doc.text")
                    }
                }
                if let hint = contents.hint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .overlay {
            if hits?.isEmpty == true { ContentUnavailableView.search(text: query) }
        }
        .replaced(by: error)
        .navigationTitle(folder.isEmpty ? "Notes" : folder.fileName)
        .searchable(text: $query, prompt: folder.isEmpty ? "Search notes" : "Search in \(folder.fileName)")
        // Also runs on coming back to this screen, when titles may have changed.
        .task {
            do {
                contents = try await client.browse(folder)
                error = nil
            } catch { self.error = error }
        }
        .task(id: query) {
            if query.allSatisfy(\.isWhitespace) {
                hits = nil
                return
            }
            do {
                // Typing on cancels this.
                try await Task.sleep(for: .milliseconds(200))
                let found = try await client.search(query, in: folder)
                try Task.checkCancellation()
                hits = found
                error = nil
            } catch is CancellationError {
            } catch { self.error = error }
        }
    }
}
