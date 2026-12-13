//! Tests of the operations together, for what the conformance cases leave out.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const io = testing.io;
const storage = @import("../storage/root.zig");
const operations = @import("root.zig");
const Diagnostic = operations.Diagnostic;
const Store = operations.Store;

/// A memory store holding the given `{ key, body }` pairs, and an arena.
const Fixture = struct {
    memory: storage.Memory,
    arena_state: std.heap.ArenaAllocator,
    diagnostic: Diagnostic = .{},

    fn init(comptime notes: []const [2][]const u8) !Fixture {
        var seeds: [notes.len]storage.Memory.Seed = undefined;
        for (&seeds, notes, 1..) |*seed, note, i| {
            seed.* = .{ .key = note[0], .body = note[1], .modified = @intCast(i * std.time.ns_per_s) };
        }
        return .{
            .memory = try .initPopulated(testing.allocator, &seeds),
            .arena_state = .init(testing.allocator),
        };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.arena_state.deinit();
        fixture.memory.deinit();
    }

    fn arena(fixture: *Fixture) Allocator {
        return fixture.arena_state.allocator();
    }

    fn store(fixture: *Fixture) Store {
        return .{ .storage = fixture.memory.storage() };
    }

    fn resolved(fixture: *Fixture, path: []const u8) ![]const operations.ResolvedLink {
        return (try operations.getNote(io, fixture.arena(), fixture.store(), .{ .path = path }, &fixture.diagnostic)).links;
    }

    fn expectMessage(fixture: *Fixture, expected: []const u8, err: operations.Error) !void {
        try testing.expectEqualStrings(expected, fixture.diagnostic.message(err));
    }
};

fn expectLinks(expected: []const ?[]const u8, links: []const operations.ResolvedLink) !void {
    try testing.expectEqual(expected.len, links.len);
    for (expected, links) |want, link| {
        errdefer std.debug.print("link: {s}\n", .{link.raw});
        try testing.expectEqualDeep(want, link.resolved);
    }
}

test "a bare name prefers the same directory, then the fewest directories, then the shortest path" {
    var f: Fixture = try .init(&.{
        .{ "x/from.md", "[[one]] [[two]] [[three]] [[FOUR.md]]" },
        .{ "x/one.md", "" },
        .{ "one.md", "" },
        .{ "a/b/two.md", "" },
        .{ "long name/two.md", "" },
        .{ "aaaa/three.md", "" },
        .{ "bbb/three.md", "" },
        .{ "aa/four.md", "" },
        .{ "bb/four.md", "" },
    });
    defer f.deinit();
    try expectLinks(&.{ "x/one.md", "long name/two.md", "bbb/three.md", "aa/four.md" }, try f.resolved("x/from"));
}

test "path length is compared in characters" {
    var f: Fixture = try .init(&.{
        .{ "x/from.md", "[[note]]" },
        .{ "\u{e9}\u{e9}\u{e9}/note.md", "" },
        .{ "abcd/note.md", "" },
    });
    defer f.deinit();
    try expectLinks(&.{"\u{e9}\u{e9}\u{e9}/note.md"}, try f.resolved("x/from"));
}

test "a target with a slash is one path, exact before any case" {
    var f: Fixture = try .init(&.{
        .{ "from.md", "[[a/Note]] [[A/NOTE.md]] [[./a//note]] [[b/note]] [[../a/note]] [[/a/note]]" },
        .{ "a/Note.md", "" },
        .{ "a/note.md", "" },
    });
    defer f.deinit();
    try expectLinks(&.{ "a/Note.md", "a/note.md", "a/note.md", null, null, null }, try f.resolved("from"));
}

test "an alias resolves a link when no file name matches" {
    var f: Fixture = try .init(&.{
        .{ "from.md", "[[NICKNAME]] [[taken]] [[v1.2.md]] [[a/b]] [[x/Nickname]]" },
        .{ "real.md", "---\naliases: [Nickname, nickname, taken, v1.2.md, a/b]\n---\n" },
        .{ "deep/down/taken.md", "" },
    });
    defer f.deinit();
    // A target with a slash is always a path, even if it is also an alias.
    try expectLinks(&.{ "real.md", "deep/down/taken.md", "real.md", null, null }, try f.resolved("from"));

    const report = try operations.linkReport(io, f.arena(), f.store(), .{}, &f.diagnostic);
    try testing.expectEqual(0, report.counts.ambiguous);
    const links = try operations.backlinks(io, f.arena(), f.store(), .{ .path = "real" }, &f.diagnostic);
    try testing.expectEqual(1, links.count);
}

