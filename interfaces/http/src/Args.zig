//! The command line.
const Args = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const net = std.Io.net;

vault: []const u8,
read_only: bool = false,
/// Port 0 asks the system for a free one.
address: net.IpAddress = .{ .ip4 = .loopback(default_port) },
allow_origins: []const []const u8 = &.{},

const default_port = 8080;

pub const usage =
    \\Usage: comb-http --vault <path> [--read-only] [--host <address>] [--port <port>]
    \\                 [--allow-origin <origin>]...
    \\
    \\Serves a folder of markdown notes as an MCP server over streamable HTTP, at
    \\http://<address>:<port>/mcp
    \\
    \\There is no authentication: anyone who can reach the port can use the notes.
    \\Keep it on this machine, or behind something that authenticates.
    \\
    \\  --vault <path>           the folder of notes; it must exist
    \\  --read-only              refuse changes, and hide the tools that make them
    \\  --host <address>         the IP address to listen on (default 127.0.0.1)
    \\  --port <port>            the port to listen on (default 8080); 0 picks a free one
    \\  --allow-origin <origin>  also accept requests from web pages of this origin,
    \\                           such as https://notes.example; may be repeated
    \\  --version                print the version and exit
    \\  --help                   print this and exit
    \\
;

pub const Command = union(enum) {
    serve: Args,
    version,
    help,
    invalid: Invalid,
};

/// Why the arguments were refused. Prints as one line.
pub const Invalid = union(enum) {
    missing_vault,
    missing_value: []const u8,
    repeated: []const u8,
    bad_host: []const u8,
    bad_port: []const u8,
    bad_origin: []const u8,
    unknown: []const u8,

    pub fn format(invalid: Invalid, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (invalid) {
            .missing_vault => try w.writeAll("--vault <path> is required"),
            .missing_value => |option| try w.print("{s} needs a value", .{option}),
            .repeated => |option| try w.print("{s} may be given only once", .{option}),
            .bad_host => |host| try w.print("--host must be an IP address, not {s}", .{host}),
            .bad_port => |port| try w.print("--port must be a number up to 65535, not {s}", .{port}),
            .bad_origin => |origin| try w.print("--allow-origin must look like https://notes.example, not {s}", .{origin}),
            .unknown => |arg| try w.print("unknown argument: {s}", .{arg}),
        }
        try w.writeAll("; see --help");
    }
};

const Option = enum { @"--vault", @"--host", @"--port", @"--allow-origin" };

/// `args` excludes the program name. The result points into it, and the list of
/// origins is allocated in `arena`.
pub fn parse(arena: Allocator, args: []const [:0]const u8) Allocator.Error!Command {
    var vault: ?[]const u8 = null;
    var host: ?net.IpAddress = null;
    var port: ?u16 = null;
    var origins: std.ArrayList([]const u8) = .empty;
    var read_only = false;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--help")) return .help;
        if (std.mem.eql(u8, arg, "--version")) return .version;
        if (std.mem.eql(u8, arg, "--read-only")) {
            read_only = true;
            continue;
        }
        const option = std.meta.stringToEnum(Option, arg) orelse return .{ .invalid = .{ .unknown = arg } };
        const repeated = switch (option) {
            .@"--vault" => vault != null,
            .@"--host" => host != null,
            .@"--port" => port != null,
            .@"--allow-origin" => false,
        };
        if (repeated) return .{ .invalid = .{ .repeated = arg } };
        i += 1;
        if (i == args.len or args[i].len == 0) return .{ .invalid = .{ .missing_value = arg } };
        const value = args[i];
        switch (option) {
            .@"--vault" => vault = value,
            .@"--host" => host = net.IpAddress.parse(value, 0) catch return .{ .invalid = .{ .bad_host = value } },
            .@"--port" => port = std.fmt.parseInt(u16, value, 10) catch return .{ .invalid = .{ .bad_port = value } },
            .@"--allow-origin" => {
                if (!isOrigin(value)) return .{ .invalid = .{ .bad_origin = value } };
                try origins.append(arena, value);
            },
        }
    }

    var address: net.IpAddress = host orelse .{ .ip4 = .loopback(0) };
    address.setPort(port orelse default_port);
    return .{ .serve = .{
        .vault = vault orelse return .{ .invalid = .missing_vault },
        .read_only = read_only,
        .address = address,
        .allow_origins = origins.items,
    } };
}

/// Whether a browser could send this: a scheme and a host, and nothing after.
/// One with a path, or `*`, would never match and is better refused at once.
fn isOrigin(text: []const u8) bool {
    const scheme, const host = std.mem.cut(u8, text, "://") orelse return false;
    return scheme.len > 0 and host.len > 0 and std.mem.findAny(u8, host, "/?#*@ ") == null;
}

const testing = std.testing;

fn expectServe(expected: Args, args: []const [:0]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualDeep(Command{ .serve = expected }, try parse(arena.allocator(), args));
}

test "loopback and writable unless asked otherwise" {
    try expectServe(.{ .vault = "notes" }, &.{ "--vault", "notes" });
    try testing.expectEqualDeep(
        net.IpAddress{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 8080 } },
        (Args{ .vault = "notes" }).address,
    );
}

test "every option" {
    try expectServe(.{
        .vault = "my notes",
        .read_only = true,
        .address = .{ .ip4 = .{ .bytes = .{ 0, 0, 0, 0 }, .port = 0 } },
        .allow_origins = &.{ "https://a.example", "http://b.example:81" },
    }, &.{
        "--port",         "0",                   "--allow-origin", "https://a.example", "--read-only",
        "--allow-origin", "http://b.example:81", "--host",         "0.0.0.0",           "--vault",
        "my notes",
    });
    try expectServe(
        .{ .vault = "a", .address = .{ .ip6 = .loopback(8080) } },
        &.{ "--vault", "a", "--host", "::1" },
    );
}

test "--version and --help need no vault" {
    try testing.expectEqualDeep(Command.version, try parse(testing.failing_allocator, &.{"--version"}));
    try testing.expectEqualDeep(Command.help, try parse(testing.failing_allocator, &.{ "--vault", "notes", "--help" }));
}

test "bad arguments are explained" {
    const cases = [_]struct { []const [:0]const u8, []const u8 }{
        .{ &.{}, "--vault <path> is required; see --help" },
        .{ &.{"--vault"}, "--vault needs a value; see --help" },
        .{ &.{ "--vault", "" }, "--vault needs a value; see --help" },
        .{ &.{ "--vault", "a", "--vault", "b" }, "--vault may be given only once; see --help" },
        .{ &.{ "--port", "1", "--port", "2" }, "--port may be given only once; see --help" },
        .{ &.{ "--port", "65536" }, "--port must be a number up to 65535, not 65536; see --help" },
        .{ &.{ "--host", "localhost" }, "--host must be an IP address, not localhost; see --help" },
        .{ &.{ "--allow-origin", "*" }, "--allow-origin must look like https://notes.example, not *; see --help" },
        .{ &.{ "--allow-origin", "https://a.example/" }, "--allow-origin must look like https://notes.example, not https://a.example/; see --help" },
        // A misspelt --read-only must not leave the vault writable.
        .{ &.{ "--vault", "a", "--readonly" }, "unknown argument: --readonly; see --help" },
    };
    for (cases) |case| {
        const args, const expected = case;
        var buffer: [128]u8 = undefined;
        const command = try parse(testing.failing_allocator, args);
        try testing.expectEqualStrings(expected, try std.mem.print(&buffer, "{f}", .{command.invalid}));
    }
}
