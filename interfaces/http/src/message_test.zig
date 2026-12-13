//! Drives `receive` and `answer` from memory: every status, header rule and limit.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const io = testing.io;
const mcp = @import("comb").mcp;
const message = @import("message.zig");
const client = @import("test_client.zig");

const ping = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}";
const pong = "{\"jsonrpc\":\"2.0\",\"result\":{},\"id\":1}";
const notification = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}";

fn openStore(arena: Allocator) !*mcp.Store {
    var diagnostic: mcp.Diagnostic = .{};
    return .open(io, testing.allocator, arena, .{
        .backend = .{ .memory = .{ .notes = &.{} } },
    }, &diagnostic);
}

/// What the server sends back for `request`, read through a buffer of
/// `buffer_len` bytes.
fn respond(arena: Allocator, store: *mcp.Store, request: []const u8, buffer_len: usize, rules: message.Rules) ![]const u8 {
    var source: Io.Reader = .fixed(request);
    var in = source.limited(.unlimited, try arena.alloc(u8, buffer_len));
    var out: Io.Writer.Allocating = .init(arena);
    const response = switch (try message.receive(arena, &in.interface, &out.writer, rules)) {
        .message => |body| try message.answer(store, io, arena, body),
        .refused => |refusal| refusal,
    };
    try response.send(&out.writer);
    return out.written();
}

const Fixture = struct {
    arena_state: std.heap.ArenaAllocator,
    store: *mcp.Store,
    rules: message.Rules = .{},
    buffer_len: usize = 1024,

    fn init() !Fixture {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer arena_state.deinit();
        const store = try openStore(arena_state.allocator());
        return .{ .arena_state = arena_state, .store = store };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.store.close(io);
        fixture.arena_state.deinit();
    }

    fn send(fixture: *Fixture, request: []const u8) !client.Response {
        const arena = fixture.arena_state.allocator();
        return .parse(try respond(arena, fixture.store, request, fixture.buffer_len, fixture.rules));
    }

    fn expectStatus(fixture: *Fixture, status: u16, request: []const u8) !void {
        errdefer std.debug.print("in answer to:\n{s}\n", .{request[0..@min(request.len, 500)]});
        const response = try fixture.send(request);
        try testing.expectEqual(status, response.status);
        // A refusal always says why, in plain text.
        if (status >= 400) {
            try testing.expect(response.body.len > 0);
            try testing.expectEqualStrings("text/plain", response.header("content-type").?);
        }
        const length = try std.fmt.parseInt(usize, response.header("content-length").?, 10);
        try testing.expectEqual(length, response.body.len);
    }

    /// A correct ping, but for `headers`, which come as well.
    fn expectWith(fixture: *Fixture, status: u16, comptime headers: []const u8) !void {
        try fixture.expectStatus(status, client.post_head ++ headers ++ content_length ++ ping);
    }
};

fn pingWith(arena: Allocator, name: []const u8, value: []const u8) ![]const u8 {
    return arena.print("{s}{s}: {s}\r\n{s}{s}", .{ client.post_head, name, value, content_length, ping });
}

const content_length = std.fmt.comptimePrint("content-length: {d}\r\n\r\n", .{ping.len});

test "a request gets JSON, and a notification 202 with no body" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena_state.allocator();
    for ([_]usize{ 200, 1024, 16 * 1024 }) |buffer_len| {
        fixture.buffer_len = buffer_len;
        const answered = try fixture.send(try client.post(arena, ping));
        try testing.expectEqual(200, answered.status);
        try testing.expectEqualStrings("application/json", answered.header("content-type").?);
        try testing.expectEqualStrings(pong, answered.body);

        const accepted = try fixture.send(try client.post(arena, notification));
        try testing.expectEqual(202, accepted.status);
        try testing.expectEqualStrings("0", accepted.header("content-length").?);
        try testing.expectEqualStrings("", accepted.body);
        // Sessions are optional, and there are none here.
        try testing.expectEqual(null, answered.header("mcp-session-id"));
    }
}

