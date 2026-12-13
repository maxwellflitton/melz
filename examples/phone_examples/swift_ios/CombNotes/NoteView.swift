import SwiftUI

struct NoteView: View {
    let client: NotesClient
    let path: String

    @State private var note: Note?
    @State private var editing = false
    @State private var error: (any Error)?

    var body: some View {
        List {
            if let note {
                Section {
                    Text(note.content.body).textSelection(.enabled)
                } footer: {
                    Text(note.content.tags.map { "#\($0)" }.joined(separator: " "))
                }
                Section("Links") {
                    if note.content.links.isEmpty { Text("None").foregroundStyle(.secondary) }
                    // One note can be linked to in several ways, so paths repeat.
                    ForEach(Array(note.content.links.enumerated()), id: \.offset) { _, link in
                        if let target = link.resolved {
                            NavigationLink(value: Route.note(target)) { Row(title: link.raw, detail: target) }
                        } else {
                            Row(title: link.raw, detail: "No such note").foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Backlinks (\(note.backlinks.count))") {
                    if note.backlinks.count == 0 { Text("None").foregroundStyle(.secondary) }
                    ForEach(note.backlinks.results, id: \.path) { source in
                        NavigationLink(value: Route.note(source.path)) {
                            Row(title: source.title, detail: source.path)
                        }
                    }
                }
            }
        }
        .replaced(by: error)
        .navigationTitle(note?.content.title ?? path.fileName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true }.disabled(note == nil) }
        .sheet(isPresented: $editing) { EditView(client: client, path: path) }
        // Runs when the screen appears, and again when the editor closes.
        .task(id: editing) {
            if editing { return }
            do {
                note = try await client.note(path)
                error = nil
            } catch { self.error = error }
        }
    }
}
