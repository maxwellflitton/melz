//! comb-stdio: serves a vault as an MCP server over stdin and stdout.
//!
//! This package parses arguments and moves bytes; all behaviour lives in the
//! core. stdout carries only protocol messages, so errors go to stderr.
const std = @import("std");
const Io = std.Io;
const comb = @import("comb");
const Args = @import("Args.zig");
const serve = @import("serve.zig").serve;

/// Serving stopped before the end of the input.
const exit_failure = 1;
/// Bad arguments, or a vault that cannot be opened.
const exit_usage = 2;

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();

    // Streaming, because a positional write to a redirected stdout would
    // overwrite the start of the file.
    var out_buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &out_buffer);
    const out = &stdout.interface;

    const argv = try init.minimal.args.toSlice(arena);
    const args = switch (Args.parse(if (argv.len == 0) argv else argv[1..])) {
        .serve => |args| args,
        .help => {
            try out.writeAll(Args.usage);
            try out.flush();
            return 0;
        },
        .version => {
            try out.print("comb-stdio {s}\n", .{comb.version});
            try out.flush();
            return 0;
        },
        .invalid => |invalid| return fail(exit_usage, "{f}", .{invalid}),
    };

    var diagnostic: comb.mcp.Diagnostic = .{};
    const store = comb.mcp.Store.open(io, init.gpa, arena, .{
        .backend = .{ .disk = .{ .root = args.vault } },
        .read_only = args.read_only,
    }, &diagnostic) catch |err|
        return fail(exit_usage, "cannot open the vault: {s}", .{diagnostic.message orelse @errorName(err)});
    defer store.close(io);

    var in_buffer: [4096]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &in_buffer);
    serve(store, io, init.gpa, &stdin.interface, out) catch |err| return switch (err) {
        error.ReadFailed => fail(exit_failure, "cannot read stdin: {t}", .{stdin.err.?}),
        error.WriteFailed => fail(exit_failure, "cannot write to stdout: {t}", .{stdout.err.?}),
        else => |e| fail(exit_failure, "{t}", .{e}),
    };
    return 0;
}

fn fail(exit_code: u8, comptime format: []const u8, args: anytype) u8 {
    std.debug.print("comb-stdio: " ++ format ++ "\n", args);
    return exit_code;
}

test {
    _ = Args;
    _ = @import("serve.zig");
}
