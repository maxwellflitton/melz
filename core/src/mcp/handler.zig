//! The MCP server: one message in, one response out, or none.
//!
//! Follows revision 2025-11-25 of the specification, the last in which a client
//! starts with `initialize`: https://modelcontextprotocol.io/specification/2025-11-25
//!
//! Nothing is remembered between messages but the notes, so a client may call
//! tools without `initialize`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = std.json;
const build_options = @import("build_options");
const jsonrpc = @import("jsonrpc.zig");
const tools = @import("tools.zig");
const Store = @import("Store.zig");

/// Newest first. A client asking for any other is offered the first.
pub const protocol_versions = [_][]const u8{ "2025-11-25", "2025-06-18" };

/// No mistake of the client is among these; it gets a response instead.
pub const HandleError = Allocator.Error || Io.Cancelable;

/// Answers one message. The caller frees the response with `allocator`. Null
/// means there is nothing to send: the message was a notification.
///
/// Holds the store's mutex throughout, so calls on one store run one at a time.
/// If this fails during a tool that writes, the write may have happened.
pub fn handle(store: *Store, io: Io, allocator: Allocator, request_bytes: []const u8) HandleError!?[]u8 {
    try store.mutex.lock(io);
    defer store.mutex.unlock(io);

    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const request = switch (try jsonrpc.parse(arena, request_bytes, .{})) {
        .request => |request| request,
        // None of them asks for anything to be done. A request sent without an
        // id lands here too, and is not carried out.
        .notification => return null,
        .invalid => |invalid| return try respond(allocator, invalid.id, .{ .err = invalid.err }),
    };
    return try respond(allocator, request.id, try dispatch(store, io, arena, request));
}

const Outcome = union(enum) {
    result: json.Value,
    err: jsonrpc.Error,

    fn invalidParams(detail: []const u8) Outcome {
        var err: jsonrpc.Error = .invalid_params;
        err.data = .{ .string = detail };
        return .{ .err = err };
    }
};

fn respond(allocator: Allocator, id: jsonrpc.Id, outcome: Outcome) Allocator.Error![]u8 {
    const response = switch (outcome) {
        .result => |result| jsonrpc.serializeResult(allocator, id, result),
        .err => |err| jsonrpc.serializeError(allocator, id, err),
    };
    return response catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // The outcome cannot be written as JSON. This one always can.
        else => jsonrpc.serializeError(allocator, id, .internal_error) catch |again| switch (again) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        },
    };
}

const Method = enum {
    initialize,
    ping,
    @"tools/list",
    @"tools/call",
};

fn dispatch(store: *Store, io: Io, arena: Allocator, request: jsonrpc.Request) HandleError!Outcome {
    const method = std.meta.stringToEnum(Method, request.method) orelse return .{ .err = .method_not_found };
    return switch (method) {
        .initialize => initialize(arena, request.params),
        .ping => .{ .result = .{ .object = .empty } },
        .@"tools/list" => .{ .result = try tools.list(arena, store.read_only) },
        .@"tools/call" => callTool(store, io, arena, request.params),
    };
}

fn initialize(arena: Allocator, request_params: ?json.Value) Allocator.Error!Outcome {
    const params = objectOrNull(request_params) orelse return .invalidParams("`params` must be an object");
    const requested = stringOrNull(params.get("protocolVersion")) orelse
        return .invalidParams("`protocolVersion` must be a string");
    const version = for (protocol_versions) |supported| {
        if (std.mem.eql(u8, supported, requested)) break supported;
    } else protocol_versions[0];

    var capabilities: json.ObjectMap = .empty;
    try capabilities.put(arena, "tools", .{ .object = .empty });
    var server: json.ObjectMap = .empty;
    try server.put(arena, "name", .{ .string = "comb" });
    try server.put(arena, "version", .{ .string = build_options.version });
    var result: json.ObjectMap = .empty;
    try result.put(arena, "protocolVersion", .{ .string = version });
    try result.put(arena, "capabilities", .{ .object = capabilities });
    try result.put(arena, "serverInfo", .{ .object = server });
    return .{ .result = .{ .object = result } };
}

fn callTool(store: *Store, io: Io, arena: Allocator, request_params: ?json.Value) HandleError!Outcome {
    const params = objectOrNull(request_params) orelse return .invalidParams("`params` must be an object");
    const name = stringOrNull(params.get("name")) orelse return .invalidParams("`name` must be a string");
    const tool = tools.Tool.find(name, store.read_only) orelse
        return .invalidParams(try std.fmt.allocPrint(arena, "Unknown tool: {s}", .{name}));
    const arguments: json.ObjectMap = if (params.get("arguments")) |arguments|
        objectOrNull(arguments) orelse return .invalidParams("`arguments` must be an object")
    else
        .empty;
    const result = tools.call(io, arena, store.view(), tool, arguments) catch |err| switch (err) {
        error.MalformedResult => return .{ .err = .internal_error },
        else => |e| return e,
    };
    return .{ .result = result };
}

fn objectOrNull(value: ?json.Value) ?json.ObjectMap {
    const present = value orelse return null;
    return if (present == .object) present.object else null;
}

fn stringOrNull(value: ?json.Value) ?[]const u8 {
    const present = value orelse return null;
    return if (present == .string) present.string else null;
}
