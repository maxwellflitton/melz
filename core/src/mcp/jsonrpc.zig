//! JSON-RPC 2.0 messages: parse one message from bytes, serialise one response
//! to bytes. https://www.jsonrpc.org/specification
//!
//! Ownership. Expected usage is one arena per message:
//!
//! - `parse` takes an arena. Everything in the returned `Message` lives in it
//!   and nothing is freed piecemeal; release it all by resetting or
//!   deinitialising the arena. The `Message` never points into the input, so
//!   the input may be freed as soon as `parse` returns.
//! - `serializeResult` and `serializeError` take any allocator and return one
//!   slice, owned by the caller and freed with that same allocator. They keep
//!   no reference to their arguments. Use a longer-lived allocator than the
//!   arena if the bytes must outlive the message.
//!
//! Choices the specification leaves open:
//!
//! - An id is a string, an integer of any size, or null. Numbers with a
//!   fraction or exponent are invalid ids.
//! - An invalid message that still carries a usable id gets that id in its
//!   error response. Otherwise the id is null.
//! - A repeated member name takes its last value. Unknown members are ignored.
//! - `params`, if present, must be an array or an object; null is invalid.
//! - Batches, and input over the size or depth limit, are invalid requests.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Scanner = std.json.Scanner;
const Stringify = std.json.Stringify;
const Value = std.json.Value;
const Writer = std.Io.Writer;

/// Standard error codes.
pub const code = struct {
    pub const parse_error: i64 = -32700;
    pub const invalid_request: i64 = -32600;
    pub const method_not_found: i64 = -32601;
    pub const invalid_params: i64 = -32602;
    pub const internal_error: i64 = -32603;
};

pub const Error = struct {
    code: i64,
    message: []const u8,
    data: ?Value = null,

    // The standard errors, with the messages used by the specification.
    pub const parse_error: Error = .{ .code = code.parse_error, .message = "Parse error" };
    pub const invalid_request: Error = .{ .code = code.invalid_request, .message = "Invalid Request" };
    pub const method_not_found: Error = .{ .code = code.method_not_found, .message = "Method not found" };
    pub const invalid_params: Error = .{ .code = code.invalid_params, .message = "Invalid params" };
    pub const internal_error: Error = .{ .code = code.internal_error, .message = "Internal error" };
};

pub const Id = union(enum) {
    null,
    /// The digits exactly as received, so no integer is too large to echo.
    integer: []const u8,
    /// The unescaped string.
    string: []const u8,
};

pub const Request = struct {
    id: Id,
    method: []const u8,
    /// Absent, `.array` or `.object`.
    params: ?Value,
};

/// Must not be answered, not even with an error.
pub const Notification = struct {
    method: []const u8,
    /// Absent, `.array` or `.object`.
    params: ?Value,
};

/// A ready-made error response: pass both fields to `serializeError`.
pub const Invalid = struct {
    id: Id,
    err: Error,
};

pub const Message = union(enum) {
    request: Request,
    notification: Notification,
    invalid: Invalid,
};

pub const ParseOptions = struct {
    /// Longest accepted input. Parsed JSON takes many times the memory of its
    /// text, so this also bounds how much one message can allocate.
    max_bytes: usize = 16 * 1024 * 1024,
    /// Deepest accepted nesting of arrays and objects, counting the message.
    max_depth: usize = 128,
};

/// Parse one message. Bad input is reported as `.invalid`, never as a Zig
/// error. See the top of the file for who owns what.
pub fn parse(arena: Allocator, bytes: []const u8, options: ParseOptions) Allocator.Error!Message {
    if (bytes.len > options.max_bytes) return invalidRequest("message is too large");
    return parseInner(arena, bytes, options) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.NestingTooDeep => invalidRequest("message is nested too deeply"),
        else => .{ .invalid = .{ .id = .null, .err = .parse_error } },
    };
}

fn invalidRequest(reason: []const u8) Message {
    var err: Error = .invalid_request;
    err.data = .{ .string = reason };
    return .{ .invalid = .{ .id = .null, .err = err } };
}

