//! An open store: a storage backend, the read-only flag, and the mutex that
//! `handle` holds for the length of each call.
//!
//! A store is opened from a JSON object. Its shape is the public contract of
//! every wrapper, and `config` in the conformance cases is passed here as is:
//!
//!     {"backend": "disk", "root": "/path/to/vault", "read_only": false}
//!
//!     {"backend": "memory", "read_only": false, "notes": [
//!       {"key": "a.md", "body": "# A\n", "modified": 1700000000000000000}]}
//!
//! | Field | | |
//! |---|---|---|
//! | `backend` | required | `"disk"` or `"memory"` |
//! | `root` | required for disk | an existing directory; a relative path starts at the working directory |
//! | `notes` | required for memory | the notes to start with, possibly none; `modified` is in nanoseconds since the Unix epoch |
//! | `read_only` | optional, `false` | refuse writes, and hide the tools that write |
//!
//! Any other field is an error, so that a misspelt `read_only` cannot leave a
//! store writable.
const Store = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = std.json;
const storage = @import("../storage/root.zig");
const operations = @import("../operations/root.zig");

gpa: Allocator,
mutex: Io.Mutex,
backend: Backend,
read_only: bool,

/// False where there is no file system, as in WebAssembly without WASI. There
/// "disk" is an unknown backend.
const has_disk = builtin.os.tag != .freestanding;

const Backend = union(enum) {
    disk: if (has_disk) storage.Disk else noreturn,
    memory: storage.Memory,
};

pub const OpenError = error{
    /// The config is not JSON, or a field is missing, unknown or malformed.
    InvalidConfig,
    /// The root does not exist or is not a directory.
    RootNotFound,
    AccessDenied,
    /// Any other failure to open the backend.
    OpenFailure,
} || Allocator.Error || Io.Cancelable;

/// Says why a store could not be opened.
pub const Diagnostic = struct {
    /// Allocated with the arena given to the call that failed. Null if it
    /// succeeded, ran out of memory or was canceled.
    message: ?[]const u8 = null,

    fn fail(
        diagnostic: *Diagnostic,
        arena: Allocator,
        err: OpenError,
        comptime format: []const u8,
        args: anytype,
    ) OpenError {
        diagnostic.message = try std.fmt.allocPrint(arena, format, args);
        return err;
    }
};

