//! Sockets, concurrency and time limits.
//!
//! Each connection is a concurrent task of its own, so one that stalls holds up
//! nobody else. It carries one request and is then closed. Reading the request
//! and sending the response are each done by a second task, which is canceled if
//! it takes too long. `Io` has timeouts for single reads too, but not on Windows
//! in Zig 0.17.1, and a client could stretch those by sending a byte at a time.
//!
//! The core handles one message at a time per store, whatever the number of
//! connections.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = Io.net;
const mcp = @import("comb").mcp;
const message = @import("message.zig");

pub const Options = struct {
    rules: message.Rules = .{},
    /// Further clients wait to be accepted. Each connection may hold one message
    /// in memory, so this and `rules.max_body_len` bound what clients can use.
    max_connections: usize = 32,
    /// For the whole request to arrive.
    receive_timeout: Io.Duration = .fromSeconds(30),
    /// For the whole response to be taken.
    send_timeout: Io.Duration = .fromSeconds(30),
    /// For the client to close its side after the response.
    close_timeout: Io.Duration = .fromSeconds(2),
};

/// Like `IpAddress.listen`, but also succeeds right after a server that used the
/// port has stopped. POSIX systems keep a port for a while after the last
/// connection, unless both servers asked for it to be reusable. Asking would also
/// let two run at once and share the clients, so first make sure there is no other.
pub fn listen(io: Io, address: net.IpAddress) net.IpAddress.ListenError!net.Server {
    if (builtin.os.tag == .windows) return address.listen(io, .{});
    if (address.listen(io, .{})) |unused| {
        var listener = unused;
        listener.deinit(io);
    } else |err| {
        if (err != error.AddressInUse) return err;
        if (address.connect(io, .{ .mode = .stream })) |stream| {
            stream.close(io);
            return err;
        } else |connect_err| if (connect_err != error.ConnectionRefused) return err;
    }
    return address.listen(io, .{ .reuse_address = true });
}

/// Serves until canceled, or until the listening socket fails. `gpa` must be
/// thread-safe.
pub fn serve(store: *mcp.Store, io: Io, gpa: Allocator, listener: *net.Server, options: Options) net.Server.AcceptError!void {
    var free: Io.Semaphore = .{ .permits = options.max_connections };
    var connections: Io.Group = .init;
    defer connections.cancel(io);
    while (true) {
        try free.wait(io);
        const stream = try accept(io, listener);
        const protection = io.swapCancelProtection(.blocked); // see `Shield`
        defer _ = io.swapCancelProtection(protection);
        connections.concurrent(io, serveConnection, .{ store, io, gpa, stream, &free, options }) catch |err| switch (err) {
            error.ConcurrencyUnavailable => {
                stream.close(io);
                free.post(io);
            },
        };
    }
}

fn accept(io: Io, listener: *net.Server) net.Server.AcceptError!net.Stream {
    while (true) return listener.accept(io) catch |err| switch (err) {
        // About one client, which has gone.
        error.ConnectionAborted, error.ProtocolFailure, error.BlockedByFirewall => continue,
        // Will pass once something is closed.
        error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.SystemResources => {
            try io.sleep(.fromMilliseconds(100), .awake);
            continue;
        },
        else => |e| return e,
    };
}

fn serveConnection(
    store: *mcp.Store,
    io: Io,
    gpa: Allocator,
    stream: net.Stream,
    free: *Io.Semaphore,
    options: Options,
) Io.Cancelable!void {
    defer free.post(io);
    defer stream.close(io);
    // Holds everything the request needs, and goes with it.
    const shield: Shield = .{ .io = io, .child = gpa };
    var arena_state: std.heap.ArenaAllocator = .init(shield.allocator());
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // The first is also the limit on the size of the headers.
    var in_buffer: [16 * 1024]u8 = undefined;
    var out_buffer: [4 * 1024]u8 = undefined;
    var reader = stream.reader(io, &in_buffer);
    var writer = stream.writer(io, &out_buffer);
    const in = &reader.interface;
    const out = &writer.interface;

    const received = withTimeout(io, options.receive_timeout, message.receive, .{ arena, in, out, options.rules }) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.ConcurrencyUnavailable => return,
        error.Timeout => message.Received{ .refused = .timed_out },
    } catch |err| switch (err) {
        error.Disconnected => return,
    };
    const response = switch (received) {
        .message => |body| try message.answer(store, io, arena, body),
        .refused => |refusal| refusal,
    };
    withTimeout(io, options.send_timeout, message.Response.send, .{ response, out }) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.ConcurrencyUnavailable, error.Timeout => return,
    } catch return;

    // RFC 9112, 9.6: closing while the client is still sending, as it may be if
    // it was refused, can destroy the response before the client has read it.
    stream.shutdown(io, .send) catch return;
    _ = withTimeout(io, options.close_timeout, Io.Reader.discardRemaining, .{in}) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.ConcurrencyUnavailable, error.Timeout => return,
    } catch return;
}

