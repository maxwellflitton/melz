//! Runs every case of the core's conformance suite over HTTP. The comparison is
//! that of `core/src/mcp/conformance_test.zig`; the format is documented in the
//! book under Reference, Conformance Suite.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = std.json;
const testing = std.testing;
const io = testing.io;
const comb = @import("comb");
const mcp = comb.mcp;
const options = @import("options");
const server = @import("server.zig");
const client = @import("test_client.zig");

const Case = struct {
    name: []const u8,
    config: json.Value,
    steps: []const struct { request: json.Value, response: json.Value },
};

test "every conformance case passes over HTTP" {
    var dir = try Io.Dir.cwd().openDir(io, options.cases, .{ .iterate = true });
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
        runCase(arena, file.name, source) catch |err| {
            std.debug.print("{s}: {t}\n", .{ file.name, err });
            failed += 1;
        };
    }
    if (cases == 0) return error.NoConformanceCases;
    if (failed > 0) {
        std.debug.print("{d} of {d} conformance cases failed\n", .{ failed, cases });
        return error.ConformanceCasesFailed;
    }
}

fn runCase(arena: Allocator, file: []const u8, source: []const u8) !void {
    const case = try json.parseFromSliceLeaky(Case, arena, source, .{});
    if (case.steps.len == 0) return error.CaseHasNoSteps;

    var diagnostic: mcp.Diagnostic = .{};
    errdefer if (diagnostic.message) |message| std.debug.print("{s}\n", .{message});
    const config: mcp.Config = try .parse(arena, try json.Stringify.valueAlloc(arena, case.config, .{}), &diagnostic);
    const store: *mcp.Store = try .open(io, testing.allocator, arena, config, &diagnostic);
    defer store.close(io);

    var listener = try server.listen(io, .{ .ip4 = .loopback(0) });
    defer listener.deinit(io);
    var serving = try io.concurrent(server.serve, .{ store, io, testing.allocator, &listener, server.Options{} });
    defer serving.cancel(io) catch {};

    var failed = false;
    for (case.steps, 1..) |step, number| {
        runStep(arena, listener.socket.address, step.request, step.response) catch |err| {
            std.debug.print("{s} ({s}) step {d}: {t}\n", .{ file, case.name, number, err });
            failed = true;
        };
    }
    if (failed) return error.StepsFailed;
}

fn runStep(arena: Allocator, address: Io.net.IpAddress, request: json.Value, expected: json.Value) !void {
    const message = try json.Stringify.valueAlloc(arena, request, .{});
    const response = try client.exchange(io, arena, address, try client.post(arena, message));
    if (expected == .null) {
        try testing.expectEqual(202, response.status);
        return testing.expectEqualStrings("", response.body);
    }
    try testing.expectEqual(200, response.status);
    try testing.expectEqualStrings("application/json", response.header("content-type") orelse "");

    const actual = try json.parseFromSliceLeaky(json.Value, arena, response.body, .{});
    var path: std.ArrayList(u8) = .empty;
    if (try differs(arena, &path, structuredContent(actual), expected, actual)) {
        std.debug.print("differs at {s}\n{s}\n", .{ path.items, response.body[0..@min(response.body.len, 2000)] });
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
                return !std.mem.eql(u8, comb.version, actual.string);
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
