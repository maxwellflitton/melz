//! In-memory backend. Fully deterministic: it never looks at a clock.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Storage = @import("Storage.zig");
const Snapshot = @import("Snapshot.zig");
const Error = Storage.Error;
const Version = Storage.Version;

/// Versions are content hashes (`Version.ofContent`), the same as on disk.
///
/// Each write is stamped with `next_modified`, which then goes up by one. It
/// starts one past the newest seeded note, so anything written is newer than
/// everything seeded. Set it to choose the stamp of the next write.
pub const Memory = struct {
    gpa: Allocator,
    mutex: Io.Mutex,
    notes: std.StringHashMapUnmanaged(Note),
    next_modified: i64,

    const Note = struct {
        bytes: []u8,
        version: Version,
        modified: i64,
    };

    /// A note to create the store with.
    pub const Seed = struct {
        key: []const u8,
        body: []const u8,
        /// Nanoseconds since the Unix epoch.
        modified: i64,
    };

    pub const InitError = Allocator.Error || error{ InvalidKey, DuplicateKey };

    /// `gpa` holds the notes and is only used while the store's mutex is held.
    pub fn init(gpa: Allocator) Memory {
        return .{ .gpa = gpa, .mutex = .init, .notes = .empty, .next_modified = 1 };
    }

    /// A store already holding copies of `seeds`.
    pub fn initPopulated(gpa: Allocator, seeds: []const Seed) InitError!Memory {
        var memory: Memory = .init(gpa);
        errdefer memory.deinit();
        for (seeds) |seed| {
            try Storage.validateKey(seed.key);
            if (memory.notes.contains(seed.key)) return error.DuplicateKey;
            _ = try memory.put(seed.key, seed.body, seed.modified);
            memory.next_modified = @max(memory.next_modified, seed.modified +| 1);
        }
        return memory;
    }

    pub fn deinit(memory: *Memory) void {
        var it = memory.notes.iterator();
        while (it.next()) |item| {
            memory.gpa.free(item.key_ptr.*);
            memory.gpa.free(item.value_ptr.bytes);
        }
        memory.notes.deinit(memory.gpa);
        memory.* = undefined;
    }

    /// The returned interface points at `memory`, which must not move.
    pub fn storage(memory: *Memory) Storage {
        return .{ .ptr = memory, .vtable = &.{
            .read = read,
            .write = write,
            .delete = delete,
            .list = list,
        } };
    }

    /// Either stores the note completely or changes nothing.
    fn put(memory: *Memory, key: []const u8, bytes: []const u8, modified: i64) Allocator.Error!Version {
        const gpa = memory.gpa;
        const note: Note = .{
            .bytes = try gpa.dupe(u8, bytes),
            .version = .ofContent(bytes),
            .modified = modified,
        };
        errdefer gpa.free(note.bytes);

        if (memory.notes.getPtr(key)) |existing| {
            gpa.free(existing.bytes);
            existing.* = note;
        } else {
            const owned_key = try gpa.dupe(u8, key);
            errdefer gpa.free(owned_key);
            try memory.notes.putNoClobber(gpa, owned_key, note);
        }
        return note.version;
    }

    fn read(ptr: *anyopaque, io: Io, gpa: Allocator, key: []const u8) Error!Storage.ReadResult {
        const memory: *Memory = @ptrCast(@alignCast(ptr));
        try memory.mutex.lock(io);
        defer memory.mutex.unlock(io);

        const note = memory.notes.get(key) orelse return error.NotFound;
        return .{
            .bytes = try gpa.dupe(u8, note.bytes),
            .version = note.version,
            .modified = note.modified,
        };
    }

    fn write(ptr: *anyopaque, io: Io, key: []const u8, bytes: []const u8, expected: Storage.Expected) Error!Version {
        const memory: *Memory = @ptrCast(@alignCast(ptr));
        try memory.mutex.lock(io);
        defer memory.mutex.unlock(io);

        try expected.check(if (memory.notes.get(key)) |note| note.version else null);
        const version = try memory.put(key, bytes, memory.next_modified);
        memory.next_modified +|= 1;
        return version;
    }

    fn delete(ptr: *anyopaque, io: Io, key: []const u8, expected: Storage.Expected) Error!void {
        const memory: *Memory = @ptrCast(@alignCast(ptr));
        try memory.mutex.lock(io);
        defer memory.mutex.unlock(io);

        const note = memory.notes.get(key) orelse return error.NotFound;
        try expected.check(note.version);
        const removed = memory.notes.fetchRemove(key).?;
        memory.gpa.free(removed.key);
        memory.gpa.free(removed.value.bytes);
    }

    fn list(ptr: *anyopaque, io: Io, gpa: Allocator, prefix: []const u8) Error!Storage.Iterator {
        const memory: *Memory = @ptrCast(@alignCast(ptr));
        const snapshot: *Snapshot = try .create(gpa);
        errdefer snapshot.destroy();

        try memory.mutex.lock(io);
        defer memory.mutex.unlock(io);

        var it = memory.notes.iterator();
        while (it.next()) |item| {
            if (!std.mem.startsWith(u8, item.key_ptr.*, prefix)) continue;
            try snapshot.add(.{
                .key = item.key_ptr.*,
                .modified = item.value_ptr.modified,
                .size = item.value_ptr.bytes.len,
            });
        }
        return snapshot.iterator();
    }
};

