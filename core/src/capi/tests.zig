//! Calls the exported functions as C would, misuse included. The conformance
//! cases are run from C, in tests/capi/.
const std = @import("std");
const testing = std.testing;
const comb = @import("comb");
const c = @import("root.zig");
const Code = @import("code.zig").Code;
const Handle = @import("Handle.zig");

const empty_store = "{\"backend\":\"memory\",\"notes\":[]}";
const ping = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}";
const pong = "{\"jsonrpc\":\"2.0\",\"result\":{},\"id\":1}";

fn open(config: []const u8) !*Handle {
    var store: ?*Handle = null;
    try testing.expectEqual(.COMB_OK, c.comb_open(config.ptr, config.len, &store));
    return store.?;
}

/// Outputs that hold garbage, as uninitialised C variables would.
const Output = struct {
    ptr: ?[*]u8 = @ptrFromInt(0xdead),
    len: usize = 0xdead,

    fn expectNothing(output: Output) !void {
        try testing.expectEqual(null, output.ptr);
        try testing.expectEqual(0, output.len);
    }

    /// Frees the text.
    fn expectText(output: Output, expected: []const u8) !void {
        defer c.comb_free(output.ptr, output.len);
        const text = output.ptr orelse return error.NoText;
        try testing.expectEqualStrings(expected, text[0..output.len]);
        try testing.expectEqual(0, text[output.len]);
    }
};

fn expectResponse(store: *Handle, expected: ?[]const u8, request: []const u8) !void {
    var output: Output = .{};
    try testing.expectEqual(.COMB_OK, c.comb_handle(store, request.ptr, request.len, &output.ptr, &output.len));
    if (expected) |text| try output.expectText(text) else try output.expectNothing();
}

fn expectLastError(store: *Handle, expected: ?[]const u8) !void {
    var output: Output = .{};
    try testing.expectEqual(.COMB_OK, c.comb_last_error(store, &output.ptr, &output.len));
    if (expected) |text| try output.expectText(text) else try output.expectNothing();
}

test "versions match the module" {
    try testing.expectEqualStrings(comb.version, std.mem.span(c.comb_version()));
    try testing.expectEqual(comb.abi_version, c.comb_abi_version());
}

test "every number has a name" {
    try testing.expectEqualStrings("COMB_OK", std.mem.span(c.comb_strerror(0)));
    try testing.expectEqualStrings("COMB_ERR_INTERNAL", std.mem.span(c.comb_strerror(7)));
    for ([_]c_int{ -1, 8, std.math.minInt(c_int), std.math.maxInt(c_int) }) |number|
        try testing.expectEqualStrings("COMB_ERR_UNKNOWN", std.mem.span(c.comb_strerror(number)));
}

test "a request gets a response, a notification does not" {
    const store = try open(empty_store);
    defer c.comb_close(store);
    try expectResponse(store, pong, ping);
    try expectResponse(store, null, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}");
    try expectLastError(store, null);
}

test "requests that are not JSON get a parse error" {
    const store = try open(empty_store);
    defer c.comb_close(store);
    const parse_error = "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32700,\"message\":\"Parse error\"},\"id\":null}";
    for ([_][]const u8{ "", "{", "\x00", "\xff\xfe", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\xff\"}" }) |request|
        try expectResponse(store, parse_error, request);

    var output: Output = .{};
    try testing.expectEqual(.COMB_OK, c.comb_handle(store, null, 0, &output.ptr, &output.len));
    try output.expectText(parse_error);
}

test "a failed open says why" {
    const Case = struct { Code, []const u8, []const u8 };
    for ([_]Case{
        .{ .COMB_ERR_INVALID_CONFIG, "", "invalid config: not valid JSON" },
        .{ .COMB_ERR_INVALID_CONFIG, "{\"backend\":\"\xff\"}", "invalid config: not valid JSON" },
        .{ .COMB_ERR_INVALID_CONFIG, "{\"backend\":\"disk\"}", "invalid config: `root` is required" },
        .{ .COMB_ERR_ROOT_NOT_FOUND, "{\"backend\":\"disk\",\"root\":\"no/such/dir\"}", "root does not exist: no/such/dir" },
        .{ .COMB_ERR_ROOT_NOT_FOUND, "{\"backend\":\"disk\",\"root\":\"build.zig\"}", "root is not a directory: build.zig" },
    }) |case| {
        const code, const config, const message = case;
        var store: ?*Handle = null;
        try testing.expectEqual(code, c.comb_open(config.ptr, config.len, &store));
        defer c.comb_close(store);
        try expectLastError(store.?, message);

        // The handle holds the error and does nothing else.
        var output: Output = .{};
        try testing.expectEqual(code, c.comb_handle(store, ping.ptr, ping.len, &output.ptr, &output.len));
        try output.expectNothing();
        try testing.expectEqual(code, c.comb_handle(store, null, 1, null, null));
        try expectLastError(store.?, message);
    }
}

