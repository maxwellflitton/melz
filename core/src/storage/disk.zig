//! Local disk backend: one file per key beneath a root directory.
//!
//! This runs against people's real notes folders. Two rules shape the code:
//!
//! - Nothing outside the root is ever read, written or created. Every
//!   directory is opened one segment at a time and the *opened handle* is
//!   checked to be inside the root before it is used, so a symlink cannot lead
//!   out and cannot be swapped in between the check and the use.
//! - A note is either its old content or its new content, never something in
//!   between. Writes go to a temp file in the same directory, are flushed to
//!   disk, and are renamed over the target.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;
const Allocator = std.mem.Allocator;
const Storage = @import("Storage.zig");
const Snapshot = @import("Snapshot.zig");
const Error = Storage.Error;
const Version = Storage.Version;

/// Versions are content hashes (`Version.ofContent`); `modified` is the mtime.
pub const Disk = struct {
    root: Dir,
    /// Held for the whole of every operation, so compare-and-swap is atomic
    /// among users of this instance. Other processes are not excluded.
    mutex: Io.Mutex,

    /// Open an existing directory as a store. A relative `path` is resolved
    /// against the working directory. `error.NotFound` if it does not exist.
    pub fn open(io: Io, path: []const u8) Error!Disk {
        return openIn(io, .cwd(), path);
    }

    /// Same as `open`, relative to `dir`.
    pub fn openIn(io: Io, dir: Dir, path: []const u8) Error!Disk {
        const root = dir.openDir(io, path, .{ .iterate = true }) catch |err| return mapError(err);
        return .{ .root = root, .mutex = .init };
    }

    pub fn close(disk: *Disk, io: Io) void {
        disk.root.close(io);
        disk.* = undefined;
    }

    /// The returned interface points at `disk`, which must not move.
    pub fn storage(disk: *Disk) Storage {
        return .{ .ptr = disk, .vtable = &.{
            .read = read,
            .write = write,
            .delete = delete,
            .list = list,
        } };
    }

    fn read(ptr: *anyopaque, io: Io, gpa: Allocator, key: []const u8) Error!Storage.ReadResult {
        const disk: *Disk = @ptrCast(@alignCast(ptr));
        try checkPlatformKey(key);
        try disk.mutex.lock(io);
        defer disk.mutex.unlock(io);

        const parent = (try disk.openParent(io, key, .must_exist)) orelse return error.NotFound;
        defer parent.close(io);
        var path_buffer: [Dir.max_path_bytes]u8 = undefined;
        const target = switch (try disk.resolve(io, parent, &path_buffer)) {
            .file => |target| target,
            .absent, .blocked => return error.NotFound,
        };
        defer target.close(io);

        const file = try target.open(io);
        defer file.close(io);
        // From the handle, so that it describes the bytes read below.
        const stat = file.stat(io) catch |err| return mapError(err);

        var bytes: std.ArrayList(u8) = .empty;
        errdefer bytes.deinit(gpa);
        const size = std.math.cast(usize, stat.size) orelse return error.OutOfMemory;
        // One spare byte, so that the end of the file is seen without growing.
        try bytes.ensureTotalCapacityPrecise(gpa, size +| 1);
        while (true) {
            try bytes.ensureUnusedCapacity(gpa, 1);
            const n = file.readPositional(io, &.{bytes.unusedCapacitySlice()}, bytes.items.len) catch |err|
                return mapError(err);
            if (n == 0) break;
            bytes.items.len += n;
        }
        const version: Version = .ofContent(bytes.items);
        return .{
            .bytes = try bytes.toOwnedSlice(gpa),
            .version = version,
            .modified = nanoseconds(stat.mtime),
        };
    }

    fn write(ptr: *anyopaque, io: Io, key: []const u8, bytes: []const u8, expected: Storage.Expected) Error!Version {
        const disk: *Disk = @ptrCast(@alignCast(ptr));
        try checkPlatformKey(key);
        try disk.mutex.lock(io);
        defer disk.mutex.unlock(io);

        // A write that needs an existing version cannot succeed in a folder
        // that is not there, so it must not leave one behind either.
        const parent = (try disk.openParent(io, key, switch (expected) {
            .version => .must_exist,
            .any, .must_not_exist => .create,
        })) orelse return error.VersionConflict;
        defer parent.close(io);

        var path_buffer: [Dir.max_path_bytes]u8 = undefined;
        switch (try disk.resolve(io, parent, &path_buffer)) {
            .blocked => return error.PathConflict,
            .absent => {
                try expected.check(null);
                try replace(io, parent.dir, parent.name, bytes, null);
            },
            .file => |target| {
                defer target.close(io);
                // Renaming over a file ignores its own permissions, so a note
                // marked read-only has to be honoured here.
                if (File.Permissions.has_executable_bit and target.permissions.readOnly())
                    return error.AccessDenied;
                switch (expected) {
                    .any => {},
                    .must_not_exist => return error.VersionConflict,
                    .version => try expected.check(try target.version(io)),
                }
                try replace(io, target.dir, target.name, bytes, target.permissions);
            },
        }
        return .ofContent(bytes);
    }

    fn delete(ptr: *anyopaque, io: Io, key: []const u8, expected: Storage.Expected) Error!void {
        const disk: *Disk = @ptrCast(@alignCast(ptr));
        try checkPlatformKey(key);
        try disk.mutex.lock(io);
        defer disk.mutex.unlock(io);

        const parent = (try disk.openParent(io, key, .must_exist)) orelse return error.NotFound;
        defer parent.close(io);
        var path_buffer: [Dir.max_path_bytes]u8 = undefined;
        const target = switch (try disk.resolve(io, parent, &path_buffer)) {
            .file => |target| target,
            .absent, .blocked => return error.NotFound,
        };
        defer target.close(io);
        switch (expected) {
            .any => {},
            .must_not_exist => return error.VersionConflict,
            .version => try expected.check(try target.version(io)),
        }
        // The key's own name: for a symlink that is the link, not the note it
        // points at, which still exists under its own key.
        parent.dir.deleteFile(io, parent.name) catch |err| return mapError(err);
    }

    fn list(ptr: *anyopaque, io: Io, gpa: Allocator, prefix: []const u8) Error!Storage.Iterator {
        const disk: *Disk = @ptrCast(@alignCast(ptr));
        const snapshot: *Snapshot = try .create(gpa);
        errdefer snapshot.destroy();

        try disk.mutex.lock(io);
        defer disk.mutex.unlock(io);

        var walker = try disk.root.walkSelectively(gpa);
        defer walker.deinit();
        // `deinit` does not close directories that are still open.
        errdefer while (walker.stack.items.len > 0) walker.leave(io);

        var key_buffer: std.ArrayList(u8) = .empty;
        defer key_buffer.deinit(gpa);

        while (walker.next(io) catch |err| return mapError(err)) |entry| {
            key_buffer.clearRetainingCapacity();
            try key_buffer.appendSlice(gpa, entry.path);
            const key = key_buffer.items;
            if (Dir.path.sep != '/') std.mem.replaceScalar(u8, key, Dir.path.sep, '/');
            switch (entry.kind) {
                .directory, .file, .unknown => {},
                // Symlinks are not followed: what they point at inside the
                // root is listed under its own key, and cycles are impossible.
                else => continue,
            }
            // Some file systems do not report a kind while iterating.
            const stat: ?File.Stat = if (entry.kind == .directory) null else entry.dir.statFile(
                io,
                entry.basename,
                .{ .follow_symlinks = false },
            ) catch |err| switch (err) {
                error.FileNotFound => continue, // Removed since it was seen.
                else => return mapError(err),
            };
            switch (if (stat) |s| s.kind else .directory) {
                .directory => {
                    if (entry.basename[0] == '.') continue;
                    if (!folderMayMatch(key, prefix)) continue;
                    var folder = entry;
                    folder.kind = .directory;
                    walker.enter(io, folder) catch |err| switch (err) {
                        error.FileNotFound => continue,
                        else => return mapError(err),
                    };
                },
                .file => {
                    if (!std.mem.startsWith(u8, key, prefix)) continue;
                    // Such a file could not be read back, e.g. `a\b.md`.
                    Storage.validateKey(key) catch continue;
                    try snapshot.add(.{
                        .key = key,
                        .modified = nanoseconds(stat.?.mtime),
                        .size = stat.?.size,
                    });
                },
                else => {},
            }
        }
        return snapshot.iterator();
    }

    /// The directory holding a key, verified to be inside the root.
    const Parent = struct {
        dir: Dir,
        /// False when `dir` is the root itself.
        owned: bool,
        name: []const u8,

        fn close(parent: Parent, io: Io) void {
            if (parent.owned) parent.dir.close(io);
        }
    };

    /// Returns null if a folder on the way is missing (or is not a folder)
    /// and `mode` is `must_exist`.
    fn openParent(disk: *Disk, io: Io, key: []const u8, mode: enum { must_exist, create }) Error!?Parent {
        const last_slash = std.mem.findScalarLast(u8, key, '/') orelse
            return .{ .dir = disk.root, .owned = false, .name = key };

        var parent: Parent = .{ .dir = disk.root, .owned = false, .name = key[last_slash + 1 ..] };
        errdefer parent.close(io);
        var segments = std.mem.splitScalar(u8, key[0..last_slash], '/');
        while (segments.next()) |segment| {
            const next = parent.dir.openDir(io, segment, .{}) catch |err| switch (err) {
                error.FileNotFound => switch (mode) {
                    .must_exist => {
                        parent.close(io);
                        return null;
                    },
                    .create => try createFolder(io, parent.dir, segment),
                },
                error.NotDir => switch (mode) {
                    .must_exist => {
                        parent.close(io);
                        return null;
                    },
                    .create => return error.PathConflict,
                },
                else => return mapError(err),
            };
            parent.close(io);
            parent.dir = next;
            parent.owned = true;
            // Before anything is looked up or created in it.
            try disk.checkInside(io, next);
        }
        return parent;
    }

    fn createFolder(io: Io, dir: Dir, name: []const u8) Error!Dir {
        dir.createDir(io, name, .default_dir) catch |err| switch (err) {
            // Either another process won the race, or it is a dangling link,
            // in which case opening it fails again.
            error.PathAlreadyExists => {},
            else => return mapWriteError(err),
        };
        return dir.openDir(io, name, .{}) catch |err| switch (err) {
            error.FileNotFound => error.PathConflict,
            else => mapWriteError(err),
        };
    }

    /// An existing regular file inside the root.
    const Target = struct {
        dir: Dir,
        /// False when `dir` is borrowed from a `Parent`.
        owned: bool,
        name: []const u8,
        permissions: File.Permissions,

        fn close(target: Target, io: Io) void {
            if (target.owned) target.dir.close(io);
        }

        fn open(target: Target, io: Io) Error!File {
            return target.dir.openFile(io, target.name, .{
                .follow_symlinks = false,
                .allow_directory = false,
            }) catch |err| mapError(err);
        }

        fn version(target: Target, io: Io) Error!Version {
            const file = try target.open(io);
            defer file.close(io);
            var hash: Version.ContentHasher = .init(.{});
            var buffer: [16 * 1024]u8 = undefined;
            var offset: u64 = 0;
            while (true) {
                const n = file.readPositional(io, &.{&buffer}, offset) catch |err| return mapError(err);
                if (n == 0) return .fromHasher(&hash);
                hash.update(buffer[0..n]);
                offset += n;
            }
        }
    };

    const Resolved = union(enum) {
        /// Nothing has this name.
        absent,
        /// Something that is not a note has this name.
        blocked,
        file: Target,
    };

    /// Find what a key's final segment names, following a symlink only if it
    /// stays inside the root. `path_buffer` backs the returned name.
    fn resolve(disk: *Disk, io: Io, parent: Parent, path_buffer: *[Dir.max_path_bytes]u8) Error!Resolved {
        const stat = parent.dir.statFile(io, parent.name, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return .absent,
            else => return mapError(err),
        };
        switch (stat.kind) {
            .file => return .{ .file = .{
                .dir = parent.dir,
                .owned = false,
                .name = parent.name,
                .permissions = stat.permissions,
            } },
            .sym_link => {},
            else => return .blocked,
        }

        const len = parent.dir.realPathFile(io, parent.name, path_buffer) catch |err| switch (err) {
            // Dangling or circular. Where it leads cannot be checked.
            error.FileNotFound, error.NotDir, error.SymLinkLoop => return .blocked,
            else => return mapError(err),
        };
        const real_path = path_buffer[0..len];
        const folder = Dir.path.dirname(real_path) orelse return error.EscapesRoot;
        const dir = Dir.openDirAbsolute(io, folder, .{}) catch |err| return mapError(err);
        errdefer dir.close(io);
        try disk.checkInside(io, dir);

        const name = Dir.path.basename(real_path);
        const target_stat = dir.statFile(io, name, .{ .follow_symlinks = false }) catch |err| return mapError(err);
        if (target_stat.kind != .file) {
            dir.close(io);
            return .blocked;
        }
        return .{ .file = .{
            .dir = dir,
            .owned = true,
            .name = name,
            .permissions = target_stat.permissions,
        } };
    }

    /// Compares where the two open handles really are, so it does not matter
    /// how `dir` was reached.
    fn checkInside(disk: *Disk, io: Io, dir: Dir) Error!void {
        var root_buffer: [Dir.max_path_bytes]u8 = undefined;
        var dir_buffer: [Dir.max_path_bytes]u8 = undefined;
        const root_len = disk.root.realPath(io, &root_buffer) catch |err| return mapError(err);
        const dir_len = dir.realPath(io, &dir_buffer) catch |err| return mapError(err);
        if (!isInside(root_buffer[0..root_len], dir_buffer[0..dir_len])) return error.EscapesRoot;
    }
};

