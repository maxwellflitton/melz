//! Runs every tool call in `tests/conformance/cases/` against the operations
//! and compares the results. Only the result or the message is compared: what
//! goes around it, and the checking of argument types, belong to the caller.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = std.json;
const testing = std.testing;
const storage = @import("../storage/root.zig");
const operations = @import("root.zig");

/// Relative to the package, which is where `zig build test` runs.
const cases_path = "tests/conformance/cases";

/// 2026-12-12, so that relative times do not depend on the clock.
const now = 1_797_033_600_000_000_000;

const Case = struct {
    name: []const u8,
    config: struct {
        backend: []const u8,
        notes: []const storage.Memory.Seed,
        read_only: bool = false,
    },
    steps: []const struct { request: json.Value, response: json.Value },
};

test "operations match the conformance cases" {
    const io = testing.io;
    var dir = try Io.Dir.cwd().openDir(io, cases_path, .{ .iterate = true });
    defer dir.close(io);

    var compared: usize = 0;
    var failed: usize = 0;
    var files = dir.iterate();
    while (try files.next(io)) |file| {
        if (!std.mem.endsWith(u8, file.name, ".json")) continue;
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const source = try dir.readFileAlloc(io, file.name, arena, .unlimited);
        const case = try json.parseFromSliceLeaky(Case, arena, source, .{});

        var memory: storage.Memory = try .initPopulated(testing.allocator, case.config.notes);
        defer memory.deinit();
        const store: operations.Store = .{ .storage = memory.storage(), .read_only = case.config.read_only };

        for (case.steps, 1..) |step, number| {
            const outcome = runStep(io, arena, store, step.request, step.response) catch |err| {
                std.debug.print("{s} step {d}: {t}\n", .{ file.name, number, err });
                failed += 1;
                continue;
            };
            if (outcome == .compared) compared += 1;
        }
    }
    try testing.expectEqual(0, failed);
    // Guards against a wrong path, or a change of format, passing as success.
    try testing.expect(compared > 200);
}

const Outcome = enum { compared, not_for_operations };

fn runStep(io: Io, arena: Allocator, store: operations.Store, request: json.Value, response: json.Value) !Outcome {
    const method = request.object.get("method") orelse return .not_for_operations;
    if (method != .string or !std.mem.eql(u8, method.string, "tools/call")) return .not_for_operations;
    const params = request.object.get("params") orelse return .not_for_operations;
    const name = params.object.get("name") orelse return .not_for_operations;
    if (name != .string) return .not_for_operations;
    const tool = std.meta.stringToEnum(Tool, name.string) orelse return .not_for_operations;
    const arguments = params.object.get("arguments") orelse return .not_for_operations;
    if (arguments != .object) return .not_for_operations;

    var diagnostic: operations.Diagnostic = .{};
    const actual = call(io, arena, store, tool, arguments.object, &diagnostic) catch |err| switch (err) {
        error.BadArgument => {
            // The caller reports these, always in the same form.
            const message = try expectedMessage(arena, response, name.string);
            return if (std.mem.startsWith(u8, message, "invalid arguments: `")) .not_for_operations else error.ArgumentsNotUnderstood;
        },
        error.ReadOnly => {
            // The caller does not offer the tool at all; here it is refused.
            try testing.expect(store.read_only and response.object.get("error") != null);
            return .compared;
        },
        error.ResultNotJson => return err,
        else => |failure| {
            try testing.expectEqualStrings(try expectedMessage(arena, response, name.string), diagnostic.message(failure));
            return .compared;
        },
    };

    const result = (response.object.get("result") orelse return error.ExpectedFailure).object;
    const expected = result.get("structuredContent") orelse {
        std.debug.print("expected failure: {s}\n", .{try expectedMessage(arena, response, name.string)});
        return error.ExpectedFailure;
    };
    var path: std.ArrayList(u8) = .empty;
    if (try findDifference(arena, &path, expected, actual)) {
        std.debug.print("differs at {s}\n", .{path.items});
        return error.ResultDiffers;
    }
    return .compared;
}

fn expectedMessage(arena: Allocator, response: json.Value, tool: []const u8) ![]const u8 {
    const result = (response.object.get("result") orelse return error.ExpectedOtherError).object;
    if (!result.get("isError").?.bool) return error.UnexpectedFailure;
    const full = result.get("content").?.array.items[0].object.get("text").?.string;
    const prefix = try std.fmt.allocPrint(arena, "Error executing tool {s}: ", .{tool});
    return std.mem.cutPrefix(u8, full, prefix) orelse error.UnexpectedPrefix;
}

const Tool = enum {
    browse,
    get_note,
    get_notes,
    get_outline,
    backlinks,
    link_report,
    search,
    search_meta,
    recent_changes,
    write_note,
    delete_note,
};