fn parseInner(
    arena: Allocator,
    bytes: []const u8,
    options: ParseOptions,
) (std.json.ParseError(Scanner) || error{NestingTooDeep})!Message {
    // Check the whole input first. A syntax error anywhere outranks a message
    // with the wrong shape, and excessive nesting must be found before any
    // values are built.
    try checkSyntax(arena, bytes, options.max_depth);

    var scanner: Scanner = .initCompleteInput(arena, bytes);
    defer scanner.deinit();

    switch (try scanner.next()) {
        .object_begin => {},
        .array_begin => return invalidRequest("batches are not supported"),
        else => return .{ .invalid = .{ .id = .null, .err = .invalid_request } },
    }

    var version_ok = false;
    var id: union(enum) { absent, invalid, valid: Id } = .absent;
    var method: ?[]const u8 = null;
    var params: union(enum) { absent, invalid, valid: Value } = .absent;

    while (true) {
        const name = switch (try scanner.nextAlloc(arena, .alloc_if_needed)) {
            .object_end => break,
            .string, .allocated_string => |s| s,
            else => return error.UnexpectedToken,
        };
        const value_type = try scanner.peekNextTokenType();

        if (std.mem.eql(u8, name, "jsonrpc")) {
            const version = try stringOrSkip(arena, &scanner, value_type);
            version_ok = if (version) |v| std.mem.eql(u8, v, "2.0") else false;
        } else if (std.mem.eql(u8, name, "method")) {
            method = try stringOrSkip(arena, &scanner, value_type);
        } else if (std.mem.eql(u8, name, "id")) {
            id = switch (value_type) {
                .null => blk: {
                    try scanner.skipValue();
                    break :blk .{ .valid = .null };
                },
                .string => .{ .valid = .{ .string = (try stringOrSkip(arena, &scanner, value_type)).? } },
                .number => blk: {
                    const digits = (try scanner.nextAlloc(arena, .alloc_always)).allocated_number;
                    if (std.mem.findAny(u8, digits, ".eE") != null) break :blk .invalid;
                    break :blk .{ .valid = .{ .integer = digits } };
                },
                else => blk: {
                    try scanner.skipValue();
                    break :blk .invalid;
                },
            };
        } else if (std.mem.eql(u8, name, "params")) {
            params = switch (value_type) {
                .array_begin, .object_begin => .{ .valid = try std.json.innerParse(Value, arena, &scanner, .{
                    .duplicate_field_behavior = .use_last,
                    .max_value_len = bytes.len,
                    .allocate = .alloc_always,
                }) },
                else => blk: {
                    try scanner.skipValue();
                    break :blk .invalid;
                },
            };
        } else {
            try scanner.skipValue();
        }
    }

    if (!version_ok or method == null or id == .invalid or params == .invalid) {
        return .{ .invalid = .{
            .id = if (id == .valid) id.valid else .null,
            .err = .invalid_request,
        } };
    }
    const valid_params: ?Value = if (params == .valid) params.valid else null;
    if (id == .absent) {
        return .{ .notification = .{ .method = method.?, .params = valid_params } };
    }
    return .{ .request = .{ .id = id.valid, .method = method.?, .params = valid_params } };
}

fn checkSyntax(allocator: Allocator, bytes: []const u8, max_depth: usize) !void {
    var scanner: Scanner = .initCompleteInput(allocator, bytes);
    defer scanner.deinit();
    while (try scanner.next() != .end_of_document) {
        if (scanner.stackHeight() > max_depth) return error.NestingTooDeep;
    }
}

/// Consume the next value. Returns a copy if it is a string, otherwise null.
fn stringOrSkip(arena: Allocator, scanner: *Scanner, value_type: std.json.TokenType) !?[]const u8 {
    if (value_type != .string) {
        try scanner.skipValue();
        return null;
    }
    return (try scanner.nextAlloc(arena, .alloc_always)).allocated_string;
}