const testing = std.testing;

test "memory passes the shared suite" {
    const suite = @import("suite.zig");
    inline for (suite.cases) |case| {
        var memory: Memory = .init(testing.allocator);
        defer memory.deinit();
        try suite.run(case, memory.storage());
    }
}

test "memory can be created populated, and stamps writes deterministically" {
    const io = testing.io;
    const gpa = testing.allocator;
    var memory: Memory = try .initPopulated(gpa, &.{
        .{ .key = "b.md", .body = "bee", .modified = 1700000000000000000 },
        .{ .key = "a.md", .body = "ay", .modified = 5 },
    });
    defer memory.deinit();
    const s = memory.storage();

    const it = try s.list(io, gpa, "");
    defer it.deinit(io);
    const a = (try it.next(io)).?;
    try testing.expectEqualStrings("a.md", a.key);
    try testing.expectEqual(5, a.modified);
    const b = (try it.next(io)).?;
    try testing.expectEqualStrings("b.md", b.key);
    try testing.expectEqual(1700000000000000000, b.modified);
    try testing.expectEqual(3, b.size);

    _ = try s.write(io, "a.md", "new", .any);
    _ = try s.write(io, "c.md", "new", .any);
    memory.next_modified = 42;
    _ = try s.write(io, "d.md", "new", .any);
    for ([_]struct { []const u8, i64 }{
        .{ "a.md", 1700000000000000001 },
        .{ "c.md", 1700000000000000002 },
        .{ "d.md", 42 },
    }) |expected| {
        var note = try s.read(io, gpa, expected[0]);
        defer note.deinit(gpa);
        try testing.expectEqual(expected[1], note.modified);
    }
}

test "memory refuses bad seeds" {
    const gpa = testing.allocator;
    const seed: Memory.Seed = .{ .key = "a.md", .body = "", .modified = 0 };
    try testing.expectError(error.DuplicateKey, Memory.initPopulated(gpa, &.{ seed, seed }));
    try testing.expectError(error.InvalidKey, Memory.initPopulated(gpa, &.{
        seed, .{ .key = "../a.md", .body = "", .modified = 0 },
    }));
}

fn writesAndLists(gpa: Allocator) !void {
    const io = testing.io;
    var memory: Memory = try .initPopulated(gpa, &.{.{ .key = "a.md", .body = "one", .modified = 1 }});
    defer memory.deinit();
    const s = memory.storage();
    const one: Version = .ofContent("one");
    _ = s.write(io, "a.md", "two", .{ .version = one }) catch |err| {
        // The failed write must not have touched the note.
        try testing.expectEqualStrings("one", memory.notes.get("a.md").?.bytes);
        return err;
    };
    _ = try s.write(io, "b.md", "three", .must_not_exist);
    const it = try s.list(io, gpa, "");
    defer it.deinit(io);
}

test "memory survives allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, writesAndLists, .{});
}
