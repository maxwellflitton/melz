//! Storage interface (ptr + vtable) and the memory and disk backends.
const std = @import("std");

/// The interface every other layer reads and writes through.
pub const Storage = @import("Storage.zig");
/// Deterministic in-memory backend. Used by all tests.
pub const Memory = @import("memory.zig").Memory;
/// Local directory backend.
pub const Disk = @import("disk.zig").Disk;

pub const Error = Storage.Error;
pub const Version = Storage.Version;
pub const Expected = Storage.Expected;
pub const ReadResult = Storage.ReadResult;
pub const Entry = Storage.Entry;
pub const Iterator = Storage.Iterator;
pub const validateKey = Storage.validateKey;

test {
    std.testing.refAllDecls(@This());
    _ = @import("Snapshot.zig");
}
