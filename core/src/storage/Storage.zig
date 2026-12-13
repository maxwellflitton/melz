//! The storage interface: named text with compare-and-swap.
//!
//! Allocator-style: a type-erased pointer plus a vtable. It is key/prefix
//! based and deliberately not filesystem-shaped, so that backends without
//! directories or atomic rename can implement it.
//!
//! Call the methods here rather than the vtable: they validate keys, so a
//! backend never sees a malformed one.
const Storage = @This();

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

ptr: *anyopaque,
vtable: *const VTable,

/// What a backend implements. Keys have already passed `validateKey`.
pub const VTable = struct {
    read: *const fn (*anyopaque, Io, Allocator, key: []const u8) Error!ReadResult,
    write: *const fn (*anyopaque, Io, key: []const u8, bytes: []const u8, Expected) Error!Version,
    delete: *const fn (*anyopaque, Io, key: []const u8, Expected) Error!void,
    list: *const fn (*anyopaque, Io, Allocator, prefix: []const u8) Error!Iterator,
};

/// Everything a backend may return. Backends map their own errors onto these.
pub const Error = error{
    /// The key breaks a rule in `validateKey`, or the backend cannot
    /// represent it (too long, or characters the platform forbids).
    InvalidKey,
    /// There is nothing stored under the key.
    NotFound,
    /// The stored version is not the one the caller expected. Nothing changed.
    VersionConflict,
    /// The key is well formed but leads outside the store, or through a link
    /// that cannot be shown to stay inside it. Nothing was read or changed.
    EscapesRoot,
    /// Something that is not a note is in the way of a write, for example a
    /// directory with the key's name, or a file where a directory is needed.
    PathConflict,
    /// The store refused access: permissions, or a read-only note or volume.
    AccessDenied,
    /// The store is full or over quota.
    NoSpaceLeft,
    /// Any other failure of the underlying store.
    IoFailure,
} || Allocator.Error || Io.Cancelable;

/// Opaque, etag-like token naming one state of one key. Compare versions only
/// for equality, and only with versions from the same key and store.
pub const Version = struct {
    buffer: [max_len]u8,
    len: u8,

    /// Room for the etags of backends that do not exist yet; a content hash
    /// uses 64 bytes.
    pub const max_len = 128;

    /// Rebuild a version from text previously obtained with `slice`.
    pub fn fromSlice(text: []const u8) error{VersionTooLong}!Version {
        if (text.len > max_len) return error.VersionTooLong;
        var version: Version = .{ .buffer = @splat(0), .len = @intCast(text.len) };
        @memcpy(version.buffer[0..text.len], text);
        return version;
    }

    /// The token as text. Safe to put in JSON for the v1 backends.
    pub fn slice(version: *const Version) []const u8 {
        return version.buffer[0..version.len];
    }

    pub fn eql(a: Version, b: Version) bool {
        return std.mem.eql(u8, a.slice(), b.slice());
    }

    /// The content-hash version used by the memory and disk backends:
    /// lowercase hex SHA-256 of the bytes.
    pub fn ofContent(bytes: []const u8) Version {
        var hash: ContentHasher = .init(.{});
        hash.update(bytes);
        return fromHasher(&hash);
    }

    pub const ContentHasher = std.crypto.hash.sha2.Sha256;

    /// Same as `ofContent`, for content hashed in pieces.
    pub fn fromHasher(hash: *ContentHasher) Version {
        const digest = hash.finalResult();
        const hex = std.fmt.bytesToHex(digest, .lower);
        return fromSlice(&hex) catch unreachable; // 64 bytes always fit.
    }
};

/// The state a write or delete requires the key to be in.
pub const Expected = union(enum) {
    /// The key must be free.
    must_not_exist,
    /// Unconditional.
    any,
    /// The key must exist with exactly this version.
    version: Version,

    /// `current` is null when the key does not exist.
    pub fn check(expected: Expected, current: ?Version) error{VersionConflict}!void {
        const ok = switch (expected) {
            .any => true,
            .must_not_exist => current == null,
            .version => |wanted| if (current) |found| wanted.eql(found) else false,
        };
        if (!ok) return error.VersionConflict;
    }
};

pub const ReadResult = struct {
    /// Owned by the caller, allocated with the allocator given to `read`.
    bytes: []u8,
    version: Version,
    /// Nanoseconds since the Unix epoch, supplied by the backend.
    modified: i64,

    pub fn deinit(result: *ReadResult, gpa: Allocator) void {
        gpa.free(result.bytes);
        result.* = undefined;
    }
};

pub const Entry = struct {
    /// Valid until the iterator is deinitialised.
    key: []const u8,
    /// Nanoseconds since the Unix epoch, supplied by the backend.
    modified: i64,
    /// Content length in bytes.
    size: u64,
};

