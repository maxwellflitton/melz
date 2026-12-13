import SwiftUI

@main
struct CombNotesApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

enum Route: Hashable {
    case folder(String)
    case note(String)
}

struct RootView: View {
    @State private var client: Result<NotesClient, any Error>?

    var body: some View {
        switch client {
        case nil:
            ProgressView().task {
                client = await Task.detached { Result { try openVault() } }.value
            }
        case .failure(let error):
            ContentUnavailableView(
                "Cannot open the notes", systemImage: "exclamationmark.triangle",
                description: Text(error.localizedDescription))
        case .success(let client):
            NavigationStack {
                BrowseView(client: client, folder: "")
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .folder(let path): BrowseView(client: client, folder: path)
                        case .note(let path): NoteView(client: client, path: path)
                        }
                    }
            }
        }
    }
}

/// A row with a second, smaller line.
struct Row: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
    }
}

extension View {
    /// Shows an error instead of the view, if there is one.
    func replaced(by error: (any Error)?) -> some View {
        overlay {
            if let error {
                ContentUnavailableView(
                    "Something went wrong", systemImage: "exclamationmark.triangle",
                    description: Text(error.localizedDescription)
                )
                .background()
            }
        }
    }
}