/// Whether canonical path `path` is `root` or beneath it.
fn isInside(root: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, root)) return false;
    return path.len == root.len or
        // A root such as `/` or `C:\` already ends in a separator.
        (root.len > 0 and Dir.path.isSep(root[root.len - 1])) or
        Dir.path.isSep(path[root.len]);
}

/// Whether a key beneath `folder` could start with `prefix`.
fn folderMayMatch(folder: []const u8, prefix: []const u8) bool {
    if (prefix.len <= folder.len) return std.mem.startsWith(u8, folder, prefix);
    return std.mem.startsWith(u8, prefix, folder) and prefix[folder.len] == '/';
}

/// Put `bytes` at `name` through a temp file in the same directory. On failure
/// the temp file is removed and whatever was at `name` is untouched.
fn replace(io: Io, dir: Dir, name: []const u8, bytes: []const u8, permissions: ?File.Permissions) Error!void {
    var temp = dir.createFileAtomic(io, name, .{
        .permissions = permissions orelse .default_file,
        .replace = true,
    }) catch |err| return mapWriteError(err);
    defer temp.deinit(io);

    if (File.Permissions.has_executable_bit) if (permissions) |wanted| {
        // Creation is subject to the umask. Not every file system has
        // permissions to set, and that is no reason to refuse the write.
        temp.file.setPermissions(io, wanted) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => {},
        };
    };
    temp.file.writePositionalAll(io, bytes, 0) catch |err| return mapWriteError(err);
    // Otherwise a power cut could leave the new name on an empty file.
    temp.file.sync(io) catch |err| return mapWriteError(err);
    temp.replace(io) catch |err| return mapWriteError(err);
}