test "what the core cannot make sense of is its to answer, with 200" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena_state.allocator();
    for ([_][]const u8{ "", "not json", "{\"result\":", "[]", "[" ++ ping ++ "]", "{\"id\":1}", "\xff" }) |body| {
        const response = try fixture.send(try client.post(arena, body));
        try testing.expectEqual(200, response.status);
        try testing.expectEqualStrings("application/json", response.header("content-type").?);
        try testing.expect(std.mem.find(u8, response.body, "\"error\":{\"code\":-32") != null);
    }
}

test "a JSON-RPC response is refused, as nothing was asked" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena_state.allocator();
    try fixture.expectStatus(400, try client.post(arena, pong));
    try fixture.expectStatus(400, try client.post(arena, "{\"error\":{\"code\":1,\"message\":\"\"},\"id\":1}"));
    // Not one, though it has such a member.
    try fixture.expectStatus(200, try client.post(arena, "{\"jsonrpc\":\"2.0\",\"result\":1,\"id\":1,\"method\":\"ping\"}"));
    try fixture.expectStatus(200, try client.post(arena, "{\"params\":{\"result\":1}}"));
}

test "paths" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    for ([_][]const u8{ "/", "/mcp/", "/MCP", "/mcp2", "*" }) |target| {
        const arena = fixture.arena_state.allocator();
        try fixture.expectStatus(404, try arena.print("POST {s} HTTP/1.1\r\nhost: a\r\n\r\n", .{target}));
        try fixture.expectStatus(404, try arena.print("GET {s} HTTP/1.1\r\nhost: a\r\n\r\n", .{target}));
    }
    try fixture.expectStatus(200, "POST /mcp?a=/b HTTP/1.1\r\nhost: a\r\ncontent-type: application/json\r\n" ++ content_length ++ ping);
}

test "methods" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    for ([_][]const u8{ "GET", "DELETE", "PUT", "OPTIONS", "PATCH" }) |method| {
        const request = try fixture.arena_state.allocator().print("{s} /mcp HTTP/1.1\r\nhost: a\r\naccept: text/event-stream\r\n\r\n", .{method});
        try fixture.expectStatus(405, request);
        try testing.expectEqualStrings("POST", (try fixture.send(request)).header("allow").?);
    }
    const head = try fixture.send("HEAD /mcp HTTP/1.1\r\nhost: a\r\n\r\n");
    try testing.expectEqual(405, head.status);
    try testing.expectEqualStrings("", head.body);
    try fixture.expectStatus(501, "BREW /mcp HTTP/1.1\r\nhost: a\r\n\r\n");
}

test "Origin" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.rules.allow_origins = &.{ "https://notes.example", "http://a.example:81" };
    const allowed = [_][]const u8{
        "http://localhost",  "https://LOCALHOST:3000", "http://127.0.0.1:8080", "http://127.1.2.3",    "http://[::1]",
        "http://[::1]:8080", "https://notes.example",  "https://Notes.Example", "http://a.example:81",
    };
    const refused = [_][]const u8{
        "null",                   "",                        "http://evil.example",           "http://localhost.evil.example",
        "http://127.0.0.1.evil",  "http://evil.example:127", "http://localhost@evil.example", "http://localhost:80.evil.example",
        "http://192.168.0.1",     "http://[::2]",            "http://[0:ff::1]",              "file://localhost",
        "http://notes.example",   "https://notes.example:1", "http://a.example",              "localhost",
        "http://localhost:99999", "http://localhost/",       "http://[::1",
    };
    const arena = fixture.arena_state.allocator();
    for (allowed) |origin|
        try fixture.expectStatus(200, try pingWith(arena, "origin", origin));
    for (refused) |origin| {
        try fixture.expectStatus(403, try pingWith(arena, "origin", origin));
        // It comes before every other check.
        try fixture.expectStatus(403, try arena.print("GET /nope HTTP/1.1\r\nOrigin: {s}\r\n\r\n", .{origin}));
    }
    try fixture.expectWith(403, "origin: http://localhost\r\norigin: http://evil.example\r\n");
}

test "MCP-Protocol-Version" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena_state.allocator();
    for (mcp.protocol_versions) |version|
        try fixture.expectStatus(200, try pingWith(arena, "mcp-protocol-version", version));
    try fixture.expectWith(200, "");
    inline for (.{ "2026-07-28", "2025-03-26", "", "nonsense" }) |version|
        try fixture.expectWith(400, "MCP-Protocol-Version: " ++ version ++ "\r\n");
    const refused = try fixture.send(client.post_head ++ "MCP-Protocol-Version: 1\r\n" ++ content_length ++ ping);
    for (mcp.protocol_versions) |version| try testing.expect(std.mem.find(u8, refused.body, version) != null);
}

