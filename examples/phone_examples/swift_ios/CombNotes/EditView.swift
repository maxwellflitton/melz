import SwiftUI

struct EditView: View {
    let client: NotesClient
    let path: String

    @Environment(\.dismiss) private var dismiss
    @State private var draft: Draft?
    @State private var text = ""
    @State private var saving = false
    @State private var loadError: (any Error)?
    @State private var conflict = false
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                if draft?.hasProperties == true {
                    Text("Saving rewrites the properties between the --- lines. Comments in them are lost.")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                }
                PlainTextEditor(text: $text).disabled(draft == nil || saving)
            }
            .replaced(by: loadError)
            .navigationTitle(path.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(draft == nil || saving)
                }
            }
        }
        // A swipe would throw the text away.
        .interactiveDismissDisabled()
        .task { await load() }
        .alert("This note has changed", isPresented: $conflict) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard mine and reload", role: .destructive) { Task { await load() } }
        } message: {
            Text("Something else changed it after you opened it. Your text has not been saved.")
        }
        .alert("Not saved", isPresented: .constant(saveError != nil)) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private func load() async {
        do {
            let loaded = try await client.draft(path)
            draft = loaded
            text = loaded.text
        } catch { loadError = error }
    }

    private func save() {
        guard let draft else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await client.save(draft, text: text)
                dismiss()
            } catch NotesError.conflict {
                conflict = true
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

/// SwiftUI's `TextEditor` cannot turn off smart punctuation, which makes a dash
/// out of the `---` around properties and changes quotes in code.
private struct PlainTextEditor: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        view.isEditable = context.environment.isEnabled
        // Setting it moves the cursor.
        if view.text != text { view.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ view: UITextView) { text.wrappedValue = view.text }
    }
}