/// Windows reads `:` as a stream or drive separator and drops trailing dots
/// and spaces, so such a key would name a different file than it says.
fn checkPlatformKey(key: []const u8) error{InvalidKey}!void {
    if (builtin.os.tag != .windows) return;
    if (std.mem.findScalar(u8, key, ':') != null) return error.InvalidKey;
    var segments = std.mem.splitScalar(u8, key, '/');
    while (segments.next()) |segment| switch (segment[segment.len - 1]) {
        '.', ' ' => return error.InvalidKey,
        else => {},
    };
}

fn nanoseconds(timestamp: Io.Timestamp) i64 {
    return std.math.lossyCast(i64, timestamp.nanoseconds);
}

fn mapError(err: anyerror) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        error.FileNotFound => error.NotFound,
        error.NameTooLong, error.BadPathName => error.InvalidKey,
        error.NotDir, error.IsDir => error.PathConflict,
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => error.AccessDenied,
        error.NoSpaceLeft, error.DiskQuota => error.NoSpaceLeft,
        else => error.IoFailure,
    };
}

/// While writing, "not found" means the folder vanished part-way, which the
/// interface does not call a missing key.
fn mapWriteError(err: anyerror) Error {
    return if (err == error.FileNotFound) error.IoFailure else mapError(err);
}

