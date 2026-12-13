//! The behaviour every backend must share, exercised through the interface.
//! Test code only. Each case is given its own empty store.
const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const Storage = @import("Storage.zig");
const Version = Storage.Version;

const io = testing.io;
const gpa = testing.allocator;

pub const Case = struct { name: []const u8, func: fn (Storage) anyerror!void };

pub const cases = [_]Case{
    .{ .name = "write then read", .func = writeThenRead },
    .{ .name = "content is stored exactly", .func = exactContent },
    .{ .name = "missing key", .func = missingKey },
    .{ .name = "compare and swap", .func = compareAndSwap },
    .{ .name = "must_not_exist", .func = mustNotExist },
    .{ .name = "delete", .func = deleteNote },
    .{ .name = "list order and prefix", .func = listOrderAndPrefix },
    .{ .name = "list is a snapshot of metadata", .func = listMetadata },
    .{ .name = "invalid keys", .func = invalidKeys },
    .{ .name = "concurrent increments", .func = concurrentIncrements },
};

pub fn run(comptime case: Case, s: Storage) !void {
    errdefer std.debug.print("storage suite case failed: {s}\n", .{case.name});
    try case.func(s);
}

fn expectNote(s: Storage, key: []const u8, body: []const u8) !void {
    var note = try s.read(io, gpa, key);
    defer note.deinit(gpa);
    try testing.expectEqualStrings(body, note.bytes);
}

fn expectKeys(s: Storage, prefix: []const u8, expected: []const []const u8) !void {
    const it = try s.list(io, gpa, prefix);
    defer it.deinit(io);
    for (expected) |key| {
        const entry = (try it.next(io)) orelse return error.TestMissingKey;
        try testing.expectEqualStrings(key, entry.key);
    }
    try testing.expectEqual(null, try it.next(io));
    try testing.expectEqual(null, try it.next(io));
}

fn writeThenRead(s: Storage) !void {
    const written = try s.write(io, "projects/deep/comb.md", "# Comb\n", .any);
    {
        var note = try s.read(io, gpa, "projects/deep/comb.md");
        defer note.deinit(gpa);
        try testing.expectEqualStrings("# Comb\n", note.bytes);
        try testing.expect(note.version.eql(written));
    }
    const replaced = try s.write(io, "projects/deep/comb.md", "shorter", .any);
    try testing.expect(!replaced.eql(written));
    try expectNote(s, "projects/deep/comb.md", "shorter");
}

fn exactContent(s: Storage) !void {
    _ = try s.write(io, "empty.md", "", .any);
    try expectNote(s, "empty.md", "");
    _ = try s.write(io, "bytes.md", "a\r\nb\x00\xff\n\n", .any);
    try expectNote(s, "bytes.md", "a\r\nb\x00\xff\n\n");

    const big = try gpa.alloc(u8, 300_000);
    defer gpa.free(big);
    for (big, 0..) |*byte, i| byte.* = @truncate(i *% 31);
    const version = try s.write(io, "big.md", big, .any);
    try expectNote(s, "big.md", big);
    _ = try s.write(io, "big.md", "small", .{ .version = version });
    try expectNote(s, "big.md", "small");
}

fn missingKey(s: Storage) !void {
    _ = try s.write(io, "folder/a.md", "a", .any);
    try testing.expectError(error.NotFound, s.read(io, gpa, "nope.md"));
    try testing.expectError(error.NotFound, s.read(io, gpa, "no/such/folder.md"));
    // A folder is not a note, and neither is something beneath a note.
    try testing.expectError(error.NotFound, s.read(io, gpa, "folder"));
    try testing.expectError(error.NotFound, s.read(io, gpa, "folder/a.md/b.md"));
    for ([_]Storage.Expected{ .any, .must_not_exist, .{ .version = .ofContent("a") } }) |expected| {
        try testing.expectError(error.NotFound, s.delete(io, "nope.md", expected));
        try testing.expectError(error.NotFound, s.delete(io, "no/such/folder.md", expected));
        try testing.expectError(error.NotFound, s.delete(io, "folder", expected));
    }
}

fn compareAndSwap(s: Storage) !void {
    const one = try s.write(io, "a.md", "one", .must_not_exist);
    const two = try s.write(io, "a.md", "two", .{ .version = one });
    try testing.expectError(error.VersionConflict, s.write(io, "a.md", "three", .{ .version = one }));
    try expectNote(s, "a.md", "two");
    _ = try s.write(io, "a.md", "three", .{ .version = two });
    try expectNote(s, "a.md", "three");

    // A version can never match a key that is not there.
    try testing.expectError(error.VersionConflict, s.write(io, "x/b.md", "b", .{ .version = one }));
    try testing.expectError(error.NotFound, s.read(io, gpa, "x/b.md"));
}

