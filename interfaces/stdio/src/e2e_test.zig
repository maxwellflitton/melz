//! Runs the built binary as an MCP client would.
const std = @import("std");
const Io = std.Io;
const json = std.json;
const testing = std.testing;
const io = testing.io;
const comb = @import("comb");
const options = @import("options");

fn run(args: []const []const u8) !std.process.RunResult {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(testing.allocator);
    try argv.append(testing.allocator, options.exe);
    try argv.appendSlice(testing.allocator, args);
    return std.process.run(testing.allocator, io, .{ .argv = argv.items });
}

fn expectRun(args: []const []const u8, exit_code: u8, stdout: []const u8, stderr: []const u8) !void {
    const result = try run(args);
    defer testing.allocator.free(result.stdout);
    defer testing.allocator.free(result.stderr);
    try testing.expectEqualStrings(stderr, result.stderr);
    try testing.expectEqualStrings(stdout, result.stdout);
    try testing.expectEqual(std.process.Child.Term{ .exited = exit_code }, result.term);
}

test "a session over pipes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var child = try std.process.spawn(io, .{
        .argv = &.{ options.exe, "--vault", options.vault, "--read-only" },
        .stdin = .pipe,
        .stdout = .pipe,
    });
    defer child.kill(io);
    var in = child.stdin.?.writerStreaming(io, &.{});
    var buffer: [4096]u8 = undefined;
    var out = child.stdout.?.readerStreaming(io, &buffer);

    // Each response is read before the next request is sent, which only works
    // if the server flushes.
    const initialized = try request(arena, &in.interface, &out.interface,
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}
    );
    try testing.expectEqual(1, initialized.get("id").?.integer);
    const result = initialized.get("result").?.object;
    try testing.expectEqualStrings("2025-11-25", result.get("protocolVersion").?.string);
    try testing.expectEqualStrings("comb", result.get("serverInfo").?.object.get("name").?.string);

    // If this were answered, the next response would have the wrong id.
    try in.interface.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n");

    const listed = try request(arena, &in.interface, &out.interface,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/list"}
    );
    try testing.expectEqual(2, listed.get("id").?.integer);
    var found_get_note = false;
    for (listed.get("result").?.object.get("tools").?.array.items) |tool| {
        const name = tool.object.get("name").?.string;
        if (std.mem.eql(u8, name, "get_note")) found_get_note = true;
        try testing.expect(!std.mem.eql(u8, name, "write_note"));
    }
    try testing.expect(found_get_note);

    const called = try request(arena, &in.interface, &out.interface,
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"journal/monday"}}}
    );
    try testing.expectEqual(3, called.get("id").?.integer);
    const note = called.get("result").?.object.get("structuredContent").?.object;
    try testing.expectEqualStrings("journal/monday.md", note.get("path").?.string);

    child.stdin.?.close(io);
    child.stdin = null;
    try testing.expectError(error.EndOfStream, out.interface.takeByte());
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(io));
}

fn request(arena: std.mem.Allocator, in: *Io.Writer, out: *Io.Reader, message: []const u8) !json.ObjectMap {
    try in.print("{s}\n", .{message});
    var line: Io.Writer.Allocating = .init(arena);
    _ = try out.streamDelimiter(&line.writer, '\n');
    out.toss(1);
    return (try json.parseFromSliceLeaky(json.Value, arena, line.written(), .{})).object;
}

test "a vault that cannot be opened" {
    try expectRun(&.{ "--vault", "no/such/vault" }, 2, "", "comb-stdio: cannot open the vault: root does not exist: no/such/vault\n");

    const file = options.vault ++ "/index.md";
    try expectRun(&.{ "--vault", file }, 2, "", "comb-stdio: cannot open the vault: root is not a directory: " ++ file ++ "\n");
}

test "bad arguments, --version and --help" {
    try expectRun(&.{}, 2, "", "comb-stdio: --vault <path> is required; see --help\n");
    try expectRun(&.{"--version"}, 0, "comb-stdio " ++ comb.version ++ "\n", "");

    const help = try run(&.{"--help"});
    defer testing.allocator.free(help.stdout);
    defer testing.allocator.free(help.stderr);
    try testing.expect(help.term.success());
    try testing.expect(std.mem.startsWith(u8, help.stdout, "Usage: comb-stdio --vault <path>"));
}

test "no input is a clean exit" {
    try expectRun(&.{ "--vault", options.vault }, 0, "", "");
}
