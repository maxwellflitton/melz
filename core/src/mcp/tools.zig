//! The tools: their definitions, and calling the operation behind each one.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = std.json;
const operations = @import("../operations/root.zig");

/// The results of `tools/list`. These are the files the conformance cases are
/// made from, so the list cannot drift from the contract.
const definitions = @embedFile("tools.json");
const read_only_definitions = @embedFile("tools.read_only.json");

/// Named as in the definitions.
pub const Tool = enum {
    browse,
    get_note,
    get_notes,
    get_outline,
    search,
    search_meta,
    backlinks,
    link_report,
    recent_changes,
    write_note,
    delete_note,

    /// Null if a store has no such tool. A read-only store has none that write.
    pub fn find(name: []const u8, read_only: bool) ?Tool {
        const tool = std.meta.stringToEnum(Tool, name) orelse return null;
        return if (read_only and tool.writes()) null else tool;
    }

    fn writes(tool: Tool) bool {
        return switch (tool) {
            .write_note, .delete_note => true,
            else => false,
        };
    }
};

const implementations = .{
    .browse = operations.browse,
    .get_note = operations.getNote,
    .get_notes = operations.getNotes,
    .get_outline = operations.getOutline,
    .search = operations.search,
    .search_meta = operations.searchMeta,
    .backlinks = operations.backlinks,
    .link_report = operations.linkReport,
    .recent_changes = operations.recentChanges,
    .write_note = operations.writeNote,
    .delete_note = operations.deleteNote,
};

fn Arguments(comptime tool: Tool) type {
    const Implementation = @TypeOf(@field(implementations, @tagName(tool)));
    return @typeInfo(Implementation).@"fn".param_types[3].?;
}

/// Members of an arguments struct that are not arguments of the tool. A client
/// that sends one is ignored, as for any argument the tool does not have.
fn isInternal(comptime field: []const u8) bool {
    return std.mem.eql(u8, field, "now");
}

/// The result of `tools/list`.
pub fn list(arena: Allocator, read_only: bool) Allocator.Error!json.Value {
    const text = if (read_only) read_only_definitions else definitions;
    return json.parseFromSliceLeaky(json.Value, arena, text, .{}) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => unreachable, // Fixed when the library is built, and tested.
    };
}

pub const CallError = error{
    /// The operation's result could not be turned into JSON.
    MalformedResult,
} || Allocator.Error || Io.Cancelable;

/// The result of `tools/call`. A failure of the tool is a result too.
pub fn call(
    io: Io,
    arena: Allocator,
    store: operations.Store,
    tool: Tool,
    arguments: json.ObjectMap,
) CallError!json.Value {
    switch (tool) {
        inline else => |t| {
            var bad: BadArgument = undefined;
            const args = parseArguments(Arguments(t), arguments, &bad) catch
                return failure(arena, tool, try std.fmt.allocPrint(
                    arena,
                    "invalid arguments: `{s}` {s}",
                    .{ bad.name, bad.problem },
                ));

            var diagnostic: operations.Diagnostic = .{};
            const implementation = @field(implementations, @tagName(t));
            const result = implementation(io, arena, store, args, &diagnostic) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                else => return failure(arena, tool, diagnostic.message(err)),
            };
            return success(arena, try json.Stringify.valueAlloc(arena, result, .{}));
        },
    }
}

/// The result is sent twice: as a value, and as text for older clients.
fn success(arena: Allocator, text: []const u8) CallError!json.Value {
    const structured = json.parseFromSliceLeaky(json.Value, arena, text, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedResult,
    };
    var result: json.ObjectMap = .empty;
    try result.put(arena, "content", try textContent(arena, text));
    try result.put(arena, "structuredContent", structured);
    try result.put(arena, "isError", .{ .bool = false });
    return .{ .object = result };
}

fn failure(arena: Allocator, tool: Tool, message: []const u8) Allocator.Error!json.Value {
    const text = try std.fmt.allocPrint(arena, "Error executing tool {t}: {s}", .{ tool, message });
    var result: json.ObjectMap = .empty;
    try result.put(arena, "content", try textContent(arena, text));
    try result.put(arena, "isError", .{ .bool = true });
    return .{ .object = result };
}

fn textContent(arena: Allocator, text: []const u8) Allocator.Error!json.Value {
    var block: json.ObjectMap = .empty;
    try block.put(arena, "type", .{ .string = "text" });
    try block.put(arena, "text", .{ .string = text });
    var content: json.Array = .init(arena);
    try content.append(.{ .object = block });
    return .{ .array = content };
}

const BadArgument = struct {
    name: []const u8,
    problem: []const u8,
};