test "Content-Type" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const start = "POST /mcp HTTP/1.1\r\nhost: a\r\n";
    inline for (.{ "application/json", "Application/JSON", "application/json; charset=utf-8", "application/json ;a=b" }) |content_type|
        try fixture.expectStatus(200, start ++ "content-type: " ++ content_type ++ "\r\n" ++ content_length ++ ping);
    inline for (.{ "text/plain", "application/jsonp", "application/json-rpc", "", "text/plain; application/json" }) |content_type|
        try fixture.expectStatus(415, start ++ "content-type: " ++ content_type ++ "\r\n" ++ content_length ++ ping);
    try fixture.expectStatus(415, start ++ content_length ++ ping);
    try fixture.expectWith(415, "content-encoding: gzip\r\n");
    try fixture.expectWith(415, "content-encoding: br\r\n");
}

test "Accept" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const start = "POST /mcp HTTP/1.1\r\nhost: a\r\ncontent-type: application/json\r\n";
    try fixture.expectStatus(200, start ++ content_length ++ ping);
    inline for (.{
        "application/json",                              "application/json, text/event-stream", "text/event-stream,Application/Json;q=0.5",
        "*/*",                                           "application/*;q=0.1",                 "text/html;q=0, application/json;q=1",
        "text/event-stream\r\naccept: application/json",
    }) |accept| try fixture.expectStatus(200, start ++ "accept: " ++ accept ++ "\r\n" ++ content_length ++ ping);
    inline for (.{ "text/event-stream", "text/*", "", "application/json;q=0", "application/json; q=0.0" }) |accept|
        try fixture.expectStatus(406, start ++ "accept: " ++ accept ++ "\r\n" ++ content_length ++ ping);
}

test "Expect" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena_state.allocator();
    const expecting = client.post_head ++ "expect: 100-continue\r\n";
    const bytes = try respond(arena, fixture.store, expecting ++ content_length ++ ping, 1024, .{});
    const after = std.mem.cutPrefix(u8, bytes, "HTTP/1.1 100 Continue\r\n\r\n") orelse return error.NotTold;
    try testing.expectEqualStrings(pong, (try client.Response.parse(after)).body);
    // Refused without asking for the body, which is the point of asking.
    try fixture.expectStatus(413, expecting ++ "content-length: 999999999999\r\n\r\n");
    try fixture.expectWith(417, "expect: miracles\r\n");
}

test "malformed HTTP" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    for ([_][]const u8{
        "nonsense\r\n\r\n",
        "POST /mcp\r\n\r\n",
        "POST /mcp HTTP/2.0\r\nhost: a\r\n\r\n",
        "POST /mcp HTTP/1.1\r\n: no name\r\n\r\n",
        "POST /mcp HTTP/1.1\nhost: a\n\n",
        "POST /mcp HTTP/1.1\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nhost: a\r\nhost: b\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nhost: a\r\norigin : http://evil.example\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nhost: a\r\n",
        client.post_head ++ "content-length: 5\r\ncontent-length: 5\r\n\r\n12345",
        client.post_head ++ "content-length: -5\r\n\r\n12345",
        client.post_head ++ "content-length: +5\r\n\r\n12345",
        client.post_head ++ "content-length: 1_0\r\n\r\n1234567890",
        client.post_head ++ "content-length: 5\r\ntransfer-encoding: chunked\r\n\r\n0\r\n\r\n",
        // Cut short, though what there is would be a whole message.
        client.post_head ++ "content-length: 100\r\n\r\n" ++ ping,
    }) |request| try fixture.expectStatus(400, request);
}

