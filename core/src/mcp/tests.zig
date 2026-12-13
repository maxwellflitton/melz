//! Tests of the store and the handler that the conformance cases cannot hold.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json = std.json;
const testing = std.testing;
const io = testing.io;
const mcp = @import("root.zig");

const one_note =
    \\{"backend":"memory","notes":[{"key":"a.md","body":"alpha","modified":1}]}
;

/// Opens a store from JSON. The config is gone by the time this returns.
fn openStore(gpa: Allocator, config_json: []const u8) !*mcp.Store {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diagnostic: mcp.Diagnostic = .{};
    const config: mcp.Config = try .parse(arena, config_json, &diagnostic);
    return .open(io, gpa, arena, config, &diagnostic);
}

fn expectResponse(store: *mcp.Store, expected: ?[]const u8, request: []const u8) !void {
    const response = try mcp.handle(store, io, testing.allocator, request);
    defer if (response) |bytes| testing.allocator.free(bytes);
    if (expected) |text| try testing.expectEqualStrings(text, response orelse return error.NoResponse) else try testing.expectEqual(null, response);
}

fn expectOpenFailure(expected: mcp.OpenError, message: []const u8, config_json: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diagnostic: mcp.Diagnostic = .{};
    const result: mcp.OpenError!void = result: {
        const config = mcp.Config.parse(arena, config_json, &diagnostic) catch |err| break :result err;
        const store = mcp.Store.open(io, testing.allocator, arena, config, &diagnostic) catch |err| break :result err;
        store.close(io);
    };
    try testing.expectError(expected, result);
    try testing.expectEqualStrings(message, diagnostic.message.?);
}

test "a bad config is explained" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "invalid config: not valid JSON", "" },
        .{ "invalid config: not valid JSON", "{\"backend\":" },
        .{ "invalid config: config must be an object", "[]" },
        .{ "invalid config: a field is repeated", "{\"read_only\":true,\"read_only\":false}" },
        .{ "invalid config: `backend` is required", "{}" },
        .{ "invalid config: `backend` must be a string", "{\"backend\":1}" },
        .{ "unknown backend: \"s3\"; use \"disk\" or \"memory\"", "{\"backend\":\"s3\",\"bucket\":\"b\"}" },
        .{ "invalid config: `root` is required", "{\"backend\":\"disk\"}" },
        .{ "invalid config: `root` must be a string", "{\"backend\":\"disk\",\"root\":null}" },
        .{ "invalid config: `root` is not a path", "{\"backend\":\"disk\",\"root\":\"\"}" },
        .{ "invalid config: `root` is not a path", "{\"backend\":\"disk\",\"root\":\"a\\u0000b\"}" },
        .{ "invalid config: unknown field `readonly`", "{\"backend\":\"disk\",\"root\":\".\",\"readonly\":true}" },
        .{ "invalid config: `read_only` must be a boolean", "{\"backend\":\"disk\",\"root\":\".\",\"read_only\":\"yes\"}" },
        .{ "invalid config: `notes` is required", "{\"backend\":\"memory\"}" },
        .{ "invalid config: `notes` must be an array", "{\"backend\":\"memory\",\"notes\":{}}" },
        .{ "invalid config: notes[0] must be an object", "{\"backend\":\"memory\",\"notes\":[1]}" },
        .{ "invalid notes[0]: `modified` is required", "{\"backend\":\"memory\",\"notes\":[{\"key\":\"a.md\",\"body\":\"\"}]}" },
        .{ "invalid notes[0]: `modified` must be a 64-bit integer", "{\"backend\":\"memory\",\"notes\":[{\"key\":\"a.md\",\"body\":\"\",\"modified\":1.5}]}" },
        .{ "invalid config: a key in `notes` is not a valid path", "{\"backend\":\"memory\",\"notes\":[{\"key\":\"../a.md\",\"body\":\"\",\"modified\":1}]}" },
        .{
            "invalid config: a key in `notes` is repeated",
            "{\"backend\":\"memory\",\"notes\":[{\"key\":\"a.md\",\"body\":\"\",\"modified\":1},{\"key\":\"a.md\",\"body\":\"\",\"modified\":1}]}",
        },
    }) |case| {
        errdefer std.debug.print("config: {s}\n", .{case[1]});
        try expectOpenFailure(error.InvalidConfig, case[0], case[1]);
    }
}

test "a disk store reads and writes files under its root" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.md", .data = "alpha" });
    var buffer: [512]u8 = undefined;
    const root = try std.fmt.bufPrint(&buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});

    var config_buffer: [1024]u8 = undefined;
    const store = try openStore(testing.allocator, try std.fmt.bufPrint(&config_buffer,
        \\{{"backend":"disk","root":"{s}","read_only":false}}
    , .{root}));
    defer store.close(io);

    const read = (try mcp.handle(store, io, testing.allocator,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"a"}}}
    )).?;
    defer testing.allocator.free(read);
    try testing.expect(std.mem.find(u8, read, "\"body\":\"alpha\"") != null);

    const written = (try mcp.handle(store, io, testing.allocator,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"write_note","arguments":{"path":"sub/b.md","content":"beta\n"}}}
    )).?;
    defer testing.allocator.free(written);
    const on_disk = try tmp.dir.readFileAlloc(io, "sub/b.md", testing.allocator, .unlimited);
    defer testing.allocator.free(on_disk);
    try testing.expectEqualStrings("beta\n", on_disk);
}