/// Deepest `result` or `data` that can be serialised. Larger than the default
/// parse limit, so anything parsed can be sent back inside a larger value.
pub const max_output_depth = 256;

pub const SerializeError = error{
    OutOfMemory,
    /// A string or member name is not valid UTF-8.
    InvalidUtf8,
    /// A float is NaN or infinite, which JSON cannot express.
    NonFiniteNumber,
    /// A value is nested deeper than `max_output_depth`.
    NestingTooDeep,
};

/// Serialise a success response. The caller frees the returned slice.
///
/// The output is compact and has no raw newlines. If this fails for any reason
/// but memory, answering with `Error.internal_error` and an id from `parse`
/// cannot fail the same way.
pub fn serializeResult(allocator: Allocator, id: Id, result: Value) SerializeError![]u8 {
    var out: Writer.Allocating = .init(allocator);
    defer out.deinit();
    writeResult(&out.writer, id, result) catch |e| return withoutWriteFailed(e);
    return out.toOwnedSlice();
}

/// Serialise an error response. The caller frees the returned slice.
pub fn serializeError(allocator: Allocator, id: Id, err: Error) SerializeError![]u8 {
    var out: Writer.Allocating = .init(allocator);
    defer out.deinit();
    writeError(&out.writer, id, err) catch |e| return withoutWriteFailed(e);
    return out.toOwnedSlice();
}

const WriteError = Writer.Error || error{ InvalidUtf8, NonFiniteNumber, NestingTooDeep };

/// An allocating writer only fails when it is out of memory.
fn withoutWriteFailed(err: WriteError) SerializeError {
    return switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => |e| e,
    };
}

fn writeResult(w: *Writer, id: Id, result: Value) WriteError!void {
    try w.writeAll("{\"jsonrpc\":\"2.0\",\"result\":");
    try writeValue(w, result, 0);
    try writeIdAndClose(w, id);
}

fn writeError(w: *Writer, id: Id, err: Error) WriteError!void {
    try w.print("{{\"jsonrpc\":\"2.0\",\"error\":{{\"code\":{d},\"message\":", .{err.code});
    try writeString(w, err.message);
    if (err.data) |data| {
        try w.writeAll(",\"data\":");
        try writeValue(w, data, 0);
    }
    try w.writeByte('}');
    try writeIdAndClose(w, id);
}

fn writeIdAndClose(w: *Writer, id: Id) WriteError!void {
    try w.writeAll(",\"id\":");
    switch (id) {
        .null => try w.writeAll("null"),
        .integer => |digits| try w.writeAll(digits),
        .string => |s| try writeString(w, s),
    }
    try w.writeByte('}');
}

/// Used instead of `std.json.Stringify.write`, which asserts on nesting past
/// 256, turns invalid UTF-8 into an array of numbers and prints NaN as is.
fn writeValue(w: *Writer, value: Value, depth: usize) WriteError!void {
    switch (value) {
        .null => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .integer => |i| try w.print("{d}", .{i}),
        .float => |f| {
            if (!std.math.isFinite(f)) return error.NonFiniteNumber;
            try Stringify.value(f, .{}, w);
        },
        .number_string => |digits| try w.writeAll(digits),
        .string => |s| try writeString(w, s),
        .array => |array| {
            if (depth == max_output_depth) return error.NestingTooDeep;
            try w.writeByte('[');
            for (array.items, 0..) |item, i| {
                if (i > 0) try w.writeByte(',');
                try writeValue(w, item, depth + 1);
            }
            try w.writeByte(']');
        },
        .object => |object| {
            if (depth == max_output_depth) return error.NestingTooDeep;
            try w.writeByte('{');
            for (object.keys(), object.values(), 0..) |key, item, i| {
                if (i > 0) try w.writeByte(',');
                try writeString(w, key);
                try w.writeByte(':');
                try writeValue(w, item, depth + 1);
            }
            try w.writeByte('}');
        },
    }
}

