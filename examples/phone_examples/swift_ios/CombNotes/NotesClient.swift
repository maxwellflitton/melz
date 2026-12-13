import Comb
import Foundation

/// The app's only way to the notes: each function calls one or two of Comb's
/// tools and returns what a screen shows.
///
/// Calls into the engine block, so they run one at a time on a queue of their own
/// and never on the main thread.
final class NotesClient: Sendable {
    private let store: Comb.Store
    private let queue = DispatchQueue(label: "notes", qos: .userInitiated)

    init(store: Comb.Store) {
        self.store = store
    }

    func browse(_ folder: String) async throws -> Folder {
        try await run { try self.call("browse", ["path": folder]) }
    }

    func search(_ query: String, in folder: String) async throws -> [SearchHit] {
        struct Reply: Decodable { let results: [SearchHit] }
        return try await run {
            try self.call("search", ["query": query, "path": folder], as: Reply.self).results
        }
    }

    func note(_ path: String) async throws -> Note {
        try await run {
            Note(
                content: try self.call("get_note", ["path": path]),
                backlinks: try self.call("backlinks", ["path": path]))
        }
    }

    /// The text of a note for the editor, and the version to save it against.
    func draft(_ path: String) async throws -> Draft {
        try await run {
            // In this order, a change made between the two calls is a conflict when
            // saving. In the other, saving would undo that change.
            let version = try self.version(of: path)
            let note: NoteContent = try self.call("get_note", ["path": path])
            // The engine shortens long notes. Saving one would lose the rest.
            if note.body.contains(/\[truncated: \d+ more chars\]$/) {
                throw NotesError.failed("This note is too long to edit here.")
            }
            return Draft(
                path: path, text: properties(note.frontmatter) + note.body,
                hasProperties: !note.frontmatter.isEmpty, version: version)
        }
    }

    /// Replaces the note with `text`. Throws `NotesError.conflict`, and changes
    /// nothing, if the note is no longer the one the draft was made from.
    func save(_ draft: Draft, text: String) async throws {
        struct Reply: Decodable { let version: String }
        _ = try await run {
            try self.call(
                "write_note", ["path": draft.path, "content": text, "expected_version": draft.version],
                as: Reply.self)
        }
    }

    /// The tools that read do not return versions, but a conflict names the
    /// current one. No version is empty, so this always conflicts and never writes.
    private func version(of path: String) throws -> String {
        do {
            struct Reply: Decodable {}
            _ = try call("write_note", ["path": path, "content": "", "expected_version": ""], as: Reply.self)
        } catch NotesError.conflict(let message) {
            let start = "version conflict: \(path) is at version "
            if message.hasPrefix(start), let version = message.dropFirst(start.count).split(separator: ",").first {
                return String(version)
            }
            throw NotesError.failed(message)
        }
        throw NotesError.failed("The note has no version.")
    }

    private func call<Reply: Decodable>(
        _ tool: String, _ arguments: [String: Any], as type: Reply.Type = Reply.self
    ) throws -> Reply {
        let result = try store.callTool(tool, arguments: arguments)
        // The result as JSON, or a message for people.
        let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        guard result["isError"] as? Bool == false else {
            let message = text.replacing("Error executing tool \(tool): ", with: "", maxReplacements: 1)
            throw message.hasPrefix("version conflict: ") ? NotesError.conflict(message) : .failed(message)
        }
        return try JSONDecoder().decode(Reply.self, from: Data(text.utf8))
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}

enum NotesError: LocalizedError {
    /// The note was changed or deleted by someone else.
    case conflict(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .conflict(let message), .failed(let message): message
        }
    }
}