/// The config, parsed. Callers that have no JSON can fill it in directly.
pub const Config = struct {
    backend: union(enum) {
        disk: struct { root: []const u8 },
        memory: struct { notes: []const storage.Memory.Seed },
    },
    read_only: bool = false,

    /// The result is allocated in `arena` and may also point into `bytes`.
    pub fn parse(arena: Allocator, bytes: []const u8, diagnostic: *Diagnostic) OpenError!Config {
        const value = json.parseFromSliceLeaky(json.Value, arena, bytes, .{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DuplicateField => return diagnostic.fail(arena, error.InvalidConfig, "invalid config: a field is repeated", .{}),
            else => return diagnostic.fail(arena, error.InvalidConfig, "invalid config: not valid JSON", .{}),
        };
        const fields: Fields = try .init(arena, value, "config", diagnostic);

        const backend = try fields.string("backend");
        const read_only = if (fields.object.get("read_only")) |flag| switch (flag) {
            .bool => |b| b,
            else => return fields.wrongType("read_only", "a boolean"),
        } else false;

        if (has_disk and std.mem.eql(u8, backend, "disk")) {
            try fields.allowOnly(&.{ "backend", "root", "read_only" });
            return .{ .backend = .{ .disk = .{ .root = try fields.string("root") } }, .read_only = read_only };
        }
        if (std.mem.eql(u8, backend, "memory")) {
            try fields.allowOnly(&.{ "backend", "notes", "read_only" });
            const notes = switch (try fields.required("notes")) {
                .array => |array| array.items,
                else => return fields.wrongType("notes", "an array"),
            };
            const seeds = try arena.alloc(storage.Memory.Seed, notes.len);
            for (seeds, notes, 0..) |*seed, note, i| {
                const name = try std.fmt.allocPrint(arena, "notes[{d}]", .{i});
                const note_fields: Fields = try .init(arena, note, name, diagnostic);
                try note_fields.allowOnly(&.{ "key", "body", "modified" });
                seed.* = .{
                    .key = try note_fields.string("key"),
                    .body = try note_fields.string("body"),
                    .modified = switch (try note_fields.required("modified")) {
                        .integer => |nanoseconds| nanoseconds,
                        else => return note_fields.wrongType("modified", "a 64-bit integer"),
                    },
                };
            }
            return .{ .backend = .{ .memory = .{ .notes = seeds } }, .read_only = read_only };
        }
        return diagnostic.fail(
            arena,
            error.InvalidConfig,
            "unknown backend: \"{s}\"; use " ++ (if (has_disk) "\"disk\" or " else "") ++ "\"memory\"",
            .{backend},
        );
    }
};

/// Reads the members of one object of the config.
const Fields = struct {
    arena: Allocator,
    object: json.ObjectMap,
    /// What the object is called in messages.
    name: []const u8,
    diagnostic: *Diagnostic,

    fn init(arena: Allocator, value: json.Value, name: []const u8, diagnostic: *Diagnostic) OpenError!Fields {
        if (value != .object)
            return diagnostic.fail(arena, error.InvalidConfig, "invalid config: {s} must be an object", .{name});
        return .{ .arena = arena, .object = value.object, .name = name, .diagnostic = diagnostic };
    }

    fn required(fields: Fields, field: []const u8) OpenError!json.Value {
        return fields.object.get(field) orelse fields.fail("`{s}` is required", .{field});
    }

    fn string(fields: Fields, field: []const u8) OpenError![]const u8 {
        return switch (try fields.required(field)) {
            .string => |s| s,
            else => fields.wrongType(field, "a string"),
        };
    }

    fn wrongType(fields: Fields, field: []const u8, expected: []const u8) OpenError {
        return fields.fail("`{s}` must be {s}", .{ field, expected });
    }

    fn allowOnly(fields: Fields, allowed: []const []const u8) OpenError!void {
        for (fields.object.keys()) |field| {
            for (allowed) |name| {
                if (std.mem.eql(u8, name, field)) break;
            } else return fields.fail("unknown field `{s}`", .{field});
        }
    }

    fn fail(fields: Fields, comptime format: []const u8, args: anytype) OpenError {
        const reason = try std.fmt.allocPrint(fields.arena, format, args);
        return fields.diagnostic.fail(fields.arena, error.InvalidConfig, "invalid {s}: {s}", .{ fields.name, reason });
    }
};

/// Opens a store, to be closed with `close`. `gpa` must last as long as the
/// store; `config` need not. If this fails, `diagnostic` has an explanation,
/// allocated in `arena`.
pub fn open(io: Io, gpa: Allocator, arena: Allocator, config: Config, diagnostic: *Diagnostic) OpenError!*Store {
    // On the heap, because the storage interface points into it.
    const store = try gpa.create(Store);
    errdefer gpa.destroy(store);
    store.* = .{
        .gpa = gpa,
        .mutex = .init,
        .read_only = config.read_only,
        .backend = switch (config.backend) {
            .disk => |disk| if (has_disk)
                .{ .disk = try openDisk(io, arena, disk.root, diagnostic) }
            else
                return diagnostic.fail(arena, error.InvalidConfig, "unknown backend: \"disk\"", .{}),
            .memory => |memory| .{ .memory = try openMemory(gpa, arena, memory.notes, diagnostic) },
        },
    };
    return store;
}

fn openDisk(io: Io, arena: Allocator, root: []const u8, diagnostic: *Diagnostic) OpenError!storage.Disk {
    if (root.len == 0 or std.mem.findScalar(u8, root, 0) != null)
        return diagnostic.fail(arena, error.InvalidConfig, "invalid config: `root` is not a path", .{});
    return storage.Disk.open(io, root) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        error.NotFound => diagnostic.fail(arena, error.RootNotFound, "root does not exist: {s}", .{root}),
        error.PathConflict => diagnostic.fail(arena, error.RootNotFound, "root is not a directory: {s}", .{root}),
        error.InvalidKey => diagnostic.fail(arena, error.InvalidConfig, "invalid config: `root` is not a path: {s}", .{root}),
        error.AccessDenied => diagnostic.fail(arena, error.AccessDenied, "access to root denied: {s}", .{root}),
        else => diagnostic.fail(arena, error.OpenFailure, "root could not be opened: {s}", .{root}),
    };
}

fn openMemory(
    gpa: Allocator,
    arena: Allocator,
    notes: []const storage.Memory.Seed,
    diagnostic: *Diagnostic,
) OpenError!storage.Memory {
    return storage.Memory.initPopulated(gpa, notes) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidKey => diagnostic.fail(arena, error.InvalidConfig, "invalid config: a key in `notes` is not a valid path", .{}),
        error.DuplicateKey => diagnostic.fail(arena, error.InvalidConfig, "invalid config: a key in `notes` is repeated", .{}),
    };
}

/// Frees the store. No call may be in progress.
pub fn close(store: *Store, io: Io) void {
    switch (store.backend) {
        .disk => |*disk| if (has_disk) disk.close(io),
        .memory => |*memory| memory.deinit(),
    }
    const gpa = store.gpa;
    gpa.destroy(store);
}

/// The store as the operations see it.
pub fn view(store: *Store) operations.Store {
    return .{
        .storage = switch (store.backend) {
            .disk => |*disk| if (has_disk) disk.storage() else unreachable,
            .memory => |*memory| memory.storage(),
        },
        .read_only = store.read_only,
    };
}