const testing = std.testing;

/// A store in `vault/` with a sibling `outside/` for it to stay out of.
const TestVault = struct {
    tmp: testing.TmpDir,
    vault: Dir,
    outside: Dir,
    disk: Disk,

    fn init() !TestVault {
        const io = testing.io;
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const vault = try tmp.dir.createDirPathOpen(io, "vault", .{ .open_options = .{ .iterate = true } });
        errdefer vault.close(io);
        const outside = try tmp.dir.createDirPathOpen(io, "outside", .{ .open_options = .{ .iterate = true } });
        errdefer outside.close(io);
        try outside.writeFile(io, .{ .sub_path = "secret.md", .data = "secret" });
        return .{ .tmp = tmp, .vault = vault, .outside = outside, .disk = try .openIn(io, tmp.dir, "vault") };
    }

    fn deinit(t: *TestVault) void {
        t.disk.close(testing.io);
        t.vault.close(testing.io);
        t.outside.close(testing.io);
        t.tmp.cleanup();
    }

    fn expectFile(dir: Dir, path: []const u8, content: []const u8) !void {
        var buffer: [256]u8 = undefined;
        try testing.expectEqualStrings(content, try dir.readFile(testing.io, path, &buffer));
    }

    fn expectFileCount(dir: Dir, expected: usize) !void {
        var count: usize = 0;
        var it = dir.iterate();
        while (try it.next(testing.io)) |_| count += 1;
        try testing.expectEqual(expected, count);
    }
};