fn writeString(w: *Writer, s: []const u8) WriteError!void {
    if (!std.unicode.utf8ValidateSlice(s)) return error.InvalidUtf8;
    try Stringify.encodeJsonString(s, .{}, w);
}

const testing = std.testing;

/// Parse `input` and check the error response it produces.
fn expectInvalid(expected: []const u8, input: []const u8) !void {
    return expectInvalidWith(expected, input, .{});
}

fn expectInvalidWith(expected: []const u8, input: []const u8, options: ParseOptions) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const message = try parse(arena.allocator(), input, options);
    if (message != .invalid) return error.TestExpectedInvalid;
    const out = try serializeError(testing.allocator, message.invalid.id, message.invalid.err);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(expected, out);
}

const parse_error_response =
    \\{"jsonrpc":"2.0","error":{"code":-32700,"message":"Parse error"},"id":null}
;
const invalid_request_response =
    \\{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request"},"id":null}
;

test "specification: positional and named parameters" {
    const cases = [_]struct { input: []const u8, named: bool, result: i64, expected: []const u8 }{
        .{
            .input =
            \\{"jsonrpc": "2.0", "method": "subtract", "params": [42, 23], "id": 1}
            ,
            .named = false,
            .result = 19,
            .expected =
            \\{"jsonrpc":"2.0","result":19,"id":1}
            ,
        },
        .{
            .input =
            \\{"jsonrpc": "2.0", "method": "subtract", "params": [23, 42], "id": 2}
            ,
            .named = false,
            .result = -19,
            .expected =
            \\{"jsonrpc":"2.0","result":-19,"id":2}
            ,
        },
        .{
            .input =
            \\{"jsonrpc": "2.0", "method": "subtract", "params": {"subtrahend": 23, "minuend": 42}, "id": 3}
            ,
            .named = true,
            .result = 19,
            .expected =
            \\{"jsonrpc":"2.0","result":19,"id":3}
            ,
        },
        .{
            .input =
            \\{"jsonrpc": "2.0", "method": "subtract", "params": {"minuend": 42, "subtrahend": 23}, "id": 4}
            ,
            .named = true,
            .result = 19,
            .expected =
            \\{"jsonrpc":"2.0","result":19,"id":4}
            ,
        },
    };
    for (cases) |case| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const request = (try parse(arena.allocator(), case.input, .{})).request;
        try testing.expectEqualStrings("subtract", request.method);
        const params = request.params.?;
        const minuend, const subtrahend = if (case.named)
            .{ params.object.get("minuend").?.integer, params.object.get("subtrahend").?.integer }
        else
            .{ params.array.items[0].integer, params.array.items[1].integer };
        try testing.expectEqual(case.result, minuend - subtrahend);

        const out = try serializeResult(testing.allocator, request.id, .{ .integer = minuend - subtrahend });
        defer testing.allocator.free(out);
        try testing.expectEqualStrings(case.expected, out);
    }
}

test "specification: notifications" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const update = (try parse(arena.allocator(),
        \\{"jsonrpc": "2.0", "method": "update", "params": [1,2,3,4,5]}
    , .{})).notification;
    try testing.expectEqualStrings("update", update.method);
    try testing.expectEqual(5, update.params.?.array.items.len);

    const foobar = (try parse(arena.allocator(),
        \\{"jsonrpc": "2.0", "method": "foobar"}
    , .{})).notification;
    try testing.expectEqualStrings("foobar", foobar.method);
    try testing.expectEqual(null, foobar.params);
}

test "specification: non-existent method" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const request = (try parse(arena.allocator(),
        \\{"jsonrpc": "2.0", "method": "foobar", "id": "1"}
    , .{})).request;
    const out = try serializeError(testing.allocator, request.id, .method_not_found);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","error":{"code":-32601,"message":"Method not found"},"id":"1"}
    , out);
}

test "specification: invalid JSON and invalid request" {
    try expectInvalid(parse_error_response,
        \\{"jsonrpc": "2.0", "method": "foobar, "params": "bar", "baz]
    );
    try expectInvalid(invalid_request_response,
        \\{"jsonrpc": "2.0", "method": 1, "params": "bar"}
    );
}