test "chunked bodies" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const start = client.post_head ++ "transfer-encoding: chunked\r\n\r\n";
    const split = std.fmt.comptimePrint("5;name=value\r\n{s}\r\n{X}\r\n{s}\r\n", .{ ping[0..5], ping.len - 5, ping[5..] });
    try testing.expectEqualStrings(pong, (try fixture.send(start ++ split ++ "0\r\n\r\n")).body);
    try testing.expectEqualStrings(pong, (try fixture.send(start ++ split ++ "0\r\ntrailer: yes\r\n\r\n")).body);
    inline for (.{
        "",        "5",                          "x\r\n",               "-1\r\n",  "+1\r\na\r\n0\r\n\r\n", "\r\n\r\n",
        "5\r\nab", "5\r\n12345six\r\n0\r\n\r\n", "5\r\n12345\r\n0\r\n", "1_0\r\n", split,
    }) |body| try fixture.expectStatus(400, start ++ body);
    // std's own reader of these panics on the first.
    inline for (.{ "ffffffffffffffff\r\nabc", "fffffffffffffffff\r\nabc", "7fffffffffffffff\r\nabc" }) |body|
        try fixture.expectStatus(413, start ++ body);
}

test "the size of the body" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.rules.max_body_len = ping.len;
    const arena = fixture.arena_state.allocator();
    try fixture.expectStatus(200, try client.post(arena, ping));
    try fixture.expectStatus(413, try client.post(arena, ping ++ " "));
    const chunked = client.post_head ++ "transfer-encoding: chunked\r\n\r\n";
    const whole = std.fmt.comptimePrint("{x}\r\n{s}\r\n", .{ ping.len, ping });
    try fixture.expectStatus(200, chunked ++ whole ++ "0\r\n\r\n");
    try fixture.expectStatus(413, chunked ++ whole ++ "1\r\n \r\n0\r\n\r\n");
    // By default, what the core takes and no more.
    try testing.expectEqual(16 * 1024 * 1024, (message.Rules{}).max_body_len);
}

test "the size of the head" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const padding: [1024]u8 = @splat('a');
    const request = client.post_head ++ "x: " ++ padding ++ "\r\n" ++ content_length ++ ping;
    try fixture.expectStatus(431, request);
    fixture.buffer_len = 2048;
    try fixture.expectStatus(200, request);
}

test "a connection closed unused needs no answer" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try testing.expectError(error.Disconnected, fixture.send(""));
}

test "running out of memory is a 500" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const request = try client.post(fixture.arena_state.allocator(), ping);
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = fail_index });
        var request_arena: std.heap.ArenaAllocator = .init(failing.allocator());
        defer request_arena.deinit();
        var in: Io.Reader = .fixed(request);
        const response = switch (try message.receive(request_arena.allocator(), &in, undefined, .{})) {
            .message => |body| try message.answer(fixture.store, io, request_arena.allocator(), body),
            .refused => |refusal| refusal,
        };
        if (!failing.has_induced_failure) break try testing.expectEqual(.ok, response.status);
        try testing.expectEqual(.internal_server_error, response.status);
    }
    try testing.expect(fail_index > 0);
}

test "no input makes it crash" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const seeds = [_][]const u8{
        client.post_head ++ "origin: http://[::1]:80\r\nmcp-protocol-version: 2025-11-25\r\nexpect: 100-continue\r\n" ++ content_length ++ ping,
        client.post_head ++ "transfer-encoding: chunked\r\n\r\n5\r\n12345\r\nff;a\r\n\r\n0\r\na: b\r\n\r\n",
    };
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    var scratch: std.heap.ArenaAllocator = .init(testing.allocator);
    defer scratch.deinit();
    for (0..20_000) |i| {
        _ = scratch.reset(.retain_capacity);
        const arena = scratch.allocator();
        const request = try arena.dupe(u8, seeds[i % seeds.len]);
        for (0..random.uintLessThan(usize, 4) + 1) |_| {
            const at = random.uintLessThan(usize, request.len);
            request[at] = if (random.boolean()) random.int(u8) else "\r\n:;, 0f/"[random.uintLessThan(usize, 9)];
        }
        const cut = if (random.boolean()) request.len else random.uintAtMost(usize, request.len);
        const bytes = respond(arena, fixture.store, request[0..cut], 1024, .{}) catch |err| switch (err) {
            error.Disconnected => continue,
            else => |e| return e,
        };
        const after = std.mem.cutPrefix(u8, bytes, "HTTP/1.1 100 Continue\r\n\r\n") orelse bytes;
        _ = try client.Response.parse(after);
    }
}