test "disk passes the shared suite" {
    const suite = @import("suite.zig");
    inline for (suite.cases) |case| {
        var t: TestVault = try .init();
        defer t.deinit();
        try suite.run(case, t.disk.storage());
    }
}

test "disk root must be an existing directory" {
    const io = testing.io;
    var t: TestVault = try .init();
    defer t.deinit();
    try testing.expectError(error.NotFound, Disk.openIn(io, t.tmp.dir, "nope"));
    try testing.expectError(error.PathConflict, Disk.openIn(io, t.outside, "secret.md"));
}

test "disk sees other programs' edits, and modified is the mtime" {
    const io = testing.io;
    const gpa = testing.allocator;
    var t: TestVault = try .init();
    defer t.deinit();
    const s = t.disk.storage();

    const ours = try s.write(io, "a.md", "ours", .any);
    try t.vault.writeFile(io, .{ .sub_path = "a.md", .data = "them" });
    const mtime = 1700000000 * std.time.ns_per_s;
    try t.vault.setTimestamps(io, "a.md", .{ .modify_timestamp = .{ .new = .fromNanoseconds(mtime) } });

    try testing.expectError(error.VersionConflict, s.write(io, "a.md", "again", .{ .version = ours }));
    var note = try s.read(io, gpa, "a.md");
    defer note.deinit(gpa);
    try testing.expectEqualStrings("them", note.bytes);
    try testing.expectEqual(mtime, note.modified);

    // Touching a note without changing it does not change its version.
    try t.vault.setTimestamps(io, "a.md", .{ .modify_timestamp = .{ .new = .fromNanoseconds(mtime + std.time.ns_per_s) } });
    _ = try s.write(io, "a.md", "again", .{ .version = note.version });
}