test "ids round-trip exactly" {
    const ids = [_][]const u8{
        "1",    "\"1\"", "null",             "0",                              "-7",
        "\"\"", "-0",    "9007199254740993", "123456789012345678901234567890",
        "\"a\\\"b\\\\c\\n\\u0001 é 😀\"",
    };
    for (ids) |id| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const input = try std.fmt.allocPrint(arena.allocator(),
            \\{{"jsonrpc":"2.0","method":"m","id":{s}}}
        , .{id});
        const request = (try parse(arena.allocator(), input, .{})).request;
        const out = try serializeResult(arena.allocator(), request.id, .null);
        const expected = try std.fmt.allocPrint(arena.allocator(),
            \\{{"jsonrpc":"2.0","result":null,"id":{s}}}
        , .{id});
        try testing.expectEqualStrings(expected, out);
    }
}

test "ids of any other type are invalid" {
    for ([_][]const u8{ "1.5", "1.0", "1e3", "true", "[1]", "{\"a\":[1]}" }) |id| {
        var buffer: [128]u8 = undefined;
        try expectInvalid(invalid_request_response, try std.fmt.bufPrint(&buffer,
            \\{{"jsonrpc":"2.0","id":{s},"method":"m"}}
        , .{id}));
    }
}

test "input that is not JSON" {
    for ([_][]const u8{
        "",
        "  ",
        "{",
        "nope",
        "{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"id\":1}{}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"id\":1,}",
        // Wrong shape first, syntax error later: the syntax error wins.
        "{\"jsonrpc\":1,\"id\":1,\"method\":[}",
        "[{\"jsonrpc\":\"2.0\",\"method\"]",
        // Not UTF-8, and an unpaired surrogate.
        "{\"jsonrpc\":\"2.0\",\"method\":\"\xff\",\"id\":1}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"\\ud800\",\"id\":1}",
    }) |input| try expectInvalid(parse_error_response, input);
}

test "JSON that is not a request" {
    for ([_][]const u8{
        "1",
        "null",
        "\"text\"",
        "{}",
        "{\"foo\":\"boo\"}",
        "{\"method\":\"m\"}",
        "{\"jsonrpc\":\"2.0\"}",
        "{\"jsonrpc\":\"1.0\",\"method\":\"m\"}",
        "{\"jsonrpc\":2.0,\"method\":\"m\"}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"params\":null}",
        "{\"jsonrpc\":\"2.0\",\"METHOD\":\"m\"}",
    }) |input| try expectInvalid(invalid_request_response, input);
}

test "an invalid request keeps its id when it has a usable one" {
    const expected =
        \\{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request"},"id":"x"}
    ;
    for ([_][]const u8{
        "{\"id\":\"x\",\"method\":\"m\"}",
        "{\"jsonrpc\":\"1.0\",\"method\":\"m\",\"id\":\"x\"}",
        "{\"jsonrpc\":\"2.0\",\"id\":\"x\"}",
        "{\"jsonrpc\":\"2.0\",\"id\":\"x\",\"method\":\"m\",\"params\":3}",
    }) |input| try expectInvalid(expected, input);
}

test "batches are rejected" {
    for ([_][]const u8{ "[]", "[1]", "[{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"id\":1}]" }) |input| {
        try expectInvalid(
            \\{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request","data":"batches are not supported"},"id":null}
        , input);
    }
}

test "unknown, repeated and escaped member names" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const request = (try parse(arena.allocator(),
        \\{"extra":{"id":[9]},"jsonrpc":"2.0","method":"a","\u0069d":1,"method":"b","params":{"k":1,"k":2}}
    , .{})).request;
    try testing.expectEqualStrings("1", request.id.integer);
    try testing.expectEqualStrings("b", request.method);
    try testing.expectEqual(2, request.params.?.object.get("k").?.integer);
}

test "a message does not point into its input" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const input = try testing.allocator.dupe(u8, "{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"id\":\"x\",\"params\":{\"k\":\"v\"}}");
    const request = blk: {
        defer testing.allocator.free(input);
        defer @memset(input, '#');
        break :blk (try parse(arena.allocator(), input, .{})).request;
    };
    try testing.expectEqualStrings("m", request.method);
    try testing.expectEqualStrings("x", request.id.string);
    try testing.expectEqualStrings("v", request.params.?.object.get("k").?.string);
}