test "a shared alias is ambiguous and resolves like a shared name" {
    var f: Fixture = try .init(&.{
        .{ "x/from.md", "[[nick]]" },
        .{ "a.md", "---\naliases: nick\n---\n" },
        .{ "x/b.md", "---\naliases: nick\n---\n" },
    });
    defer f.deinit();
    try expectLinks(&.{"x/b.md"}, try f.resolved("x/from"));
    const report = try operations.linkReport(io, f.arena(), f.store(), .{}, &f.diagnostic);
    try testing.expectEqual(1, report.counts.ambiguous);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "a.md", "x/b.md" }), report.ambiguous[0].candidates);
}

test "frontmatter serialises with the types it was written with" {
    var f: Fixture = try .init(&.{.{
        "a.md",
        \\---
        \\whole: 3.0
        \\part: 2.5
        \\count: 3
        \\day: 2026-01-31
        \\flag: yes
        \\none:
        \\endless: .inf
        \\mixed: [a, 1, [b]]
        \\---
    }});
    defer f.deinit();
    const note = try operations.getNote(io, f.arena(), f.store(), .{ .path = "a" }, &f.diagnostic);
    try testing.expectEqualStrings(
        \\{"whole":3.0,"part":2.5,"count":3,"day":"2026-01-31","flag":true,"none":null,"endless":null,"mixed":["a",1,["b"]]}
    , try std.json.Stringify.valueAlloc(f.arena(), note.frontmatter, .{}));
}

test "snippets match any case and count characters, not bytes" {
    const word: [9]u8 = "\u{e9}\u{e9}\u{e9}\u{e9} ".*;
    const words: [60][9]u8 = comptime @splat(word);
    const filler: *const [60 * 9]u8 = comptime @ptrCast(&words);
    var f: Fixture = try .init(&.{.{ "a.md", filler ++ "STRA\u{df}E \u{416}\u{423}\u{41a} " ++ filler }});
    defer f.deinit();
    const result = try operations.search(io, f.arena(), f.store(), .{ .query = "\u{436}\u{443}\u{43a}" }, &f.diagnostic);
    try testing.expectEqual(1, result.total_matches);
    try testing.expectEqual(1, result.results[0].score);
    const snippet = result.results[0].snippets[0];
    try testing.expect(std.mem.find(u8, snippet, "STRA\u{df}E \u{416}\u{423}\u{41a}") != null);
    try testing.expect(std.mem.startsWith(u8, snippet, "…\u{e9}") and std.mem.endsWith(u8, snippet, "\u{e9}…"));
    const chars = try std.unicode.utf8CountCodepoints(snippet);
    try testing.expect(chars > 180 and chars <= 202);
}

test "since is inclusive and spans count back from now" {
    var f: Fixture = try .init(&.{ .{ "a.md", "" }, .{ "b.md", "" }, .{ "c.md", "" } });
    defer f.deinit();
    const result = try operations.recentChanges(io, f.arena(), f.store(), .{
        .since = "1h",
        .now = 3602 * std.time.ns_per_s,
    }, &f.diagnostic);
    try testing.expectEqualStrings("1970-01-01T00:00:02+00:00", result.since.?);
    try testing.expectEqual(2, result.total);
    try testing.expectEqualStrings("c.md", result.results[0].path);
    try testing.expectEqualStrings("b.md", result.results[1].path);
}

test "now defaults to the clock" {
    var f: Fixture = try .init(&.{.{ "a.md", "" }});
    defer f.deinit();
    const result = try operations.recentChanges(io, f.arena(), f.store(), .{ .since = "1h" }, &f.diagnostic);
    try testing.expectEqual(0, result.total);
    try testing.expect(std.mem.order(u8, result.since.?, "2026") == .gt);
}

