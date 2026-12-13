//! The notes of a store, parsed, with what is needed to find them by path and
//! by link.
const Vault = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const codec = @import("../codec/root.zig");
const storage = @import("../storage/root.zig");
const errors = @import("errors.zig");
const paths = @import("paths.zig");
const Error = errors.Error;

/// In ascending order of path.
notes: []const Note,
by_path: std.StringHashMapUnmanaged(Index),
/// The last of the paths that are the same when lower-cased.
by_lower_path: std.StringHashMapUnmanaged(Index),
/// Lower-cased file name without `.md`, to notes in ascending order of path.
by_name: std.StringHashMapUnmanaged(std.ArrayList(Index)),
/// Lower-cased alias, to notes in ascending order of path.
by_alias: std.StringHashMapUnmanaged(std.ArrayList(Index)),
/// Always has the root, under the empty path.
directories: std.StringHashMapUnmanaged(Directory),

/// Position in `notes`.
pub const Index = usize;

pub const Note = struct {
    path: []const u8,
    /// Nanoseconds since the Unix epoch.
    modified: i64,
    content: codec.Note,
};

pub const Directory = struct {
    /// Full paths, in no particular order.
    subdirectories: std.ArrayList([]const u8) = .empty,
    /// The notes directly inside, in ascending order of path.
    notes: std.ArrayList(Index) = .empty,
    /// How many notes there are at any depth.
    note_count: usize = 0,
};

/// Reads the whole store. Every operation gets its notes here, so this is the
/// one place to add a cache. Nothing is freed on its own: `arena` should be one.
///
/// A note that has gone since it was listed, or that the store will not let us
/// read, is left out. Any other failure is returned, so that a store that is
/// not working is never mistaken for one with fewer notes.
pub fn load(io: Io, arena: Allocator, store: storage.Storage) Error!Vault {
    var vault: Vault = .{
        .notes = &.{},
        .by_path = .empty,
        .by_lower_path = .empty,
        .by_name = .empty,
        .by_alias = .empty,
        .directories = .empty,
    };
    try vault.directories.put(arena, "", .{});

    var notes: std.ArrayList(Note) = .empty;
    const entries = store.list(io, arena, "") catch |err| return errors.fromStorage(err);
    defer entries.deinit(io);
    while (entries.next(io) catch |err| return errors.fromStorage(err)) |entry| {
        // A key that is not UTF-8 could be neither printed nor asked for.
        if (paths.isHidden(entry.key) or !std.unicode.utf8ValidateSlice(entry.key)) continue;
        const path = try arena.dupe(u8, entry.key);
        try vault.addDirectory(arena, paths.parent(path));
        if (!paths.isNote(path)) continue;

        const stored = store.read(io, arena, path) catch |err| switch (err) {
            error.NotFound, error.AccessDenied, error.EscapesRoot, error.InvalidKey, error.PathConflict => continue,
            else => return errors.fromStorage(err),
        };
        const content = try codec.markdown.parse(arena, path, stored.bytes);
        try vault.addNote(arena, path, content.aliases, notes.items.len);
        try notes.append(arena, .{ .path = path, .modified = stored.modified, .content = content });
    }
    vault.notes = notes.items;
    return vault;
}

/// Records a directory and those above it.
fn addDirectory(vault: *Vault, arena: Allocator, path: []const u8) Allocator.Error!void {
    if (vault.directories.contains(path)) return; // Always so for the root.
    const above = paths.parent(path);
    try vault.addDirectory(arena, above);
    try vault.directories.put(arena, path, .{});
    try vault.directories.getPtr(above).?.subdirectories.append(arena, path);
}

fn addNote(vault: *Vault, arena: Allocator, path: []const u8, aliases: []const []const u8, index: Index) Allocator.Error!void {
    try vault.by_path.put(arena, path, index);
    try vault.by_lower_path.put(arena, try codec.text.lower(arena, path), index);
    const name = try codec.text.lower(arena, paths.withoutExtension(paths.name(path)));
    const same_name = try vault.by_name.getOrPutValue(arena, name, .empty);
    try same_name.value_ptr.append(arena, index);
    for (aliases) |alias| {
        const same_alias = try vault.by_alias.getOrPutValue(arena, try codec.text.lower(arena, alias), .empty);
        // A note may list one alias twice, in different case.
        if (same_alias.value_ptr.getLastOrNull() == index) continue;
        try same_alias.value_ptr.append(arena, index);
    }

    var directory = paths.parent(path);
    try vault.directories.getPtr(directory).?.notes.append(arena, index);
    while (true) : (directory = paths.parent(directory)) {
        vault.directories.getPtr(directory).?.note_count += 1;
        if (directory.len == 0) break;
    }
}