fn nestedRequest(allocator: Allocator, depth: usize) ![]u8 {
    // The message itself is one level.
    const open = try allocator.alloc(u8, depth - 1);
    defer allocator.free(open);
    @memset(open, '[');
    const close = try allocator.alloc(u8, depth - 1);
    defer allocator.free(close);
    @memset(close, ']');
    return std.fmt.allocPrint(allocator,
        \\{{"jsonrpc":"2.0","method":"m","id":1,"params":{s}{s}}}
    , .{ open, close });
}

test "nesting limit" {
    const too_deep =
        \\{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request","data":"message is nested too deeply"},"id":null}
    ;
    const limit = (ParseOptions{}).max_depth;
    for ([_]usize{ limit + 1, 1_000_000 }) |depth| {
        const input = try nestedRequest(testing.allocator, depth);
        defer testing.allocator.free(input);
        try expectInvalid(too_deep, input);
    }

    // The deepest accepted params can be sent back.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const input = try nestedRequest(arena.allocator(), limit);
    const request = (try parse(arena.allocator(), input, .{})).request;
    _ = try serializeResult(arena.allocator(), request.id, request.params.?);
}

test "size limit" {
    const too_large =
        \\{"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request","data":"message is too large"},"id":null}
    ;
    const small = "{\"jsonrpc\":\"2.0\",\"method\":\"m\"}";
    try expectInvalidWith(too_large, small, .{ .max_bytes = small.len - 1 });

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const exact = try parse(arena.allocator(), small, .{ .max_bytes = small.len });
    try testing.expect(exact == .notification);

    const large = try testing.allocator.alloc(u8, (ParseOptions{}).max_bytes + 1);
    defer testing.allocator.free(large);
    @memset(large, ' ');
    try expectInvalid(too_large, large);
}

test "serialise escapes strings and keeps every value type" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text =
        \\{"s":"q\" b\\ n\n t\t z\u0000 é 😀","k\n":[],"o":{},"a":[null,true,false,-3,1.5,123456789012345678901234567890]}
    ;
    const value = try std.json.parseFromSliceLeaky(Value, arena.allocator(), text, .{});
    const out = try serializeResult(testing.allocator, .null, value);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"result\":" ++ text ++ ",\"id\":null}", out);
}

test "serialise error data" {
    const out = try serializeError(testing.allocator, .{ .integer = "5" }, .{
        .code = code.invalid_params,
        .message = "bad \"path\"",
        .data = .{ .string = "a\nb" },
    });
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","error":{"code":-32602,"message":"bad \"path\"","data":"a\nb"},"id":5}
    , out);
}

test "serialise refuses values JSON cannot express" {
    const gpa = testing.allocator;
    try testing.expectError(error.InvalidUtf8, serializeResult(gpa, .null, .{ .string = "\xff" }));
    try testing.expectError(error.NonFiniteNumber, serializeResult(gpa, .null, .{ .float = std.math.nan(f64) }));
    try testing.expectError(error.NonFiniteNumber, serializeResult(gpa, .null, .{ .float = std.math.inf(f64) }));

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var object: std.json.ObjectMap = .empty;
    try object.put(arena.allocator(), "\xff", .null);
    try testing.expectError(error.InvalidUtf8, serializeResult(gpa, .null, .{ .object = object }));

    var value: Value = .null;
    for (0..max_output_depth + 1) |_| {
        var array: std.json.Array = .init(arena.allocator());
        try array.append(value);
        value = .{ .array = array };
    }
    try testing.expectError(error.NestingTooDeep, serializeResult(gpa, .null, value));
    gpa.free(try serializeResult(gpa, .null, value.array.items[0]));
}

