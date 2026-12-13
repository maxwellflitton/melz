//! The return codes of the C API. `comb_code` in include/comb.h is the same
//! list; a test below compares the two.
const std = @import("std");
const comb = @import("comb");

pub const Code = enum(c_int) {
    COMB_OK = 0,
    COMB_ERR_INVALID_ARGUMENT = 1,
    COMB_ERR_OUT_OF_MEMORY = 2,
    COMB_ERR_INVALID_CONFIG = 3,
    COMB_ERR_ROOT_NOT_FOUND = 4,
    COMB_ERR_ACCESS_DENIED = 5,
    COMB_ERR_OPEN_FAILED = 6,
    COMB_ERR_INTERNAL = 7,

    /// Takes the errors of `handle` too, which are among these.
    pub fn fromError(err: comb.mcp.OpenError) Code {
        return switch (err) {
            error.OutOfMemory => .COMB_ERR_OUT_OF_MEMORY,
            error.InvalidConfig => .COMB_ERR_INVALID_CONFIG,
            error.RootNotFound => .COMB_ERR_ROOT_NOT_FOUND,
            error.AccessDenied => .COMB_ERR_ACCESS_DENIED,
            error.OpenFailure => .COMB_ERR_OPEN_FAILED,
            // Nothing here ever cancels.
            error.Canceled => .COMB_ERR_INTERNAL,
        };
    }

    /// The name of any number, as documented for `comb_strerror`.
    pub fn name(number: c_int) [:0]const u8 {
        const code = std.enums.fromInt(Code, number) orelse return "COMB_ERR_UNKNOWN";
        return @tagName(code);
    }
};

test "comb.h lists the same codes and ABI version" {
    const header = @embedFile("comb.h");
    const start = std.mem.find(u8, header, "typedef enum comb_code {").?;
    const end = std.mem.findPos(u8, header, start, "} comb_code;").?;

    var listed: usize = 0;
    var lines = std.mem.splitScalar(u8, header[start..end], '\n');
    while (lines.next()) |line| {
        const enumerator = std.mem.trim(u8, line, " ,\r");
        if (!std.mem.startsWith(u8, enumerator, "COMB_")) continue;
        var halves = std.mem.splitSequence(u8, enumerator, " = ");
        const name = halves.first();
        const number = try std.fmt.parseInt(c_int, halves.rest(), 10);
        try std.testing.expectEqualStrings(name, Code.name(number));
        listed += 1;
    }
    try std.testing.expectEqual(std.enums.values(Code).len, listed);

    var buffer: [64]u8 = undefined;
    const define = try std.fmt.bufPrint(&buffer, "#define COMB_ABI_VERSION {d}u", .{comb.abi_version});
    try std.testing.expect(std.mem.find(u8, header, define) != null);
}
