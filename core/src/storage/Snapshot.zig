//! A list result gathered up front. Backends that can enumerate cheaply add
//! their entries here and hand out the iterator.
const Snapshot = @This();

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Storage = @import("Storage.zig");
const Entry = Storage.Entry;

gpa: Allocator,
/// Owns the keys and the entry list.
arena: std.heap.ArenaAllocator,
entries: std.ArrayList(Entry),
index: usize,

pub fn create(gpa: Allocator) Allocator.Error!*Snapshot {
    const snapshot = try gpa.create(Snapshot);
    snapshot.* = .{ .gpa = gpa, .arena = .init(gpa), .entries = .empty, .index = 0 };
    return snapshot;
}

pub fn destroy(snapshot: *Snapshot) void {
    const gpa = snapshot.gpa;
    snapshot.arena.deinit();
    gpa.destroy(snapshot);
}

/// Copies `entry.key`.
pub fn add(snapshot: *Snapshot, entry: Entry) Allocator.Error!void {
    const arena = snapshot.arena.allocator();
    try snapshot.entries.append(arena, .{
        .key = try arena.dupe(u8, entry.key),
        .modified = entry.modified,
        .size = entry.size,
    });
}

/// Sorts what was added. The iterator takes ownership of the snapshot.
pub fn iterator(snapshot: *Snapshot) Storage.Iterator {
    std.mem.sortUnstable(Entry, snapshot.entries.items, {}, lessThan);
    return .{ .ptr = snapshot, .vtable = &.{ .next = next, .deinit = deinit } };
}

fn lessThan(_: void, a: Entry, b: Entry) bool {
    return std.mem.lessThan(u8, a.key, b.key);
}

fn next(ptr: *anyopaque, io: Io) Storage.Error!?Entry {
    _ = io;
    const snapshot: *Snapshot = @ptrCast(@alignCast(ptr));
    if (snapshot.index == snapshot.entries.items.len) return null;
    defer snapshot.index += 1;
    return snapshot.entries.items[snapshot.index];
}

fn deinit(ptr: *anyopaque, io: Io) void {
    _ = io;
    const snapshot: *Snapshot = @ptrCast(@alignCast(ptr));
    snapshot.destroy();
}