/// Parse and answer `input`, checking that whatever comes out is well formed.
fn checkAnyInput(allocator: Allocator, input: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const message = try parse(arena.allocator(), input, .{});
    const id, const out = switch (message) {
        .notification => return,
        .request => |r| .{ r.id, try serializeResult(allocator, r.id, r.params orelse .null) },
        .invalid => |i| .{ i.id, try serializeError(allocator, i.id, i.err) },
    };
    defer allocator.free(out);

    // Adding a method turns a response into a request with the same id.
    const suffix = ",\"method\":\"m\"}";
    const again = try std.mem.concat(arena.allocator(), u8, &.{ out[0 .. out.len - 1], suffix });
    const echoed = try parse(arena.allocator(), again, .{ .max_bytes = again.len, .max_depth = max_output_depth });
    if (echoed != .request) return error.TestMalformedResponse;
    try testing.expectEqualDeep(id, echoed.request.id);
    try testing.expect(std.mem.findScalar(u8, out, '\n') == null);
}

const seeds = [_][]const u8{
    "{\"jsonrpc\":\"2.0\",\"method\":\"subtract\",\"params\":[42,-2.5e3,1e999,true,null],\"id\":1}",
    "{\"jsonrpc\":\"2.0\",\"method\":\"a\\u00e9\\ud83d\\ude00\",\"params\":{\"k\":{\"k\":[[]]}},\"id\":\"x\\n\"}",
    "{\"jsonrpc\":\"2.0\",\"method\":\"note\",\"params\":{}}",
    "[{\"jsonrpc\":\"1.0\"}, null]",
};

test "out of memory is reported and leaks nothing" {
    for (seeds) |seed| try testing.checkAllAllocationFailures(testing.allocator, checkAnyInput, .{seed});
}

// `zig build test --fuzz` explores from here; a plain test run does not fuzz,
// which is why the mutation test below exists.
test "fuzz: parse never crashes or leaks" {
    try testing.fuzz({}, fuzzOne, .{});
}

fn fuzzOne(_: void, smith: *testing.Smith) !void {
    var buffer: [1024]u8 = undefined;
    const len = smith.sliceWeightedBytes(&buffer, &.{
        .rangeAtMost(u8, 0x00, 0xff, 1),
        .rangeAtMost(u8, 0x20, 0x7e, 4),
        .value(u8, '"', 20),
        .value(u8, '[', 10),
        .value(u8, ']', 10),
        .value(u8, '{', 10),
        .value(u8, '}', 10),
        .value(u8, ':', 10),
        .value(u8, ',', 10),
        .value(u8, '\\', 10),
    });
    try checkAnyInput(testing.allocator, buffer[0..len]);
    // Arbitrary bytes rarely form a message, so also try them as params.
    var wrapped: [buffer.len + 64]u8 = undefined;
    try checkAnyInput(testing.allocator, try std.fmt.bufPrint(&wrapped,
        \\{{"jsonrpc":"2.0","id":1,"method":"m","params":[{s}]}}
    , .{buffer[0..len]}));
}

test "mutated messages never crash or leak" {
    var prng: std.Random.DefaultPrng = .init(0x6a736f6e);
    const random = prng.random();
    const interesting = "{}[]\",:\\u0019-+.eE \n\x00\x7f\x80\xc3\xed\xff";
    for (0..20_000) |_| {
        var buffer: [256]u8 = undefined;
        const seed = seeds[random.uintLessThan(usize, seeds.len)];
        @memcpy(buffer[0..seed.len], seed);
        for (0..random.intRangeAtMost(usize, 1, 4)) |_| {
            buffer[random.uintLessThan(usize, seed.len)] = interesting[random.uintLessThan(usize, interesting.len)];
        }
        const len = if (random.uintLessThan(u8, 4) == 0) random.uintAtMost(usize, seed.len) else seed.len;
        try checkAnyInput(testing.allocator, buffer[0..len]);
    }
}