test "disk list skips dot folders and returns every regular file" {
    const io = testing.io;
    var t: TestVault = try .init();
    defer t.deinit();
    for ([_][]const u8{ ".obsidian", "a/.git", "a/b", "empty" }) |path| try t.vault.createDirPath(io, path);
    for ([_][]const u8{ ".obsidian/app.json", "a/.git/HEAD", "a/b/n.md", "a/pic.png", ".hidden.md" }) |path|
        try t.vault.writeFile(io, .{ .sub_path = path, .data = "" });

    const it = try t.disk.storage().list(io, testing.allocator, "");
    defer it.deinit(io);
    for ([_][]const u8{ ".hidden.md", "a/b/n.md", "a/pic.png" }) |key|
        try testing.expectEqualStrings(key, (try it.next(io)).?.key);
    try testing.expectEqual(null, try it.next(io));
}

test "disk reports what is in the way of a write" {
    const io = testing.io;
    var t: TestVault = try .init();
    defer t.deinit();
    const s = t.disk.storage();
    _ = try s.write(io, "folder/a.md", "a", .any);
    try testing.expectError(error.PathConflict, s.write(io, "folder", "x", .any));
    try testing.expectError(error.PathConflict, s.write(io, "folder/a.md/b.md", "x", .any));
    try TestVault.expectFile(t.vault, "folder/a.md", "a");
}

test "disk write conflicts do not create folders" {
    const io = testing.io;
    var t: TestVault = try .init();
    defer t.deinit();
    const s = t.disk.storage();
    try testing.expectError(error.VersionConflict, s.write(io, "new/a.md", "x", .{ .version = .ofContent("") }));
    try TestVault.expectFileCount(t.vault, 0);
}

test "disk keeps permissions and honours read-only notes" {
    if (!File.Permissions.has_executable_bit) return error.SkipZigTest;
    const io = testing.io;
    var t: TestVault = try .init();
    defer t.deinit();
    const s = t.disk.storage();
    _ = try s.write(io, "a.md", "one", .any);

    try t.vault.setFilePermissions(io, "a.md", .fromMode(0o640), .{});
    _ = try s.write(io, "a.md", "two", .any);
    const stat = try t.vault.statFile(io, "a.md", .{});
    try testing.expectEqual(0o640, stat.permissions.toMode() & 0o777);

    try t.vault.setFilePermissions(io, "a.md", .fromMode(0o440), .{});
    try testing.expectError(error.AccessDenied, s.write(io, "a.md", "three", .any));
    try TestVault.expectFile(t.vault, "a.md", "two");
}

