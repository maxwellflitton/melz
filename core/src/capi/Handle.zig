//! What a `comb_store` pointer points at: a store, the `Io` it runs on, and the
//! explanation of its last failure.
//!
//! Functions here take Zig types and an allocator, so that tests can make
//! allocation fail. root.zig turns them into the C functions.
const Handle = @This();

const std = @import("std");
const builtin = @import("builtin");
const comb = @import("comb");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Code = @import("code.zig").Code;

/// Runs every operation as a blocking call on the thread that made it. It is
/// the static `init_single_threaded` value and not `Threaded.init`, which would
/// replace the host's SIGIO and SIGPIPE handlers. "Single threaded" means it
/// starts no threads: its mutexes work between the host's threads.
threaded: Threaded,
state: union(enum) {
    open: *comb.mcp.Store,
    /// `comb_open` failed. The message is owned by the handle.
    failed: struct { code: Code, message: []const u8 },
},
/// Protects `last_error`. Separate from the store's mutex, so that asking about
/// a failure does not wait for a long call on another thread.
mutex: Io.Mutex,
/// Why the last call on an open store failed. Always static text.
last_error: ?[]const u8,

/// `Io.Threaded` needs an operating system. Without one, as in WebAssembly, file
/// operations fail, and the time is whatever the host last put in `host_time`.
const Threaded = if (builtin.os.tag != .freestanding) Io.Threaded else struct {
    const init_single_threaded: @This() = .{};

    fn io(_: *@This()) Io {
        return .{ .userdata = null, .vtable = &vtable };
    }
    fn deinit(_: *@This()) void {}

    const vtable = vtable: {
        var with_clock = Io.failing.vtable.*;
        with_clock.now = now;
        break :vtable with_clock;
    };
    fn now(_: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        return .{ .nanoseconds = host_time };
    }
};

/// Nanoseconds since the Unix epoch. Read only where there is no clock.
pub var host_time: i64 = 0;

/// Fails only if memory runs out. Any other failure gives a handle in the
/// `failed` state.
pub fn create(gpa: Allocator, config_json: []const u8) Allocator.Error!*Handle {
    const handle = try gpa.create(Handle);
    errdefer gpa.destroy(handle);
    handle.* = .{
        .threaded = .init_single_threaded,
        .state = undefined,
        .mutex = .init,
        .last_error = null,
    };
    errdefer handle.threaded.deinit();

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diagnostic: comb.mcp.Diagnostic = .{};
    handle.state = if (openStore(handle.threaded.io(), gpa, arena, config_json, &diagnostic)) |store|
        .{ .open = store }
    else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => .{ .failed = .{
            .code = .fromError(err),
            .message = try gpa.dupe(u8, diagnostic.message orelse @errorName(err)),
        } },
    };
    return handle;
}

fn openStore(
    io: Io,
    gpa: Allocator,
    arena: Allocator,
    config_json: []const u8,
    diagnostic: *comb.mcp.Diagnostic,
) comb.mcp.OpenError!*comb.mcp.Store {
    const config: comb.mcp.Config = try .parse(arena, config_json, diagnostic);
    return .open(io, gpa, arena, config, diagnostic);
}

pub fn destroy(handle: *Handle, gpa: Allocator) void {
    switch (handle.state) {
        .open => |store| store.close(handle.threaded.io()),
        .failed => |failure| gpa.free(failure.message),
    }
    handle.threaded.deinit();
    gpa.destroy(handle);
}

/// Null means there is no response.
pub fn call(handle: *Handle, gpa: Allocator, request: []const u8) comb.mcp.HandleError!?[:0]u8 {
    const response = try comb.mcp.handle(handle.state.open, handle.threaded.io(), gpa, request) orelse return null;
    errdefer gpa.free(response);
    const terminated = try gpa.realloc(response, response.len + 1);
    terminated[terminated.len - 1] = 0;
    return terminated[0 .. terminated.len - 1 :0];
}

/// Records a failure on an open store and returns its code.
pub fn fail(handle: *Handle, code: Code, message: []const u8) Code {
    const io = handle.threaded.io();
    handle.mutex.lockUncancelable(io);
    defer handle.mutex.unlock(io);
    handle.last_error = message;
    return code;
}

/// Null if nothing has failed.
pub fn lastError(handle: *Handle) ?[]const u8 {
    switch (handle.state) {
        .open => {},
        .failed => |failure| return failure.message,
    }
    const io = handle.threaded.io();
    handle.mutex.lockUncancelable(io);
    defer handle.mutex.unlock(io);
    return handle.last_error;
}
