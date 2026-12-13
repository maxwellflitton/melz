//! Changing notes: `write_note` and `delete_note`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const storage = @import("../storage/root.zig");
const errors = @import("errors.zig");
const paths = @import("paths.zig");
const Store = @import("Store.zig");
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;

pub const WriteNoteArgs = struct {
    /// Must end in `.md`.
    path: []const u8,
    /// Stored exactly as given.
    content: []const u8,
    /// Write only if the note is at this version. Null to write regardless.
    expected_version: ?[]const u8 = null,
};

pub const WriteNoteResult = struct {
    path: []const u8,
    version: []const u8,
    /// Whether the note is new.
    created: bool,
};

/// Creates or replaces a note. On `error.VersionConflict` the diagnostic
/// carries the version the note is at.
pub fn writeNote(io: Io, arena: Allocator, store: Store, args: WriteNoteArgs, diagnostic: *Diagnostic) Error!WriteNoteResult {
    if (store.read_only) return error.ReadOnly;
    const target: Target = .{
        .key = try noteKey(arena, args.path, diagnostic),
        .raw = args.path,
        .expected_version = args.expected_version,
    };

    var created = false;
    const written = if (args.expected_version) |expected|
        store.storage.write(io, target.key, args.content, .{
            .version = storage.Version.fromSlice(expected) catch
                return target.explain(io, arena, store, error.VersionConflict, diagnostic),
        })
    else written: {
        // Trying to create it first is how we learn whether it is new.
        if (store.storage.write(io, target.key, args.content, .must_not_exist)) |version| {
            created = true;
            break :written version;
        } else |err| switch (err) {
            error.VersionConflict => break :written store.storage.write(io, target.key, args.content, .any),
            else => break :written err,
        }
    };
    const version = written catch |err| return target.explain(io, arena, store, err, diagnostic);
    return .{ .path = target.key, .version = try arena.dupe(u8, version.slice()), .created = created };
}

pub const DeleteNoteArgs = struct {
    /// Must end in `.md`.
    path: []const u8,
    /// Delete only if the note is at this version. Null to delete regardless.
    expected_version: ?[]const u8 = null,
};

pub const DeleteNoteResult = struct {
    path: []const u8,
    deleted: bool = true,
};

/// Deletes a note. On `error.VersionConflict` the diagnostic carries the
/// version the note is at. A missing note is `error.NoteNotFound`, whatever
/// version was expected.
pub fn deleteNote(io: Io, arena: Allocator, store: Store, args: DeleteNoteArgs, diagnostic: *Diagnostic) Error!DeleteNoteResult {
    if (store.read_only) return error.ReadOnly;
    const target: Target = .{
        .key = try noteKey(arena, args.path, diagnostic),
        .raw = args.path,
        .expected_version = args.expected_version,
        .must_exist = true,
    };
    const expected: storage.Expected = if (args.expected_version) |version|
        .{ .version = storage.Version.fromSlice(version) catch
            return target.explain(io, arena, store, error.VersionConflict, diagnostic) }
    else
        .any;
    store.storage.delete(io, target.key, expected) catch |err|
        return target.explain(io, arena, store, err, diagnostic);
    return .{ .path = target.key };
}

fn noteKey(arena: Allocator, raw: []const u8, diagnostic: *Diagnostic) Error![]const u8 {
    const reason = switch (try paths.normalise(arena, raw)) {
        .refused => |reason| reason,
        .path => |path| if (paths.isNote(path)) return path else "a note path must end in .md",
    };
    return invalidPath(arena, raw, reason, diagnostic);
}

fn invalidPath(arena: Allocator, raw: []const u8, reason: []const u8, diagnostic: *Diagnostic) Error {
    return diagnostic.fail(arena, error.InvalidPath, "invalid path: {f} ({s})", .{ paths.quoted(raw), reason });
}

/// The note being changed, for explaining why it could not be.
const Target = struct {
    key: []const u8,
    /// The path as the caller wrote it.
    raw: []const u8,
    expected_version: ?[]const u8,
    /// A missing note is the reason for the failure, rather than a conflict.
    must_exist: bool = false,

    fn explain(target: Target, io: Io, arena: Allocator, store: Store, err: storage.Error, diagnostic: *Diagnostic) Error {
        switch (err) {
            error.VersionConflict => {},
            error.NotFound => return target.notFound(arena, diagnostic),
            error.InvalidKey => return invalidPath(arena, target.raw, "the store cannot hold a note with this path", diagnostic),
            error.EscapesRoot => return invalidPath(
                arena,
                target.raw,
                try std.fmt.allocPrint(arena, "path escapes the vault: {f}", .{paths.quoted(target.raw)}),
                diagnostic,
            ),
            else => return errors.fromStorage(err),
        }

        const current = store.storage.read(io, arena, target.key) catch |read_err| switch (read_err) {
            error.NotFound => return if (target.must_exist)
                target.notFound(arena, diagnostic)
            else
                diagnostic.fail(arena, error.VersionConflict, "version conflict: {s} does not exist; omit expected_version to create it", .{target.key}),
            else => return errors.fromStorage(read_err),
        };
        diagnostic.current_version = current.version;
        return diagnostic.fail(arena, error.VersionConflict, "version conflict: {s} is at version {s}, not {s}; read the note again and retry", .{
            target.key, current.version.slice(), target.expected_version orelse "the one expected",
        });
    }

    fn notFound(target: Target, arena: Allocator, diagnostic: *Diagnostic) Error {
        return diagnostic.fail(arena, error.NoteNotFound, "note not found: {s}", .{target.raw});
    }
};