/// Fills in `Args` by field name, with its defaults. `bad` is set on failure,
/// to the first bad argument in the order of the fields.
fn parseArguments(
    comptime Args: type,
    arguments: json.ObjectMap,
    bad: *BadArgument,
) error{BadArgument}!Args {
    const info = @typeInfo(Args).@"struct";
    var args: Args = undefined;
    inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attributes| {
        const given = if (comptime isInternal(name)) null else arguments.get(name);
        if (given) |value| {
            @field(args, name) = parseArgument(Field, value) orelse {
                bad.* = .{ .name = name, .problem = "must be " ++ comptime describe(Field) };
                return error.BadArgument;
            };
        } else if (comptime attributes.defaultValue(Field)) |default| {
            @field(args, name) = default;
        } else {
            bad.* = .{ .name = name, .problem = "is required" };
            return error.BadArgument;
        }
    }
    return args;
}

fn describe(comptime Field: type) []const u8 {
    return switch (Field) {
        []const u8 => "a string",
        ?[]const u8 => "a string or null",
        i64 => "an integer",
        bool => "a boolean",
        else => @compileError("no tool takes a " ++ @typeName(Field)),
    };
}

/// Null if the value is of the wrong type.
fn parseArgument(comptime Field: type, value: json.Value) ?Field {
    return switch (Field) {
        []const u8 => if (value == .string) value.string else null,
        // The outer null is a wrong type, the inner one the argument's value.
        ?[]const u8 => switch (value) {
            .null => @as(?[]const u8, null),
            .string => |s| s,
            else => null,
        },
        i64 => parseInteger(value),
        bool => switch (value) {
            .bool => |b| b,
            .string => |s| if (std.mem.eql(u8, s, "true"))
                true
            else if (std.mem.eql(u8, s, "false"))
                false
            else
                null,
            else => null,
        },
        else => comptime unreachable,
    };
}

/// Accepts `2`, `2.0` and `"2"`. Every integer argument is clamped to a small
/// range, so one too large for an `i64` becomes the nearest that fits.
fn parseInteger(value: json.Value) ?i64 {
    switch (value) {
        .integer => |i| return i,
        .float => |f| return if (@trunc(f) == f) std.math.lossyCast(i64, f) else null,
        .string, .number_string => |digits| return std.fmt.parseInt(i64, digits, 10) catch |err| switch (err) {
            error.Overflow => if (digits[0] == '-') std.math.minInt(i64) else std.math.maxInt(i64),
            error.InvalidCharacter => null,
        },
        else => return null,
    }
}

const testing = std.testing;

test "the definitions list exactly the tools that exist" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]bool{ false, true }) |read_only| {
        const listed = (try list(arena, read_only)).object.get("tools").?.array.items;
        var expected: usize = 0;
        for (std.enums.values(Tool)) |tool| {
            if (Tool.find(@tagName(tool), read_only) != null) expected += 1;
        }
        try testing.expectEqual(expected, listed.len);
        for (listed) |definition| {
            try testing.expect(Tool.find(definition.object.get("name").?.string, read_only) != null);
        }
    }
}

test "each tool takes the arguments its definition gives, in the same order" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ((try list(arena, false)).object.get("tools").?.array.items) |definition| {
        const tool = Tool.find(definition.object.get("name").?.string, false).?;
        const schema = definition.object.get("inputSchema").?.object;
        const properties = schema.get("properties").?.object;
        switch (tool) {
            inline else => |t| {
                const info = @typeInfo(Arguments(t)).@"struct";
                var index: usize = 0;
                inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attributes| {
                    if (comptime isInternal(name)) continue;
                    try testing.expectEqualStrings(properties.keys()[index], name);
                    const property = properties.values()[index].object;
                    index += 1;
                    if (comptime attributes.defaultValue(Field)) |default| {
                        const documented = parseArgument(Field, property.get("default").?).?;
                        try testing.expectEqualDeep(default, documented);
                    } else {
                        try testing.expect(property.get("default") == null);
                        for (schema.get("required").?.array.items) |required| {
                            if (std.mem.eql(u8, required.string, name)) break;
                        } else return error.NotDocumentedAsRequired;
                    }
                }
                try testing.expectEqual(properties.count(), index);
            },
        }
    }
}

test "integer arguments" {
    const Case = struct { json.Value, ?i64 };
    for ([_]Case{
        .{ .{ .integer = -3 }, -3 },
        .{ .{ .float = 2.0 }, 2 },
        .{ .{ .float = 2.5 }, null },
        .{ .{ .float = 1e300 }, std.math.maxInt(i64) },
        .{ .{ .float = -1e300 }, std.math.minInt(i64) },
        .{ .{ .string = "2" }, 2 },
        .{ .{ .string = "" }, null },
        .{ .{ .string = "-" }, null },
        .{ .{ .string = "two" }, null },
        .{ .{ .number_string = "99999999999999999999" }, std.math.maxInt(i64) },
        .{ .{ .number_string = "-99999999999999999999" }, std.math.minInt(i64) },
        .{ .{ .number_string = "1e999" }, null },
        .{ .null, null },
        .{ .{ .bool = true }, null },
    }) |case| try testing.expectEqual(case[1], parseInteger(case[0]));
}
