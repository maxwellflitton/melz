//! Drives `serve` over loopback: connections, time limits, and memory.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = Io.net;
const testing = std.testing;
const io = testing.io;
const mcp = @import("comb").mcp;
const server = @import("server.zig");
const client = @import("test_client.zig");

const ping = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}";
const pong = "{\"jsonrpc\":\"2.0\",\"result\":{},\"id\":1}";

/// Long enough never to be reached by accident.
const ample: Io.Duration = .fromSeconds(60);
const patient: server.Options = .{ .receive_timeout = ample, .send_timeout = ample, .close_timeout = ample };

/// A server for an empty vault, on a free port.
const Running = struct {
    arena_state: std.heap.ArenaAllocator,
    store: *mcp.Store,
    listener: net.Server,
    task: Io.Future(net.Server.AcceptError!void),

    /// `running` must stay where it is until `stop`.
    fn start(running: *Running, gpa: Allocator, options: server.Options) !void {
        running.arena_state = .init(testing.allocator);
        errdefer running.arena_state.deinit();
        var diagnostic: mcp.Diagnostic = .{};
        running.store = try .open(io, testing.allocator, running.arena_state.allocator(), .{
            .backend = .{ .memory = .{ .notes = &.{} } },
        }, &diagnostic);
        errdefer running.store.close(io);
        running.listener = try server.listen(io, .{ .ip4 = .loopback(0) });
        errdefer running.listener.deinit(io);
        running.task = try io.concurrent(server.serve, .{ running.store, io, gpa, &running.listener, options });
    }

    fn stop(running: *Running) void {
        testing.expectError(error.Canceled, running.task.cancel(io)) catch @panic("the server had stopped");
        running.listener.deinit(io);
        running.store.close(io);
        running.arena_state.deinit();
    }

    fn connect(running: *Running) !net.Stream {
        return client.connect(io, running.listener.socket.address);
    }

    fn expectPong(running: *Running) !void {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const response = try client.exchange(io, arena, running.listener.socket.address, try client.post(arena, ping));
        try testing.expectEqual(200, response.status);
        try testing.expectEqualStrings(pong, response.body);
    }
};

test "a stalled client holds up nobody else" {
    var running: Running = undefined;
    try running.start(testing.allocator, patient);
    defer running.stop();
    const arena = running.arena_state.allocator();

    const silent = try running.connect();
    defer silent.close(io);
    const stalled = try running.connect();
    defer stalled.close(io);
    const request = try client.post(arena, ping);
    const half = request.len - ping.len / 2;
    try client.write(io, stalled, request[0..half]);

    for (0..5) |_| try running.expectPong();

    // The stalled one was not forgotten.
    try client.write(io, stalled, request[half..]);
    try testing.expectEqualStrings(pong, (try client.readResponse(io, arena, stalled)).body);
}

test "a request that takes too long is a 408" {
    var running: Running = undefined;
    var options = patient;
    options.receive_timeout = .fromMilliseconds(50);
    try running.start(testing.allocator, options);
    defer running.stop();
    const arena = running.arena_state.allocator();
    for ([_][]const u8{ "", "POST /mcp HT", client.post_head ++ "content-length: 5\r\n\r\n123" }) |start| {
        const stream = try running.connect();
        defer stream.close(io);
        try client.write(io, stream, start);
        try testing.expectEqual(408, (try client.readResponse(io, arena, stream)).status);
    }
}

test "past the limit, connections wait their turn" {
    var running: Running = undefined;
    var options = patient;
    options.max_connections = 2;
    try running.start(testing.allocator, options);
    defer running.stop();

    const first = try running.connect();
    const second = try running.connect();
    defer second.close(io);

    var answered: Io.Event = .unset;
    var third = try io.concurrent(pongThenSet, .{ &running, &answered });
    defer third.cancel(io) catch {};
    const a_while: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(100), .clock = .awake } };
    try testing.expectError(error.Timeout, answered.waitTimeout(io, a_while));
    first.close(io);
    try third.await(io);
}

fn pongThenSet(running: *Running, answered: *Io.Event) !void {
    defer answered.set(io);
    try running.expectPong();
}

test "a client that does not take its response is let go" {
    var running: Running = undefined;
    var options = patient;
    options.max_connections = 1;
    options.send_timeout = .fromMilliseconds(100);
    options.close_timeout = .fromMilliseconds(100);
    try running.start(testing.allocator, options);
    defer running.stop();
    const arena = running.arena_state.allocator();

    // The id comes back in the response, which then is more than the system will
    // hold for a client that does not read.
    const id = try arena.alloc(u8, 15 * 1024 * 1024);
    @memset(id, 'a');
    const stream = try running.connect();
    defer stream.close(io);
    try client.write(io, stream, try client.post(arena, try arena.print("{{\"jsonrpc\":\"2.0\",\"method\":\"ping\",\"id\":\"{s}\"}}", .{id})));

    // There is only room for one, so this is answered once the other is gone.
    try running.expectPong();
}

test "a client still sending when it is refused can read why" {
    var running: Running = undefined;
    try running.start(testing.allocator, patient);
    defer running.stop();
    const arena = running.arena_state.allocator();
    const body = try arena.alloc(u8, 17 * 1024 * 1024);
    @memset(body, ' ');
    const response = try client.exchange(io, arena, running.listener.socket.address, try client.post(arena, body));
    try testing.expectEqual(413, response.status);
}

test "memory does not grow with the number of requests" {
    var counting: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;
    defer testing.expectEqual(.ok, counting.deinit()) catch @panic("leak");
    {
        var running: Running = undefined;
        try running.start(counting.allocator(), patient);
        defer running.stop();
        for (0..200) |_| try running.expectPong();
        // The last connection may still be closing.
        for (0..1000) |_| {
            if (@atomicLoad(usize, &counting.total_requested_bytes, .monotonic) == 0) break;
            try io.sleep(.fromMilliseconds(10), .awake);
        } else return error.MemoryHeld;
    }
}

test "a port is free again as soon as the server stops, and not before" {
    var first: Running = undefined;
    try first.start(testing.allocator, patient);
    const address = first.listener.socket.address;
    {
        defer first.stop();
        try first.expectPong();
        try testing.expectError(error.AddressInUse, server.listen(io, address));
    }
    var again = try server.listen(io, address);
    again.deinit(io);
}