/// Yields entries in ascending byte order of key. `next` takes an `Io` so a
/// backend may fetch pages lazily; the v1 backends take a snapshot in `list`.
pub const Iterator = struct {
    ptr: *anyopaque,
    vtable: *const Iterator.VTable,

    pub const VTable = struct {
        next: *const fn (*anyopaque, Io) Error!?Entry,
        deinit: *const fn (*anyopaque, Io) void,
    };

    pub fn next(it: Iterator, io: Io) Error!?Entry {
        return it.vtable.next(it.ptr, io);
    }

    pub fn deinit(it: Iterator, io: Io) void {
        it.vtable.deinit(it.ptr, io);
    }
};

/// Fetch a note. The caller owns the result; see `ReadResult.deinit`.
pub fn read(s: Storage, io: Io, gpa: Allocator, key: []const u8) Error!ReadResult {
    try validateKey(key);
    return s.vtable.read(s.ptr, io, gpa, key);
}

/// Store `bytes` under `key` if the key is in the `expected` state, otherwise
/// fail with `error.VersionConflict`. Returns the new version. A failed write
/// leaves the previous content intact.
pub fn write(s: Storage, io: Io, key: []const u8, bytes: []const u8, expected: Expected) Error!Version {
    try validateKey(key);
    return s.vtable.write(s.ptr, io, key, bytes, expected);
}

/// Remove a note. A missing key is `error.NotFound` whatever `expected` says.
pub fn delete(s: Storage, io: Io, key: []const u8, expected: Expected) Error!void {
    try validateKey(key);
    return s.vtable.delete(s.ptr, io, key, expected);
}

/// List every key starting with `prefix`, a plain string prefix: `proj`
/// matches `projects/comb.md`. Use a trailing `/` to mean a folder and the
/// empty string to mean everything. A prefix that no valid key can start with
/// matches nothing. Call `deinit` on the result before freeing `gpa`.
pub fn list(s: Storage, io: Io, gpa: Allocator, prefix: []const u8) Error!Iterator {
    return s.vtable.list(s.ptr, io, gpa, prefix);
}

/// The key rules shared by every backend. Keys are relative to the store,
/// separated by `/`, e.g. `projects/comb.md`.
pub fn validateKey(key: []const u8) error{InvalidKey}!void {
    if (key.len == 0) return error.InvalidKey;
    // Covers NUL, and Windows separators, which would smuggle in segments.
    if (std.mem.findAny(u8, key, "\\\x00") != null) return error.InvalidKey;
    // Absolute on Windows, and refused everywhere so a vault stays portable.
    if (key.len >= 2 and std.ascii.isAlphabetic(key[0]) and key[1] == ':') return error.InvalidKey;
    // A leading, trailing or doubled slash shows up as an empty segment.
    var segments = std.mem.splitScalar(u8, key, '/');
    while (segments.next()) |segment| {
        if (segment.len == 0 or
            std.mem.eql(u8, segment, ".") or
            std.mem.eql(u8, segment, "..")) return error.InvalidKey;
    }
}

const testing = std.testing;

test "validateKey accepts vault-relative keys" {
    for ([_][]const u8{
        "a.md",
        "projects/comb.md",
        "a b/c d.md",
        "..hidden.md",
        "a/...",
        ".obsidian/app.json",
        "caf\u{e9}/note.md",
        "ab:c.md",
    }) |key| try validateKey(key);
}

test "validateKey rejects empty" {
    try testing.expectError(error.InvalidKey, validateKey(""));
}

test "validateKey rejects absolute" {
    for ([_][]const u8{ "/", "/a.md", "C:/a.md", "c:a.md" }) |key|
        try testing.expectError(error.InvalidKey, validateKey(key));
}

test "validateKey rejects dot-dot segments" {
    for ([_][]const u8{ "..", "../a.md", "a/../b.md", "a/.." }) |key|
        try testing.expectError(error.InvalidKey, validateKey(key));
}

test "validateKey rejects dot segments" {
    for ([_][]const u8{ ".", "./a.md", "a/./b.md", "a/." }) |key|
        try testing.expectError(error.InvalidKey, validateKey(key));
}

test "validateKey rejects empty segments" {
    for ([_][]const u8{ "a//b.md", "a/", "a/b/" }) |key|
        try testing.expectError(error.InvalidKey, validateKey(key));
}

test "validateKey rejects backslashes" {
    for ([_][]const u8{ "a\\b.md", "..\\a.md", "\\a.md" }) |key|
        try testing.expectError(error.InvalidKey, validateKey(key));
}

test "validateKey rejects NUL" {
    for ([_][]const u8{ "\x00", "a.md\x00", "a\x00/b.md" }) |key|
        try testing.expectError(error.InvalidKey, validateKey(key));
}

test "Version round-trips through text" {
    const version: Version = .ofContent("abc");
    // Known SHA-256 vector.
    try testing.expectEqualStrings(
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        version.slice(),
    );
    try testing.expect(version.eql(try .fromSlice(version.slice())));
    try testing.expect(!version.eql(.ofContent("abd")));
    try testing.expectError(error.VersionTooLong, Version.fromSlice(&@as([Version.max_len + 1]u8, @splat('a'))));
}
