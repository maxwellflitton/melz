//! Runs every case in `tests/conformance/cases/` through `handle`, from the
//! config to the bytes of each response. The format is documented in the book
//! under Reference, Conformance Suite.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = std.json;
const testing = std.testing;
const build_options = @import("build_options");
const mcp = @import("root.zig");

/// Relative to the package, which is where `zig build test` runs.
const cases_path = "tests/conformance/cases";

const Case = struct {
    name: []const u8,
    config: json.Value,
    steps: []const struct { request: json.Value, response: json.Value },
};

test "every conformance case passes" {
    const io = testing.io;
    var dir = try Io.Dir.cwd().openDir(io, cases_path, .{ .iterate = true });
    defer dir.close(io);

    var cases: usize = 0;
    var failed: usize = 0;
    var files = dir.iterate();
    while (try files.next(io)) |file| {
        if (!std.mem.endsWith(u8, file.name, ".json")) continue;
        cases += 1;
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const source = try dir.readFileAlloc(io, file.name, arena, .unlimited);
        runCase(io, arena, file.name, source) catch |err| {
            std.debug.print("{s}: {t}\n", .{ file.name, err });
            failed += 1;
        };
    }
    if (cases == 0) {
        std.debug.print("no cases found in {s}\n", .{cases_path});
        return error.NoConformanceCases;
    }
    if (failed > 0) {
        std.debug.print("{d} of {d} conformance cases failed\n", .{ failed, cases });
        return error.ConformanceCasesFailed;
    }
}

fn runCase(io: Io, arena: Allocator, file: []const u8, source: []const u8) !void {
    const case = try json.parseFromSliceLeaky(Case, arena, source, .{});
    if (case.steps.len == 0) return error.CaseHasNoSteps;

    var diagnostic: mcp.Diagnostic = .{};
    errdefer if (diagnostic.message) |message| std.debug.print("{s}\n", .{message});
    const config: mcp.Config = try .parse(arena, try json.Stringify.valueAlloc(arena, case.config, .{}), &diagnostic);
    const store: *mcp.Store = try .open(io, testing.allocator, arena, config, &diagnostic);
    defer store.close(io);

    var failed = false;
    for (case.steps, 1..) |step, number| {
        runStep(io, arena, store, step.request, step.response) catch |err| {
            std.debug.print("{s} ({s}) step {d}: {t}\n", .{ file, case.name, number, err });
            failed = true;
        };
    }
    if (failed) return error.StepsFailed;
}

fn runStep(io: Io, arena: Allocator, store: *mcp.Store, request: json.Value, expected: json.Value) !void {
    const bytes = try json.Stringify.valueAlloc(arena, request, .{});
    const response = try mcp.handle(store, io, testing.allocator, bytes) orelse
        return if (expected == .null) {} else error.ExpectedResponse;
    defer testing.allocator.free(response);
    if (expected == .null) return error.ExpectedNoResponse;

    const actual = try json.parseFromSliceLeaky(json.Value, arena, response, .{});
    var path: std.ArrayList(u8) = .empty;
    if (try differs(arena, &path, structuredContent(actual), expected, actual)) {
        std.debug.print("differs at {s}\n{s}\n", .{ path.items, response[0..@min(response.len, 2000)] });
        return error.ResponseDiffers;
    }
}

fn structuredContent(response: json.Value) ?json.Value {
    if (response != .object) return null;
    const result = response.object.get("result") orelse return null;
    return if (result == .object) result.object.get("structuredContent") else null;
}

/// Whether the values differ. If so, `path` is left saying where. `structured`
/// is what text standing for `{{structured}}` must be equal to.
fn differs(
    arena: Allocator,
    path: *std.ArrayList(u8),
    structured: ?json.Value,
    expected: json.Value,
    actual: json.Value,
) Allocator.Error!bool {
    if (std.meta.activeTag(expected) != std.meta.activeTag(actual)) return true;
    const length = path.items.len;
    switch (expected) {
        .null => {},
        .bool => |b| return b != actual.bool,
        .integer => |i| return i != actual.integer,
        .float => |f| return f != actual.float,
        .number_string => |s| return !std.mem.eql(u8, s, actual.number_string),
        .string => |s| {
            if (std.mem.eql(u8, s, "{{since}}")) return false;
            if (std.mem.eql(u8, s, "{{comb_version}}"))
                return !std.mem.eql(u8, build_options.version, actual.string);
            if (std.mem.eql(u8, s, "{{structured}}")) {
                const parsed = json.parseFromSliceLeaky(json.Value, arena, actual.string, .{}) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return true,
                };
                return differs(arena, path, null, structured orelse return true, parsed);
            }
            return !std.mem.eql(u8, s, actual.string);
        },
        .array => |items| {
            if (items.items.len != actual.array.items.len) return true;
            for (items.items, actual.array.items, 0..) |want, got, i| {
                try path.print(arena, "[{d}]", .{i});
                if (try differs(arena, path, structured, want, got)) return true;
                path.shrinkRetainingCapacity(length);
            }
        },
        .object => |fields| {
            if (fields.count() != actual.object.count()) return true;
            for (fields.keys(), fields.values()) |name, want| {
                try path.print(arena, ".{s}", .{name});
                const got = actual.object.get(name) orelse return true;
                if (try differs(arena, path, structured, want, got)) return true;
                path.shrinkRetainingCapacity(length);
            }
        },
    }
    return false;
}

test "differs finds a difference wherever it is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Pair = struct { []const u8, []const u8, bool };
    for ([_]Pair{
        .{ "{\"a\":1,\"b\":[1,2]}", "{\"b\":[1,2],\"a\":1}", false },
        .{ "{\"a\":[1,2]}", "{\"a\":[2,1]}", true },
        .{ "{\"a\":1}", "{\"a\":1,\"b\":1}", true },
        .{ "{\"a\":null}", "{\"b\":null}", true },
        .{ "{\"a\":1}", "{\"a\":\"1\"}", true },
        .{ "\"{{since}}\"", "\"2026\"", false },
        .{ "\"{{since}}\"", "null", true },
        .{ "\"{{comb_version}}\"", "\"nope\"", true },
        .{ "\"{{structured}}\"", "\"[ 7 ]\"", false },
        .{ "\"{{structured}}\"", "\"[8]\"", true },
        .{ "\"{{structured}}\"", "\"not json\"", true },
    }) |pair| {
        var path: std.ArrayList(u8) = .empty;
        const structured = try json.parseFromSliceLeaky(json.Value, arena, "[7]", .{});
        const want = try json.parseFromSliceLeaky(json.Value, arena, pair[0], .{});
        const got = try json.parseFromSliceLeaky(json.Value, arena, pair[1], .{});
        try testing.expectEqual(pair[2], try differs(arena, &path, structured, want, got));
    }
}
