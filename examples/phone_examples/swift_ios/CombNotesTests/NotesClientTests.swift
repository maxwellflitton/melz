import Comb
import Foundation
import Testing

@testable import CombNotes

/// A client for these notes, in memory.
private func client(_ notes: [String: String]) throws -> NotesClient {
    let seeded = notes.map { ["key": $0.key, "body": $0.value, "modified": 1] as [String: Any] }
    return NotesClient(store: try Comb.Store(config: ["backend": "memory", "notes": seeded]))
}

@Test func browseListsFoldersAndNotes() async throws {
    let notes = try client(["a.md": "", "b/c.md": "---\ntitle: See\n---\n", "b/d/e.md": ""])
    let root = try await notes.browse("")
    #expect(root.dirs.map(\.path) == ["b"])
    #expect(root.dirs.first?.note_count == 2)
    #expect(root.notes.map(\.title) == ["a"])
    let folder = try await notes.browse("b")
    #expect(folder.dirs.map(\.path) == ["b/d"])
    #expect(folder.notes.map(\.title) == ["See"])
}

@Test func noteHasLinksAndBacklinks() async throws {
    let notes = try client(["a.md": "To [[b]] and [[nowhere]]. #tag", "b.md": "Back to [[a]]."])
    let note = try await notes.note("a.md")
    #expect(note.content.body == "To [[b]] and [[nowhere]]. #tag")
    #expect(note.content.tags == ["tag"])
    #expect(note.content.links.map(\.raw) == ["b", "nowhere"])
    #expect(note.content.links.map(\.resolved) == ["b.md", nil])
    #expect(note.backlinks.results.map(\.path) == ["b.md"])
}

@Test func searchStaysInItsFolder() async throws {
    let notes = try client(["a.md": "a word", "b/c.md": "another word", "b/d.md": "nothing"])
    let everywhere = try await notes.search("word", in: "")
    #expect(everywhere.map(\.path) == ["a.md", "b/c.md"])
    let inFolder = try await notes.search("word", in: "b")
    #expect(inFolder.map(\.path) == ["b/c.md"])
    #expect(inFolder.first?.snippets == ["another word"])
}

@Test func savingReplacesTheNote() async throws {
    let notes = try client(["a.md": "old"])
    let draft = try await notes.draft("a.md")
    #expect(draft.text == "old")
    #expect(!draft.hasProperties)
    try await notes.save(draft, text: "new")
    #expect(try await notes.note("a.md").content.body == "new")
}

@Test func savingAnOutdatedDraftIsAConflict() async throws {
    let notes = try client(["a.md": "old"])
    let mine = try await notes.draft("a.md")
    let theirs = try await notes.draft("a.md")
    try await notes.save(theirs, text: "theirs")
    await #expect {
        try await notes.save(mine, text: "mine")
    } throws: { error in
        if case NotesError.conflict = error { true } else { false }
    }
    #expect(try await notes.note("a.md").content.body == "theirs")
}

@Test func openingTheEditorChangesNothing() async throws {
    let notes = try client(["a.md": "---\nb: 1 # why\n---\ntext"])
    let first = try await notes.draft("a.md")
    let second = try await notes.draft("a.md")
    #expect(first.version == second.version)
    #expect(try await notes.note("a.md").content.body == "text")
}

@Test func propertiesAreWrittenBack() async throws {
    let source = """
        ---
        # A comment, which is lost.
        status: learning
        title: "Part 1: \\"Start\\" 🚀"
        tags: [project, "#zig", 'yes']
        date: 2026-09-01
        rating: 0.1
        priority: 1
        reviewed: yes
        owner:
        "a: b": [[1], []]
        ---
        # Body
        """
    let notes = try client(["a.md": source])
    let draft = try await notes.draft("a.md")
    #expect(draft.hasProperties)
    let expected = """
        ---
        title: "Part 1: \\"Start\\" 🚀"
        "a: b": [[1], []]
        date: 2026-09-01
        owner: null
        priority: 1
        rating: 0.1
        reviewed: true
        status: learning
        tags: [project, "#zig", "yes"]
        ---
        # Body
        """
    #expect(draft.text == expected)
    // Reading what was written gives the same again.
    try await notes.save(draft, text: draft.text)
    #expect(try await notes.draft("a.md").text == expected)
}

@Test func aShortenedNoteCannotBeEdited() async throws {
    let notes = try client(["a.md": String(repeating: "word ", count: 20_000)])
    await #expect(throws: NotesError.self) { try await notes.draft("a.md") }
}

@Test func aMissingNoteIsAnError() async throws {
    let notes = try client([:])
    await #expect(throws: NotesError.self) { try await notes.note("a.md") }
    await #expect(throws: NotesError.self) { try await notes.draft("a.md") }
}

@Test func theSampleIsCopiedOnceOnly() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let first = try openVault(in: directory)
    #expect(try await first.browse("").notes.map(\.title) == ["Home"])
    try await first.save(try await first.draft("index.md"), text: "mine")

    let second = try openVault(in: directory)
    #expect(try await second.note("index.md").content.body == "mine")
}
