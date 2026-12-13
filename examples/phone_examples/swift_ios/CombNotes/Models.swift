import Foundation

// What the screens show. The names are those of the tools' results.

struct Folder: Decodable, Sendable {
    struct Subfolder: Decodable, Sendable {
        let path: String
        let note_count: Int
    }

    let dirs: [Subfolder]
    let notes: [NoteRow]
    /// Says so if some entries were left out.
    let hint: String?
}

struct NoteRow: Decodable, Sendable {
    let path: String
    let title: String
}

struct SearchHit: Decodable, Sendable {
    let path: String
    let title: String
    let snippets: [String]
}

struct Note: Sendable {
    let content: NoteContent
    let backlinks: Backlinks
}

struct NoteContent: Decodable, Sendable {
    let title: String
    let tags: [String]
    let frontmatter: [String: Property]
    let links: [Link]
    let body: String
}

struct Link: Decodable, Sendable {
    /// The link as written in the note.
    let raw: String
    /// The path of the note it leads to, or `nil` if there is none.
    let resolved: String?
}

struct Backlinks: Decodable, Sendable {
    /// All of them, even if `results` was cut short.
    let count: Int
    let results: [NoteRow]
}

struct Draft: Sendable {
    let path: String
    let text: String
    let hasProperties: Bool
    let version: String
}
