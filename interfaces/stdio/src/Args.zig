//! The command line.
const Args = @This();

const std = @import("std");

vault: []const u8,
read_only: bool = false,

pub const usage =
    \\Usage: comb-stdio --vault <path> [--read-only]
    \\
    \\Serves a folder of markdown notes as an MCP server over stdin and stdout.
    \\
    \\  --vault <path>  the folder of notes; it must exist
    \\  --read-only     refuse changes, and hide the tools that make them
    \\  --version       print the version and exit
    \\  --help          print this and exit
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
    missing_vault_path,
    repeated_vault,
    unknown: []const u8,

    pub fn format(invalid: Invalid, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (invalid) {
            .missing_vault => try w.writeAll("--vault <path> is required"),
            .missing_vault_path => try w.writeAll("--vault needs a path"),
            .repeated_vault => try w.writeAll("--vault may be given only once"),
            .unknown => |arg| try w.print("unknown argument: {s}", .{arg}),
        }
        try w.writeAll("; see --help");
    }
};

/// `args` excludes the program name. The result points into it.
pub fn parse(args: []const [:0]const u8) Command {
    var vault: ?[]const u8 = null;
    var read_only = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--help")) return .help;
        if (std.mem.eql(u8, arg, "--version")) return .version;
        if (std.mem.eql(u8, arg, "--read-only")) {
            read_only = true;
        } else if (std.mem.eql(u8, arg, "--vault")) {
            if (vault != null) return .{ .invalid = .repeated_vault };
            i += 1;
            if (i == args.len or args[i].len == 0) return .{ .invalid = .missing_vault_path };
            vault = args[i];
        } else return .{ .invalid = .{ .unknown = arg } };
    }
    return .{ .serve = .{
        .vault = vault orelse return .{ .invalid = .missing_vault },
        .read_only = read_only,
    } };
}

const testing = std.testing;

test "a vault, writable unless asked otherwise" {
    try testing.expectEqualDeep(Command{ .serve = .{ .vault = "notes" } }, parse(&.{ "--vault", "notes" }));
    const read_only: Command = .{ .serve = .{ .vault = "my notes", .read_only = true } };
    try testing.expectEqualDeep(read_only, parse(&.{ "--vault", "my notes", "--read-only" }));
    try testing.expectEqualDeep(read_only, parse(&.{ "--read-only", "--vault", "my notes" }));
}

test "--version and --help need no vault" {
    try testing.expectEqualDeep(Command.version, parse(&.{"--version"}));
    try testing.expectEqualDeep(Command.help, parse(&.{"--help"}));
    try testing.expectEqualDeep(Command.help, parse(&.{ "--vault", "notes", "--help" }));
}

test "bad arguments are explained" {
    const cases = [_]struct { []const [:0]const u8, []const u8 }{
        .{ &.{}, "--vault <path> is required; see --help" },
        .{ &.{"--read-only"}, "--vault <path> is required; see --help" },
        .{ &.{"--vault"}, "--vault needs a path; see --help" },
        .{ &.{ "--vault", "" }, "--vault needs a path; see --help" },
        .{ &.{ "--vault", "a", "--vault", "b" }, "--vault may be given only once; see --help" },
        // A misspelt --read-only must not leave the vault writable.
        .{ &.{ "--vault", "a", "--readonly" }, "unknown argument: --readonly; see --help" },
    };
    for (cases) |case| {
        const args, const expected = case;
        var buffer: [128]u8 = undefined;
        try testing.expectEqualStrings(expected, try std.fmt.bufPrint(&buffer, "{f}", .{parse(args).invalid}));
    }
}