test "comb_open without its pointers" {
    var store: ?*Handle = @ptrFromInt(0xdea0);
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_open(null, 1, &store));
    try testing.expectEqual(null, store);
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_open(empty_store.ptr, empty_store.len, null));

    try testing.expectEqual(.COMB_ERR_INVALID_CONFIG, c.comb_open(null, 0, &store));
    c.comb_close(store);
}

test "comb_handle without its pointers" {
    const store = try open(empty_store);
    defer c.comb_close(store);

    var output: Output = .{};
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_handle(null, ping.ptr, ping.len, &output.ptr, &output.len));
    try output.expectNothing();

    output = .{};
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_handle(store, null, 1, &output.ptr, &output.len));
    try output.expectNothing();
    try expectLastError(store, "comb_handle: req is NULL but req_len is not 0");

    output = .{};
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_handle(store, ping.ptr, ping.len, &output.ptr, null));
    try testing.expectEqual(null, output.ptr);
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_handle(store, ping.ptr, ping.len, null, &output.len));
    try testing.expectEqual(0, output.len);
    try expectLastError(store, "comb_handle: out and out_len must not be NULL");

    // The store still works, and success does not clear the error.
    try expectResponse(store, pong, ping);
    try expectLastError(store, "comb_handle: out and out_len must not be NULL");
}

test "comb_last_error without its pointers" {
    const store = try open(empty_store);
    defer c.comb_close(store);
    var output: Output = .{};
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_last_error(null, &output.ptr, &output.len));
    try output.expectNothing();
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_last_error(store, null, &output.len));
    try testing.expectEqual(.COMB_ERR_INVALID_ARGUMENT, c.comb_last_error(store, &output.ptr, null));
    try expectLastError(store, null);
}

test "closing and freeing NULL do nothing" {
    c.comb_close(null);
    c.comb_free(null, 0);
    c.comb_free(null, 7);
}

test "a response outlives its store" {
    const store = try open(empty_store);
    var output: Output = .{};
    const code = c.comb_handle(store, ping.ptr, ping.len, &output.ptr, &output.len);
    c.comb_close(store);
    try testing.expectEqual(.COMB_OK, code);
    try output.expectText(pong);
}

test "a disk store reads and writes files" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [256]u8 = undefined;
    const config = try std.fmt.bufPrint(&buffer, "{{\"backend\":\"disk\",\"root\":\".zig-cache/tmp/{s}\"}}", .{&tmp.sub_path});
    const store = try open(config);
    defer c.comb_close(store);

    const write = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"write_note\"," ++
        "\"arguments\":{\"path\":\"dir/a.md\",\"content\":\"alpha\"}}}";
    var output: Output = .{};
    try testing.expectEqual(.COMB_OK, c.comb_handle(store, write.ptr, write.len, &output.ptr, &output.len));
    c.comb_free(output.ptr, output.len);
    const written = try tmp.dir.readFileAlloc(testing.io, "dir/a.md", testing.allocator, .unlimited);
    defer testing.allocator.free(written);
    try testing.expectEqualStrings("alpha", written);
}

test "running out of memory is an error, not a crash" {
    try testing.checkAllAllocationFailures(testing.allocator, openCallClose, .{empty_store});
    try testing.checkAllAllocationFailures(testing.allocator, openCallClose, .{"{\"backend\":\"s3\"}"});
}

fn openCallClose(gpa: std.mem.Allocator, config: []const u8) !void {
    const handle: *Handle = try .create(gpa, config);
    defer handle.destroy(gpa);
    switch (handle.state) {
        .open => {},
        .failed => return,
    }
    const response = try handle.call(gpa, ping);
    gpa.free(response.?);
}
