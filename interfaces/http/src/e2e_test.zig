//! Runs the built binary as an MCP client would.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = std.json;
const testing = std.testing;
const io = testing.io;
const comb = @import("comb");
const options = @import("options");
const client = @import("test_client.zig");

/// Reads the port from the line the server prints.
fn listeningOn(line: []const u8, host: []const u8) !Io.net.IpAddress {
    const url = std.mem.cutPrefix(u8, line, "comb-http: listening on http://") orelse return error.UnexpectedLine;
    const authority = std.mem.cutSuffix(u8, url, "/mcp\n") orelse return error.UnexpectedLine;
    const line_host, const port = std.mem.cutScalar(u8, authority, ':') orelse return error.UnexpectedLine;
    try testing.expectEqualStrings(host, line_host);
    // Even if it listens on every address, loopback is one of them.
    return .{ .ip4 = .loopback(try std.fmt.parseInt(u16, port, 10)) };
}

test "a session with the binary" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var child = try std.process.spawn(io, .{
        .argv = &.{ options.exe, "--vault", options.vault, "--read-only", "--port", "0" },
        .stderr = .pipe,
    });
    defer child.kill(io);
    var buffer: [4096]u8 = undefined;
    var stderr = child.stderr.?.readerStreaming(io, &buffer);
    const address = try listeningOn(try stderr.interface.takeDelimiterInclusive('\n'), "127.0.0.1");

    const initialized = try request(arena, address,
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}
    );
    try testing.expectEqual(1, initialized.get("id").?.integer);
    const result = initialized.get("result").?.object;
    try testing.expectEqualStrings("2025-11-25", result.get("protocolVersion").?.string);
    try testing.expectEqualStrings("comb", result.get("serverInfo").?.object.get("name").?.string);

    const notified = try client.exchange(io, arena, address, try client.post(arena,
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
    ));
    try testing.expectEqual(202, notified.status);
    try testing.expectEqualStrings("", notified.body);

    const listed = try request(arena, address,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/list"}
    );
    var found_get_note = false;
    for (listed.get("result").?.object.get("tools").?.array.items) |tool| {
        const name = tool.object.get("name").?.string;
        if (std.mem.eql(u8, name, "get_note")) found_get_note = true;
        try testing.expect(!std.mem.eql(u8, name, "write_note"));
    }
    try testing.expect(found_get_note);

    const called = try request(arena, address,
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"journal/monday"}}}
    );
    const note = called.get("result").?.object.get("structuredContent").?.object;
    try testing.expectEqualStrings("journal/monday.md", note.get("path").?.string);
}

fn request(arena: Allocator, address: Io.net.IpAddress, message: []const u8) !json.ObjectMap {
    const response = try client.exchange(io, arena, address, try client.post(arena, message));
    try testing.expectEqual(200, response.status);
    return (try json.parseFromSliceLeaky(json.Value, arena, response.body, .{})).object;
}

test "listening beyond loopback comes with a warning" {
    var child = try std.process.spawn(io, .{
        .argv = &.{ options.exe, "--vault", options.vault, "--read-only", "--port", "0", "--host", "0.0.0.0" },
        .stderr = .pipe,
    });
    defer child.kill(io);
    var buffer: [4096]u8 = undefined;
    var stderr = child.stderr.?.readerStreaming(io, &buffer);
    const warning = try stderr.interface.takeDelimiterInclusive('\n');
    try testing.expect(std.mem.startsWith(u8, warning, "comb-http: warning: there is no authentication"));
    _ = try listeningOn(try stderr.interface.takeDelimiterInclusive('\n'), "0.0.0.0");
}

fn expectRun(args: []const []const u8, exit_code: u8, stdout: []const u8, stderr: []const u8) !void {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(testing.allocator);
    try argv.append(testing.allocator, options.exe);
    try argv.appendSlice(testing.allocator, args);
    const result = try std.process.run(testing.allocator, io, .{ .argv = argv.items });
    defer testing.allocator.free(result.stdout);
    defer testing.allocator.free(result.stderr);
    try testing.expectEqualStrings(stderr, result.stderr);
    try testing.expect(std.mem.startsWith(u8, result.stdout, stdout));
    try testing.expectEqual(std.process.Child.Term{ .exited = exit_code }, result.term);
}

test "what keeps it from starting" {
    try expectRun(&.{}, 2, "", "comb-http: --vault <path> is required; see --help\n");
    try expectRun(&.{ "--vault", "no/such/vault" }, 2, "", "comb-http: cannot open the vault: root does not exist: no/such/vault\n");

    var taken = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer taken.deinit(io);
    var port_buffer: [5]u8 = undefined;
    var message_buffer: [128]u8 = undefined;
    const port = taken.socket.address.getPort();
    try expectRun(
        &.{ "--vault", options.vault, "--port", try std.mem.print(&port_buffer, "{d}", .{port}) },
        1,
        "",
        try std.mem.print(&message_buffer, "comb-http: cannot listen on 127.0.0.1:{d}: AddressInUse\n", .{port}),
    );
}

test "--version and --help" {
    try expectRun(&.{"--version"}, 0, "comb-http " ++ comb.version ++ "\n", "");
    try expectRun(&.{"--help"}, 0, "Usage: comb-http --vault <path>", "");
}