test "content is stored exactly as given" {
    var f: Fixture = try .init(&.{});
    defer f.deinit();
    const content = "---\r\ntitle: x\r\n---\r\n\r\n body \xff\r\n\n";
    const written = try operations.writeNote(io, f.arena(), f.store(), .{ .path = "a/b.md", .content = content }, &f.diagnostic);
    try testing.expect(written.created);
    const stored = try f.store().storage.read(io, f.arena(), "a/b.md");
    try testing.expectEqualStrings(content, stored.bytes);
    try testing.expectEqualStrings(stored.version.slice(), written.version);
}

test "a conflict carries the current version and changes nothing" {
    var f: Fixture = try .init(&.{.{ "a.md", "kept" }});
    defer f.deinit();
    const current: storage.Version = .ofContent("kept");
    const too_long: [storage.Version.max_len + 1]u8 = @splat('v');
    for ([_][]const u8{ "stale", "", &too_long }) |version| {
        f.diagnostic = .{};
        try testing.expectError(error.VersionConflict, operations.writeNote(io, f.arena(), f.store(), .{
            .path = "a.md",
            .content = "lost",
            .expected_version = version,
        }, &f.diagnostic));
        try testing.expect(f.diagnostic.current_version.?.eql(current));

        f.diagnostic = .{};
        try testing.expectError(error.VersionConflict, operations.deleteNote(io, f.arena(), f.store(), .{
            .path = "a.md",
            .expected_version = version,
        }, &f.diagnostic));
        try testing.expect(f.diagnostic.current_version.?.eql(current));
    }
    try testing.expectEqualStrings("kept", (try f.store().storage.read(io, f.arena(), "a.md")).bytes);

    f.diagnostic = .{};
    try testing.expectError(error.VersionConflict, operations.writeNote(io, f.arena(), f.store(), .{
        .path = "gone.md",
        .content = "x",
        .expected_version = current.slice(),
    }, &f.diagnostic));
    try testing.expectEqual(null, f.diagnostic.current_version);
}

test "a read-only store refuses writes and still reads" {
    var f: Fixture = try .init(&.{.{ "a.md", "kept" }});
    defer f.deinit();
    var store = f.store();
    store.read_only = true;
    try testing.expectError(error.ReadOnly, operations.writeNote(io, f.arena(), store, .{ .path = "a.md", .content = "x" }, &f.diagnostic));
    try testing.expectError(error.ReadOnly, operations.deleteNote(io, f.arena(), store, .{ .path = "a.md" }, &f.diagnostic));
    try f.expectMessage("the store is read-only; notes cannot be written or deleted", error.ReadOnly);
    const note = try operations.getNote(io, f.arena(), store, .{ .path = "a" }, &f.diagnostic);
    try testing.expectEqualStrings("kept", note.body);
}

test "only keys ending in .md can be written" {
    var f: Fixture = try .init(&.{});
    defer f.deinit();
    for ([_][]const u8{ "a", "a.MD", "a.md/", "a.md/b", ".md", "a/.b.md" }, 0..) |path, i| {
        const result = operations.writeNote(io, f.arena(), f.store(), .{ .path = path, .content = "" }, &f.diagnostic);
        // A trailing slash is dropped, like everywhere else.
        if (i == 2) _ = try result else try testing.expectError(error.InvalidPath, result);
    }
    // Only its first segment is a drive letter, so only the store can refuse it.
    try testing.expectError(error.InvalidPath, operations.writeNote(io, f.arena(), f.store(), .{ .path = "./C:/a.md", .content = "" }, &f.diagnostic));
    try f.expectMessage("invalid path: './C:/a.md' (the store cannot hold a note with this path)", error.InvalidPath);
}

test "the disk backend works through the same operations" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var f: Fixture = try .init(&.{});
    defer f.deinit();
    var disk = try storage.Disk.openIn(io, tmp.dir, ".");
    defer disk.close(io);
    const store: Store = .{ .storage = disk.storage() };

    _ = try operations.writeNote(io, f.arena(), store, .{ .path = "a.md", .content = "one" }, &f.diagnostic);
    _ = try operations.writeNote(io, f.arena(), store, .{ .path = "sub/b.md", .content = "see [[a]]" }, &f.diagnostic);
    const links = try operations.backlinks(io, f.arena(), store, .{ .path = "a" }, &f.diagnostic);
    try testing.expectEqual(1, links.count);
    try testing.expectEqualStrings("sub/b.md", links.results[0].path);
    _ = try operations.deleteNote(io, f.arena(), store, .{ .path = "a.md" }, &f.diagnostic);
    const report = try operations.linkReport(io, f.arena(), store, .{}, &f.diagnostic);
    try testing.expectEqual(1, report.counts.unresolved);
}

