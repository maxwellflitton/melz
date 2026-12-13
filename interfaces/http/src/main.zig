//! comb-http: serves a vault as an MCP server over streamable HTTP.
//!
//! This package parses arguments and speaks HTTP; all behaviour lives in the
//! core. There is no authentication: see `Args.usage`.
const std = @import("std");
const Io = std.Io;
const comb = @import("comb");
const Args = @import("Args.zig");
const message = @import("message.zig");
const server = @import("server.zig");

/// The address cannot be listened on, or serving stopped.
const exit_failure = 1;
/// Bad arguments, or a vault that cannot be opened.
const exit_usage = 2;

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();

    const argv = try init.minimal.args.toSlice(arena);
    const args = switch (try Args.parse(arena, if (argv.len == 0) argv else argv[1..])) {
        .serve => |args| args,
        .help => return print(io, Args.usage, .{}),
        .version => return print(io, "comb-http {s}\n", .{comb.version}),
        .invalid => |invalid| return fail(exit_usage, "{f}", .{invalid}),
    };

    var diagnostic: comb.mcp.Diagnostic = .{};
    const store = comb.mcp.Store.open(io, init.gpa, arena, .{
        .backend = .{ .disk = .{ .root = args.vault } },
        .read_only = args.read_only,
    }, &diagnostic) catch |err|
        return fail(exit_usage, "cannot open the vault: {s}", .{diagnostic.message orelse @errorName(err)});
    defer store.close(io);

    var listener = server.listen(io, args.address) catch |err|
        return fail(exit_failure, "cannot listen on {f}: {t}", .{ args.address, err });
    defer listener.deinit(io);

    if (!message.isLoopback(args.address))
        std.debug.print("comb-http: warning: there is no authentication, and other machines may be able to connect\n", .{});
    std.debug.print("comb-http: listening on http://{f}{s}\n", .{ listener.socket.address, message.path });

    server.serve(store, io, init.gpa, &listener, .{
        .rules = .{ .allow_origins = args.allow_origins },
    }) catch |err| return fail(exit_failure, "cannot accept connections: {t}", .{err});
    return 0;
}

fn print(io: Io, comptime format: []const u8, args: anytype) !u8 {
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    try stdout.interface.print(format, args);
    try stdout.interface.flush();
    return 0;
}

fn fail(exit_code: u8, comptime format: []const u8, args: anytype) u8 {
    std.debug.print("comb-http: " ++ format ++ "\n", args);
    return exit_code;
}

test {
    _ = Args;
    _ = @import("message_test.zig");
    _ = server;
    _ = @import("server_test.zig");
}