const TimeoutError = Io.Event.WaitTimeoutError || Io.ConcurrentError;

/// Calls `function` in another task, and cancels it if it is not done in time.
fn withTimeout(
    io: Io,
    duration: Io.Duration,
    comptime function: anytype,
    args: std.meta.ArgsTuple(@TypeOf(function)),
) TimeoutError!@typeInfo(@TypeOf(function)).@"fn".return_type.? {
    const Task = struct {
        fn run(
            task_io: Io,
            done: *Io.Event,
            task_args: std.meta.ArgsTuple(@TypeOf(function)),
        ) @typeInfo(@TypeOf(function)).@"fn".return_type.? {
            defer done.set(task_io);
            return @call(.auto, function, task_args);
        }
    };
    // Starting and finishing a task allocates and frees; see `Shield`.
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);

    var done: Io.Event = .unset;
    var task = try io.concurrent(Task.run, .{ io, &done, args });
    const waited = waited: {
        _ = io.swapCancelProtection(protection);
        defer _ = io.swapCancelProtection(.blocked);
        break :waited done.waitTimeout(io, .{ .duration = .{ .raw = duration, .clock = .awake } });
    };
    waited catch |err| {
        _ = task.cancel(io) catch {};
        return err;
    };
    return task.await(io);
}

/// Keeps a request to cancel from being lost while memory is allocated.
///
/// A task is told only once that it is canceled. In debug builds the allocator
/// that `main` gets records stack traces, for which it takes a lock, and in Zig
/// 0.17.1 it ignores being told so there. The task would then go on to wait for
/// a client with no limit on the time. Blocked, the request stays until the task
/// next waits for something itself.
const Shield = struct {
    io: Io,
    child: Allocator,

    fn allocator(shield: *const Shield) Allocator {
        return .{ .ptr = @constCast(shield), .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const shield: *const Shield = @ptrCast(@alignCast(context));
        const protection = shield.io.swapCancelProtection(.blocked);
        defer _ = shield.io.swapCancelProtection(protection);
        return shield.child.rawAlloc(len, alignment, return_address);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, return_address: usize) bool {
        const shield: *const Shield = @ptrCast(@alignCast(context));
        const protection = shield.io.swapCancelProtection(.blocked);
        defer _ = shield.io.swapCancelProtection(protection);
        return shield.child.rawResize(memory, alignment, new_len, return_address);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, return_address: usize) ?[*]u8 {
        const shield: *const Shield = @ptrCast(@alignCast(context));
        const protection = shield.io.swapCancelProtection(.blocked);
        defer _ = shield.io.swapCancelProtection(protection);
        return shield.child.rawRemap(memory, alignment, new_len, return_address);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const shield: *const Shield = @ptrCast(@alignCast(context));
        const protection = shield.io.swapCancelProtection(.blocked);
        defer _ = shield.io.swapCancelProtection(protection);
        shield.child.rawFree(memory, alignment, return_address);
    }
};

test "a cancelation is not lost while allocating" {
    const io = std.testing.io;
    const Task = struct {
        /// An allocator that, like the one described above, swallows it.
        fn swallow(task_io: *anyopaque, _: usize, _: std.mem.Alignment, _: usize) ?[*]u8 {
            const the_io: *const Io = @ptrCast(@alignCast(task_io));
            the_io.sleep(.fromMilliseconds(20), .awake) catch {};
            return null;
        }
        fn run(task_io: Io, started: *Io.Event) Io.Cancelable!void {
            var vtable = Allocator.failing.vtable.*;
            vtable.alloc = swallow;
            const shield: Shield = .{ .io = task_io, .child = .{ .ptr = @constCast(&task_io), .vtable = &vtable } };
            started.set(task_io);
            for (0..5) |_| _ = shield.allocator().alloc(u8, 1) catch {};
            try task_io.checkCancel();
        }
    };
    var started: Io.Event = .unset;
    var task = try io.concurrent(Task.run, .{ io, &started });
    try started.wait(io);
    try std.testing.expectError(error.Canceled, task.cancel(io));
}