/// Passes everything on to a memory store, except reads of `bad.md`.
const Faulty = struct {
    inner: storage.Storage,
    failure: storage.Error,

    fn interface(faulty: *Faulty) storage.Storage {
        return .{ .ptr = faulty, .vtable = &.{ .read = read, .write = write, .delete = delete, .list = list } };
    }

    fn read(ptr: *anyopaque, i: Io, gpa: Allocator, key: []const u8) storage.Error!storage.ReadResult {
        const faulty: *Faulty = @ptrCast(@alignCast(ptr));
        if (std.mem.eql(u8, key, "bad.md")) return faulty.failure;
        return faulty.inner.read(i, gpa, key);
    }

    fn write(ptr: *anyopaque, i: Io, key: []const u8, bytes: []const u8, expected: storage.Expected) storage.Error!storage.Version {
        const faulty: *Faulty = @ptrCast(@alignCast(ptr));
        return faulty.inner.write(i, key, bytes, expected);
    }

    fn delete(ptr: *anyopaque, i: Io, key: []const u8, expected: storage.Expected) storage.Error!void {
        const faulty: *Faulty = @ptrCast(@alignCast(ptr));
        return faulty.inner.delete(i, key, expected);
    }

    fn list(ptr: *anyopaque, i: Io, gpa: Allocator, prefix: []const u8) storage.Error!storage.Iterator {
        const faulty: *Faulty = @ptrCast(@alignCast(ptr));
        return faulty.inner.list(i, gpa, prefix);
    }
};

test "a note that cannot be read is left out, but a failing store is an error" {
    var f: Fixture = try .init(&.{ .{ "bad.md", "" }, .{ "good.md", "" } });
    defer f.deinit();
    var faulty: Faulty = .{ .inner = f.memory.storage(), .failure = error.NotFound };
    const store: Store = .{ .storage = faulty.interface() };
    for ([_]storage.Error{ error.NotFound, error.AccessDenied, error.EscapesRoot }) |failure| {
        faulty.failure = failure;
        const listing = try operations.browse(io, f.arena(), store, .{}, &f.diagnostic);
        try testing.expectEqual(1, listing.notes.len);
        try testing.expectEqualStrings("good.md", listing.notes[0].path);
    }
    faulty.failure = error.IoFailure;
    try testing.expectError(error.StoreFailure, operations.browse(io, f.arena(), store, .{}, &f.diagnostic));
}

fn runEverything(gpa: Allocator, store: Store) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diagnostic: Diagnostic = .{};
    _ = try operations.browse(io, arena, store, .{ .depth = 3 }, &diagnostic);
    _ = try operations.getNote(io, arena, store, .{ .path = "a", .section = "Top" }, &diagnostic);
    _ = try operations.getNotes(io, arena, store, .{ .path = "" }, &diagnostic);
    _ = try operations.getOutline(io, arena, store, .{ .path = "a" }, &diagnostic);
    _ = try operations.search(io, arena, store, .{ .query = "word" }, &diagnostic);
    _ = try operations.searchMeta(io, arena, store, .{ .field = "k", .value = "v" }, &diagnostic);
    _ = try operations.backlinks(io, arena, store, .{ .path = "a" }, &diagnostic);
    _ = try operations.linkReport(io, arena, store, .{}, &diagnostic);
    _ = try operations.recentChanges(io, arena, store, .{ .since = "2020-01-01" }, &diagnostic);
    _ = operations.getNote(io, arena, store, .{ .path = "nope" }, &diagnostic) catch |err| switch (err) {
        error.NoteNotFound => {},
        else => return err,
    };
}

test "operations survive allocation failure" {
    var f: Fixture = try .init(&.{
        .{ "a.md", "---\nk: v\n---\n# Top\n\nword [[b]] [[c]] [[none]]\n" },
        .{ "s/b.md", "word [[a]]" },
        .{ "t/b.md", "" },
    });
    defer f.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, runEverything, .{f.store()});
}