test "a root that cannot be opened is explained" {
    try expectOpenFailure(
        error.RootNotFound,
        "root does not exist: no/such/directory",
        "{\"backend\":\"disk\",\"root\":\"no/such/directory\"}",
    );
    try expectOpenFailure(
        error.RootNotFound,
        "root is not a directory: build.zig",
        "{\"backend\":\"disk\",\"root\":\"build.zig\"}",
    );
}

test "bytes that are not a request get an error response" {
    const store = try openStore(testing.allocator, one_note);
    defer store.close(io);
    const parse_error = "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32700,\"message\":\"Parse error\"},\"id\":null}";
    try expectResponse(store, parse_error, "");
    try expectResponse(store, parse_error, "{");
    try expectResponse(store, parse_error, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\xff\"}");
    try expectResponse(store,
        \\{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request","data":"batches are not supported"},"id":null}
    , "[]");
}

test "a request sent as a notification is neither answered nor carried out" {
    const store = try openStore(testing.allocator, one_note);
    defer store.close(io);
    try expectResponse(store, null,
        \\{"jsonrpc":"2.0","method":"tools/call","params":{"name":"delete_note","arguments":{"path":"a.md"}}}
    );
    const response = (try mcp.handle(store, io, testing.allocator,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"a.md"}}}
    )).?;
    defer testing.allocator.free(response);
    try testing.expect(std.mem.find(u8, response, "\"isError\":false") != null);
}

test "a client cannot set the clock" {
    const store = try openStore(testing.allocator, one_note);
    defer store.close(io);
    // The note is from 1970. If `now` were used, it would be recent.
    const response = (try mcp.handle(store, io, testing.allocator,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"recent_changes","arguments":{"since":"24h","now":1}}}
    )).?;
    defer testing.allocator.free(response);
    try testing.expect(std.mem.find(u8, response, "\"total\":0") != null);
}

test "handle waits for the store's mutex" {
    const store = try openStore(testing.allocator, one_note);
    defer store.close(io);
    store.mutex.lockUncancelable(io);
    var waiting = try io.concurrent(mcp.handle, .{ store, io, testing.allocator, @as([]const u8, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}") });
    // Waiting for the mutex is the only thing a ping can be canceled in.
    const result = waiting.cancel(io);
    store.mutex.unlock(io);
    defer if (result) |response| {
        if (response) |bytes| testing.allocator.free(bytes);
    } else |_| {};
    try testing.expectError(error.Canceled, result);
    // The canceled call has not left it locked.
    try expectResponse(store, "{\"jsonrpc\":\"2.0\",\"result\":{},\"id\":2}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}");
}

fn openAndClose(gpa: Allocator) !void {
    const store = try openStore(gpa, one_note);
    store.close(io);
}

fn handleAndFree(gpa: Allocator, store: *mcp.Store, request: []const u8) !void {
    const response = try mcp.handle(store, io, gpa, request) orelse return;
    gpa.free(response);
}

test "out of memory is reported and leaks nothing" {
    try testing.checkAllAllocationFailures(testing.allocator, openAndClose, .{});
    const store = try openStore(testing.allocator, one_note);
    defer store.close(io);
    for (seeds) |request| {
        try testing.checkAllAllocationFailures(testing.allocator, handleAndFree, .{ store, request });
    }
}

/// None of these changes the store.
const seeds = [_][]const u8{
    \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}
    ,
    \\{"jsonrpc":"2.0","id":1,"method":"tools/list"}
    ,
    \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"a","section":null}}}
    ,
    \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"browse","arguments":{"path":"","depth":2}}}
    ,
    \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search","arguments":{"query":"alpha","limit":"5"}}}
    ,
    \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"recent_changes","arguments":{"since":"7d"}}}
    ,
    \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nope"}}
};

test "mutated requests always get a JSON response or none" {
    const store = try openStore(testing.allocator, one_note);
    defer store.close(io);
    var prng: std.Random.DefaultPrng = .init(0x6d6370);
    const random = prng.random();
    const interesting = "{}[]\",:\\u019-+.eE \n\x00\x80\xff";
    for (0..3_000) |_| {
        var buffer: [256]u8 = undefined;
        const seed = seeds[random.uintLessThan(usize, seeds.len)];
        const request = buffer[0..seed.len];
        @memcpy(request, seed);
        for (0..random.intRangeAtMost(usize, 1, 3)) |_| {
            request[random.uintLessThan(usize, request.len)] = interesting[random.uintLessThan(usize, interesting.len)];
        }
        errdefer std.debug.print("request: {s}\n", .{request});
        const response = try mcp.handle(store, io, testing.allocator, request) orelse continue;
        defer testing.allocator.free(response);
        try testing.expect(try json.validate(testing.allocator, response));
    }
}