/// The test `Io` with one operation made to fail.
const FaultyIo = struct {
    vtable: Io.VTable,

    const Fault = enum { partial_write, sync, rename };

    fn init(fault: Fault) FaultyIo {
        var vtable = testing.io.vtable.*;
        switch (fault) {
            .partial_write => vtable.fileWritePositional = partialWrite,
            .sync => vtable.fileSync = failSync,
            .rename => vtable.dirRename = failRename,
        }
        return .{ .vtable = vtable };
    }

    fn io(faulty: *const FaultyIo) Io {
        return .{ .userdata = testing.io.userdata, .vtable = &faulty.vtable };
    }

    /// Writes the first byte, then runs out of space.
    fn partialWrite(
        userdata: ?*anyopaque,
        file: File,
        header: []const u8,
        data: []const []const u8,
        splat: usize,
        offset: u64,
    ) File.WritePositionalError!usize {
        if (offset > 0) return error.NoSpaceLeft;
        _ = header;
        _ = splat;
        return testing.io.vtable.fileWritePositional(userdata, file, &.{}, &.{data[0][0..1]}, 1, 0);
    }

    fn failSync(_: ?*anyopaque, _: File) File.SyncError!void {
        return error.InputOutput;
    }

    fn failRename(_: ?*anyopaque, _: Dir, _: []const u8, _: Dir, _: []const u8) Dir.RenameError!void {
        return error.HardwareFailure;
    }
};

test "disk: a failed write leaves the old content and no temp file" {
    const io = testing.io;
    for ([_]struct { FaultyIo.Fault, Error }{
        .{ .partial_write, error.NoSpaceLeft },
        .{ .sync, error.IoFailure },
        .{ .rename, error.IoFailure },
    }) |case| {
        var t: TestVault = try .init();
        defer t.deinit();
        const s = t.disk.storage();
        const old = try s.write(io, "a.md", "old content", .any);

        const faulty: FaultyIo = .init(case[0]);
        try testing.expectError(case[1], s.write(faulty.io(), "a.md", "new content", .{ .version = old }));
        try testing.expectError(case[1], s.write(faulty.io(), "b.md", "new content", .any));

        try TestVault.expectFile(t.vault, "a.md", "old content");
        try TestVault.expectFileCount(t.vault, 1);
        // The store still works, and the version still holds.
        _ = try s.write(io, "a.md", "new content", .{ .version = old });
    }
}

/// Creating symlinks needs a privilege on Windows.
fn symLink(dir: Dir, target: []const u8, name: []const u8, is_directory: bool) !void {
    dir.symLink(testing.io, target, name, .{ .is_directory = is_directory }) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return error.SkipZigTest,
        else => return err,
    };
}

test "disk refuses to leave the root through a symlink" {
    const io = testing.io;
    const gpa = testing.allocator;
    var t: TestVault = try .init();
    defer t.deinit();
    const s = t.disk.storage();

    var absolute_buffer: [Dir.max_path_bytes]u8 = undefined;
    const absolute = absolute_buffer[0..try t.outside.realPath(io, &absolute_buffer)];
    // `vault-evil` shares the root's name as a string prefix.
    try t.tmp.dir.createDir(io, "vault-evil", .default_dir);
    try t.tmp.dir.writeFile(io, .{ .sub_path = "vault-evil/secret.md", .data = "secret" });

    try symLink(t.vault, "../outside", "relative", true);
    try symLink(t.vault, absolute, "absolute", true);
    try symLink(t.vault, "../vault-evil", "evil", true);
    try symLink(t.vault, "..", "up", true);
    try symLink(t.vault, "../outside/secret.md", "link.md", false);

    for ([_][]const u8{
        "relative/secret.md", "absolute/secret.md", "evil/secret.md", "up/outside/secret.md", "link.md",
    }) |key| {
        errdefer std.debug.print("key: {s}\n", .{key});
        try testing.expectError(error.EscapesRoot, s.read(io, gpa, key));
        for ([_]Storage.Expected{ .any, .must_not_exist, .{ .version = .ofContent("secret") } }) |expected| {
            try testing.expectError(error.EscapesRoot, s.write(io, key, "x", expected));
            try testing.expectError(error.EscapesRoot, s.delete(io, key, expected));
        }
    }
    // Nor may it create files or folders out there.
    try testing.expectError(error.EscapesRoot, s.write(io, "relative/new.md", "x", .any));
    try testing.expectError(error.EscapesRoot, s.write(io, "relative/new/folder/a.md", "x", .any));
    try TestVault.expectFile(t.outside, "secret.md", "secret");
    try TestVault.expectFileCount(t.outside, 1);

    const it = try s.list(io, gpa, "");
    defer it.deinit(io);
    try testing.expectEqual(null, try it.next(io));
}