/// Finds a note by a path from a caller, with or without `.md`.
pub fn find(vault: *const Vault, arena: Allocator, raw: []const u8) Allocator.Error!?Index {
    return switch (try paths.normalise(arena, raw)) {
        .refused => null,
        .path => |path| vault.by_path.get(path) orelse
            vault.by_path.get(try std.fmt.allocPrint(arena, "{s}.md", .{path})),
    };
}

/// The notes a link could mean if its target is a bare name: those with that
/// file name or, if there are none, with that alias. Empty for a target with a
/// `/`, which means one path and nothing else.
pub fn candidates(vault: *const Vault, arena: Allocator, target: []const u8) Allocator.Error![]const Index {
    if (std.mem.findScalar(u8, target, '/') != null) return &.{};
    const name = try codec.text.lower(arena, paths.withoutExtension(target));
    const found = vault.by_name.get(name) orelse
        vault.by_alias.get(try codec.text.lower(arena, target)) orelse return &.{};
    return found.items;
}

/// The note that a link in the note `from` leads to. Null if it is unresolved.
pub fn resolve(vault: *const Vault, arena: Allocator, target: []const u8, from: Index) Allocator.Error!?Index {
    if (std.mem.findScalar(u8, target, '/') != null) {
        const path = switch (try paths.normalise(arena, target)) {
            .refused => return null,
            .path => |path| if (paths.hasExtension(path)) path else try std.fmt.allocPrint(arena, "{s}.md", .{path}),
        };
        return vault.by_path.get(path) orelse vault.by_lower_path.get(try codec.text.lower(arena, path));
    }

    const found = try vault.candidates(arena, target);
    if (found.len == 0) return null;
    const directory = paths.parent(vault.notes[from].path);
    for (found) |candidate| {
        if (std.mem.eql(u8, paths.parent(vault.notes[candidate].path), directory)) return candidate;
    }
    var best = found[0];
    for (found[1..]) |candidate| {
        if (vault.isCloserToRoot(candidate, best)) best = candidate;
    }
    return best;
}

/// Fewest directories, then shortest. The first in order wins a tie.
fn isCloserToRoot(vault: *const Vault, a: Index, b: Index) bool {
    const left = vault.notes[a].path;
    const right = vault.notes[b].path;
    const depth_order = std.math.order(std.mem.countScalar(u8, left, '/'), std.mem.countScalar(u8, right, '/'));
    if (depth_order != .eq) return depth_order == .lt;
    return codec.text.countChars(left) < codec.text.countChars(right);
}

/// The part of the vault an operation is limited to.
pub const Scope = union(enum) {
    everything,
    /// A directory's path with a `/` after it.
    below: []const u8,
    note: Index,

    pub fn contains(scope: Scope, vault: *const Vault, index: Index) bool {
        return switch (scope) {
            .everything => true,
            .below => |prefix| std.mem.startsWith(u8, vault.notes[index].path, prefix),
            .note => |only| only == index,
        };
    }
};

/// Reads a path that may name a directory, a note, or everything.
pub fn scopeOf(vault: *const Vault, arena: Allocator, raw: []const u8, diagnostic: *errors.Diagnostic) Error!Scope {
    const path = switch (try paths.normalise(arena, raw)) {
        .refused => |reason| return diagnostic.fail(arena, error.InvalidPath, "invalid path: {f} ({s})", .{ paths.quoted(raw), reason }),
        .path => |path| path,
    };
    if (path.len == 0) return .everything;
    if (vault.directories.contains(path)) return .{ .below = try std.fmt.allocPrint(arena, "{s}/", .{path}) };
    if (try vault.find(arena, path)) |index| return .{ .note = index };
    return diagnostic.fail(arena, error.PathNotFound, "path not found: {s}", .{raw});
}