const CallError = operations.Error || error{ BadArgument, ResultNotJson };

fn call(io: Io, arena: Allocator, store: operations.Store, tool: Tool, arguments: json.ObjectMap, diagnostic: *operations.Diagnostic) CallError!json.Value {
    return switch (tool) {
        .browse => run(operations.browse, io, arena, store, arguments, diagnostic),
        .get_note => run(operations.getNote, io, arena, store, arguments, diagnostic),
        .get_notes => run(operations.getNotes, io, arena, store, arguments, diagnostic),
        .get_outline => run(operations.getOutline, io, arena, store, arguments, diagnostic),
        .backlinks => run(operations.backlinks, io, arena, store, arguments, diagnostic),
        .link_report => run(operations.linkReport, io, arena, store, arguments, diagnostic),
        .search => run(operations.search, io, arena, store, arguments, diagnostic),
        .search_meta => run(operations.searchMeta, io, arena, store, arguments, diagnostic),
        .recent_changes => run(operations.recentChanges, io, arena, store, arguments, diagnostic),
        .write_note => run(operations.writeNote, io, arena, store, arguments, diagnostic),
        .delete_note => run(operations.deleteNote, io, arena, store, arguments, diagnostic),
    };
}

fn run(
    comptime operation: anytype,
    io: Io,
    arena: Allocator,
    store: operations.Store,
    arguments: json.ObjectMap,
    diagnostic: *operations.Diagnostic,
) CallError!json.Value {
    const Args = @typeInfo(@TypeOf(operation)).@"fn".param_types[3].?;
    const result = try operation(io, arena, store, try parseArguments(Args, arguments), diagnostic);
    const printed = try json.Stringify.valueAlloc(arena, result, .{});
    return json.parseFromSliceLeaky(json.Value, arena, printed, .{}) catch error.ResultNotJson;
}

fn parseArguments(comptime Args: type, arguments: json.ObjectMap) error{BadArgument}!Args {
    const info = @typeInfo(Args).@"struct";
    var args: Args = undefined;
    inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attributes| {
        if (comptime std.mem.eql(u8, name, "now")) {
            args.now = now;
        } else if (arguments.get(name)) |value| {
            @field(args, name) = try parseArgument(Field, value);
        } else if (attributes.defaultValue(Field)) |default| {
            @field(args, name) = default;
        } else return error.BadArgument;
    }
    return args;
}

fn parseArgument(comptime Field: type, value: json.Value) error{BadArgument}!Field {
    if (@typeInfo(Field) == .optional) {
        return if (value == .null) null else try parseArgument(@typeInfo(Field).optional.child, value);
    }
    switch (Field) {
        []const u8 => if (value == .string) return value.string,
        i64 => switch (value) {
            .integer => |i| return i,
            .float => |f| if (@trunc(f) == f) return @trunc(f),
            .string => |s| return std.fmt.parseInt(i64, s, 10) catch error.BadArgument,
            else => {},
        },
        bool => switch (value) {
            .bool => |b| return b,
            .string => |s| {
                if (std.mem.eql(u8, s, "true")) return true;
                if (std.mem.eql(u8, s, "false")) return false;
            },
            else => {},
        },
        else => comptime unreachable,
    }
    return error.BadArgument;
}

/// Whether the values differ. If so, `path` is left saying where.
fn findDifference(arena: Allocator, path: *std.ArrayList(u8), expected: json.Value, actual: json.Value) Allocator.Error!bool {
    if (expected == .string and std.mem.eql(u8, expected.string, "{{since}}")) return actual != .string;
    if (std.meta.activeTag(expected) != std.meta.activeTag(actual)) return true;
    const length = path.items.len;
    switch (expected) {
        .null => {},
        .bool => |b| if (b != actual.bool) return true,
        .integer => |i| if (i != actual.integer) return true,
        .float => |f| if (f != actual.float) return true,
        .number_string => |s| if (!std.mem.eql(u8, s, actual.number_string)) return true,
        .string => |s| if (!std.mem.eql(u8, s, actual.string)) return true,
        .array => |items| {
            if (items.items.len != actual.array.items.len) return true;
            for (items.items, actual.array.items, 0..) |want, got, i| {
                try path.print(arena, "[{d}]", .{i});
                if (try findDifference(arena, path, want, got)) return true;
                path.shrinkRetainingCapacity(length);
            }
        },
        .object => |fields| {
            if (fields.count() != actual.object.count()) return true;
            for (fields.keys(), fields.values()) |name, want| {
                try path.print(arena, ".{s}", .{name});
                const got = actual.object.get(name) orelse return true;
                if (try findDifference(arena, path, want, got)) return true;
                path.shrinkRetainingCapacity(length);
            }
        },
    }
    return false;
}