test "disk refuses dangling symlinks" {
    const io = testing.io;
    const gpa = testing.allocator;
    var t: TestVault = try .init();
    defer t.deinit();
    const s = t.disk.storage();
    try symLink(t.vault, "../outside/new.md", "file.md", false);
    try symLink(t.vault, "../outside/new", "folder", true);
    try symLink(t.vault, "loop.md", "loop.md", false);

    try testing.expectError(error.NotFound, s.read(io, gpa, "file.md"));
    try testing.expectError(error.NotFound, s.read(io, gpa, "loop.md"));
    for ([_][]const u8{ "file.md", "loop.md", "folder/a.md" }) |key|
        try testing.expectError(error.PathConflict, s.write(io, key, "x", .any));
    try TestVault.expectFileCount(t.outside, 1);
}

test "disk follows symlinks that stay inside the root" {
    const io = testing.io;
    const gpa = testing.allocator;
    var t: TestVault = try .init();
    defer t.deinit();
    const s = t.disk.storage();
    _ = try s.write(io, "real/a.md", "one", .any);
    try symLink(t.vault, "real", "folder", true);
    try symLink(t.vault, "real/a.md", "link.md", false);

    for ([_][]const u8{ "folder/a.md", "link.md" }) |key| {
        var note = try s.read(io, gpa, key);
        defer note.deinit(gpa);
        try testing.expectEqualStrings("one", note.bytes);
    }
    // Writing goes through the link rather than replacing it.
    _ = try s.write(io, "link.md", "two", .{ .version = .ofContent("one") });
    try TestVault.expectFile(t.vault, "real/a.md", "two");
    try testing.expectEqual(.sym_link, (try t.vault.statFile(io, "link.md", .{ .follow_symlinks = false })).kind);

    // Listed once, under its own key.
    const it = try s.list(io, gpa, "");
    defer it.deinit(io);
    try testing.expectEqualStrings("real/a.md", (try it.next(io)).?.key);
    try testing.expectEqual(null, try it.next(io));

    // Deleting removes the link, not the note.
    try s.delete(io, "link.md", .any);
    try TestVault.expectFile(t.vault, "real/a.md", "two");
    try testing.expectError(error.NotFound, s.read(io, gpa, "link.md"));
}

test "disk can be opened through a symlinked root" {
    const io = testing.io;
    var t: TestVault = try .init();
    defer t.deinit();
    try symLink(t.tmp.dir, "vault", "alias", true);
    var disk: Disk = try .openIn(io, t.tmp.dir, "alias");
    defer disk.close(io);
    _ = try disk.storage().write(io, "folder/a.md", "a", .any);
    try TestVault.expectFile(t.vault, "folder/a.md", "a");
}

test isInside {
    const sep = Dir.path.sep_str;
    const root = sep ++ "notes";
    try testing.expect(isInside(root, root));
    try testing.expect(isInside(root, root ++ sep ++ "a"));
    try testing.expect(!isInside(root, root ++ "-evil"));
    try testing.expect(!isInside(root, sep));
    try testing.expect(isInside(sep, root));
}

test folderMayMatch {
    try testing.expect(folderMayMatch("a", ""));
    try testing.expect(folderMayMatch("abc", "ab"));
    try testing.expect(folderMayMatch("a/b", "a/b/c.md"));
    try testing.expect(!folderMayMatch("a", "ab/c.md"));
    try testing.expect(!folderMayMatch("b", "a/"));
}
