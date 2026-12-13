//! The stdio transport: one JSON-RPC message per line, in and out.
//! https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#stdio
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const mcp = @import("comb").mcp;

/// `ReadFailed` and `WriteFailed` are about `in` and `out`, which know more.
pub const Error = mcp.HandleError || error{ ReadFailed, WriteFailed };

/// Answers every line of `in` on `out`, until `in` ends. Lines may be any
/// length, and the last needs no newline. `out` is flushed after each response.
pub fn serve(store: *mcp.Store, io: Io, gpa: Allocator, in: *Io.Reader, out: *Io.Writer) Error!void {
    var line: Io.Writer.Allocating = .init(gpa);
    defer line.deinit();
    while (true) {
        line.clearRetainingCapacity();
        _ = in.streamDelimiterEnding(&line.writer, '\n') catch |err| switch (err) {
            error.ReadFailed => return error.ReadFailed,
            // Writing to memory fails only when there is none.
            error.WriteFailed => return error.OutOfMemory,
        };
        // What stopped the read is still buffered: a newline, or nothing.
        const ended = in.bufferedLen() == 0;
        if (ended and line.written().len == 0) return;
        if (!ended) in.toss(1);

        if (try mcp.handle(store, io, gpa, line.written())) |response| {
            defer gpa.free(response);
            std.debug.assert(std.mem.findScalar(u8, response, '\n') == null);
            try out.writeAll(response);
            try out.writeByte('\n');
            try out.flush();
        }
        if (ended) return;
    }
}

const testing = std.testing;

fn openStore(arena: Allocator) !*mcp.Store {
    var diagnostic: mcp.Diagnostic = .{};
    return .open(testing.io, testing.allocator, arena, .{
        .backend = .{ .memory = .{ .notes = &.{} } },
    }, &diagnostic);
}

/// Serves `input` through a read buffer of `buffer_len` bytes.
fn expectOutput(input: []const u8, buffer_len: usize, expected: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const store = try openStore(arena);
    defer store.close(testing.io);

    var source: Io.Reader = .fixed(input);
    var in = source.limited(.unlimited, try arena.alloc(u8, buffer_len));
    var out: Io.Writer.Allocating = .init(arena);
    try serve(store, testing.io, testing.allocator, &in.interface, &out.writer);
    try testing.expectEqualStrings(expected, out.written());
}

const ping = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}";
const pong = "{\"jsonrpc\":\"2.0\",\"result\":{},\"id\":1}\n";
const notification = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}";

test "one line out for each request, none for a notification" {
    for ([_]usize{ 1, 7, 4096 }) |buffer_len| {
        try expectOutput("", buffer_len, "");
        try expectOutput(ping ++ "\n", buffer_len, pong);
        try expectOutput(notification ++ "\n", buffer_len, "");
        try expectOutput(ping ++ "\n" ++ notification ++ "\n" ++ ping ++ "\n", buffer_len, pong ++ pong);
    }
}

test "CRLF, and a last line without a newline" {
    try expectOutput(ping ++ "\r\n" ++ ping, 16, pong ++ pong);
    try expectOutput(notification, 16, "");
}

test "a bad line is answered and the next still works" {
    const parse_error = "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32700,\"message\":\"Parse error\"},\"id\":null}\n";
    try expectOutput("not json\n" ++ ping ++ "\n", 16, parse_error ++ pong);
}

test "a line far longer than the buffer" {
    const padding: [1024 * 1024]u8 = @splat(' ');
    try expectOutput(&padding ++ ping ++ &padding ++ "\n" ++ ping ++ "\n", 64, pong ++ pong);
}

test "newlines in a note stay escaped" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const store = try openStore(arena);
    defer store.close(testing.io);

    var in: Io.Reader = .fixed(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"write_note","arguments":{"path":"a.md","content":"# A\n\nText\n"}}}
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"a.md"}}}
        \\
    );
    var out: Io.Writer.Allocating = .init(arena);
    try serve(store, testing.io, testing.allocator, &in, &out.writer);
    try testing.expectEqual(2, std.mem.countScalar(u8, out.written(), '\n'));
    try testing.expect(std.mem.find(u8, out.written(), "# A\\n\\nText") != null);
}

test "a closed output is an error" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const store = try openStore(arena_state.allocator());
    defer store.close(testing.io);

    var in: Io.Reader = .fixed(ping ++ "\n");
    var out: Io.Writer = .fixed(&.{});
    try testing.expectError(error.WriteFailed, serve(store, testing.io, testing.allocator, &in, &out));
}