fn mustNotExist(s: Storage) !void {
    _ = try s.write(io, "a.md", "one", .must_not_exist);
    try testing.expectError(error.VersionConflict, s.write(io, "a.md", "two", .must_not_exist));
    // Not even when the content is the same.
    try testing.expectError(error.VersionConflict, s.write(io, "a.md", "one", .must_not_exist));
    try expectNote(s, "a.md", "one");
    try s.delete(io, "a.md", .any);
    _ = try s.write(io, "a.md", "again", .must_not_exist);
    try expectNote(s, "a.md", "again");
}

fn deleteNote(s: Storage) !void {
    const one = try s.write(io, "d/a.md", "one", .any);
    const two = try s.write(io, "d/a.md", "two", .any);
    _ = try s.write(io, "d/b.md", "b", .any);
    try testing.expectError(error.VersionConflict, s.delete(io, "d/a.md", .{ .version = one }));
    try testing.expectError(error.VersionConflict, s.delete(io, "d/a.md", .must_not_exist));
    try expectNote(s, "d/a.md", "two");
    try s.delete(io, "d/a.md", .{ .version = two });
    try testing.expectError(error.NotFound, s.read(io, gpa, "d/a.md"));
    try s.delete(io, "d/b.md", .any);
    try expectKeys(s, "", &.{});
}

fn listOrderAndPrefix(s: Storage) !void {
    try expectKeys(s, "", &.{});
    // "a-b.md" sorts before "a/b.md" ('-' < '/'), which a naive depth-first
    // walk gets wrong.
    for ([_][]const u8{ "b.md", "a/z.md", "a/b.md", "a-b.md", "a.md", "a/c/d.md", "Z.md", "notes.txt" }) |key|
        _ = try s.write(io, key, key, .any);

    try expectKeys(s, "", &.{ "Z.md", "a-b.md", "a.md", "a/b.md", "a/c/d.md", "a/z.md", "b.md", "notes.txt" });
    try expectKeys(s, "a/", &.{ "a/b.md", "a/c/d.md", "a/z.md" });
    try expectKeys(s, "a", &.{ "a-b.md", "a.md", "a/b.md", "a/c/d.md", "a/z.md" });
    try expectKeys(s, "a/c/d", &.{"a/c/d.md"});
    try expectKeys(s, "a/c/d.md", &.{"a/c/d.md"});
    for ([_][]const u8{ "zzz", "a/c/d.md/", "/", "../", "./" }) |prefix| try expectKeys(s, prefix, &.{});
}

fn listMetadata(s: Storage) !void {
    _ = try s.write(io, "a.md", "12345", .any);
    const it = try s.list(io, gpa, "");
    defer it.deinit(io);
    // Later changes do not disturb a list already taken.
    var note = try s.read(io, gpa, "a.md");
    defer note.deinit(gpa);
    try s.delete(io, "a.md", .any);

    const entry = (try it.next(io)).?;
    try testing.expectEqual(5, entry.size);
    try testing.expectEqual(note.modified, entry.modified);
    try testing.expect(entry.modified > 0);
}

fn invalidKeys(s: Storage) !void {
    for ([_][]const u8{ "", "/a.md", "../a.md", "a/../b.md", "./a.md", "a//b.md", "a/", "a\\b.md", "a\x00.md", "C:/a.md" }) |key| {
        try testing.expectError(error.InvalidKey, s.read(io, gpa, key));
        try testing.expectError(error.InvalidKey, s.write(io, key, "x", .any));
        try testing.expectError(error.InvalidKey, s.delete(io, key, .any));
    }
    try expectKeys(s, "", &.{});
}

const workers = 4;
const increments = 10;

fn concurrentIncrements(s: Storage) !void {
    _ = try s.write(io, "n.md", "0", .any);
    var failed: std.atomic.Value(bool) = .init(false);
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..workers) |_| group.concurrent(io, incrementWorker, .{ s, &failed }) catch |err| switch (err) {
        error.ConcurrencyUnavailable => return, // Single-threaded target.
    };
    try group.await(io);
    try testing.expect(!failed.load(.monotonic));
    try expectNote(s, "n.md", std.fmt.comptimePrint("{d}", .{workers * increments}));
}

fn incrementWorker(s: Storage, failed: *std.atomic.Value(bool)) void {
    for (0..increments) |_| increment(s) catch |err| {
        std.debug.print("increment: {t}\n", .{err});
        failed.store(true, .monotonic);
        return;
    };
}

/// Only correct if checking the version and writing are one step.
fn increment(s: Storage) !void {
    while (true) {
        var note = try s.read(io, gpa, "n.md");
        defer note.deinit(gpa);
        const n = try std.fmt.parseInt(u32, note.bytes, 10);
        var buffer: [16]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "{d}", .{n + 1});
        _ = s.write(io, "n.md", text, .{ .version = note.version }) catch |err| switch (err) {
            error.VersionConflict => continue,
            else => return err,
        };
        return;
    }
}
