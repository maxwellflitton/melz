//! Paths as callers write them, and the rules that make them vault keys.
const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("../codec/root.zig").text;

pub const Normalised = union(enum) {
    /// Segments separated by `/`, with none empty and none starting with `.`.
    /// Empty for the root.
    path: []const u8,
    /// Why the path was refused.
    refused: []const u8,
};

/// Reads `\` as `/` and drops empty and `.` segments. Refuses absolute paths,
/// NUL bytes, and any segment starting with `.`, which includes `..`.
pub fn normalise(arena: Allocator, raw: []const u8) Allocator.Error!Normalised {
    if (std.mem.findScalar(u8, raw, 0) != null) return .{ .refused = "path contains a NUL byte" };
    const drive = raw.len >= 2 and std.ascii.isAlphabetic(raw[0]) and raw[1] == ':';
    if (drive or (raw.len > 0 and isSeparator(raw[0]))) {
        return .{ .refused = try std.fmt.allocPrint(arena, "absolute paths are not allowed: {f}", .{quoted(raw)}) };
    }

    var path: std.ArrayList(u8) = .empty;
    var segments = std.mem.splitAny(u8, raw, "/\\");
    while (segments.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".")) continue;
        if (segment[0] == '.') {
            return .{ .refused = try std.fmt.allocPrint(arena, "path component not allowed: {f}", .{quoted(segment)}) };
        }
        if (path.items.len > 0) try path.append(arena, '/');
        try path.appendSlice(arena, segment);
    }
    return .{ .path = path.items };
}

fn isSeparator(byte: u8) bool {
    return byte == '/' or byte == '\\';
}

/// Whether some segment of a key starts with `.`, which hides it.
pub fn isHidden(key: []const u8) bool {
    return std.mem.startsWith(u8, key, ".") or std.mem.find(u8, key, "/.") != null;
}

pub fn isNote(key: []const u8) bool {
    return std.mem.endsWith(u8, key, ".md") and !isHidden(key);
}

/// The directory holding `path`; empty for the root.
pub fn parent(path: []const u8) []const u8 {
    const slash = std.mem.findScalarLast(u8, path, '/') orelse return "";
    return path[0..slash];
}

/// The last segment.
pub fn name(path: []const u8) []const u8 {
    const slash = std.mem.findScalarLast(u8, path, '/') orelse return path;
    return path[slash + 1 ..];
}

/// Drops a final `.md`, in either case.
pub fn withoutExtension(path: []const u8) []const u8 {
    return if (hasExtension(path)) path[0 .. path.len - 3] else path;
}

pub fn hasExtension(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".md");
}

/// Formats text as Python's `repr` does, which is how messages quote input.
pub fn quoted(raw: []const u8) Quoted {
    return .{ .raw = raw };
}

pub const Quoted = struct {
    raw: []const u8,

    pub fn format(value: Quoted, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const has_single = std.mem.findScalar(u8, value.raw, '\'') != null;
        const has_double = std.mem.findScalar(u8, value.raw, '"') != null;
        const quote: u8 = if (has_single and !has_double) '"' else '\'';
        try writer.writeByte(quote);
        var i: usize = 0;
        while (i < value.raw.len) {
            const c = text.decodeAt(value.raw, i);
            defer i += c.len;
            switch (c.codepoint) {
                '\n' => try writer.writeAll("\\n"),
                '\r' => try writer.writeAll("\\r"),
                '\t' => try writer.writeAll("\\t"),
                '\\' => try writer.writeAll("\\\\"),
                ' ' => try writer.writeByte(' '),
                else => if (c.codepoint == quote) {
                    try writer.print("\\{c}", .{quote});
                } else if (isInvisible(c.codepoint)) {
                    if (c.codepoint <= 0xFF) {
                        try writer.print("\\x{x:0>2}", .{c.codepoint});
                    } else {
                        try writer.print("\\u{x:0>4}", .{c.codepoint});
                    }
                } else try writer.writeAll(value.raw[i..][0..c.len]),
            }
        }
        try writer.writeByte(quote);
    }

    /// Control characters, spaces other than ` `, and formatting marks.
    fn isInvisible(codepoint: u21) bool {
        return switch (codepoint) {
            0...0x1F, 0x7F...0xA0, 0xAD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF => true,
            else => text.isSpace(codepoint),
        };
    }
};

const testing = std.testing;

fn expectNormalised(expected: Normalised, raw: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualDeep(expected, try normalise(arena.allocator(), raw));
}

test "normalise accepts paths inside the vault" {
    try expectNormalised(.{ .path = "" }, "");
    try expectNormalised(.{ .path = "" }, "./");
    try expectNormalised(.{ .path = "a/b.md" }, "a/b.md");
    try expectNormalised(.{ .path = "a/b" }, "./a//b/");
    try expectNormalised(.{ .path = "a/b" }, "a\\b");
    try expectNormalised(.{ .path = "caf\u{e9} x/b" }, "caf\u{e9} x/./b");
}

test "normalise refuses paths outside it" {
    try expectNormalised(.{ .refused = "path contains a NUL byte" }, "/a\x00");
    try expectNormalised(.{ .refused = "absolute paths are not allowed: '/etc'" }, "/etc");
    try expectNormalised(.{ .refused = "absolute paths are not allowed: '\\\\etc'" }, "\\etc");
    try expectNormalised(.{ .refused = "absolute paths are not allowed: 'C:/a'" }, "C:/a");
    try expectNormalised(.{ .refused = "path component not allowed: '..'" }, "a/../b");
    try expectNormalised(.{ .refused = "path component not allowed: '.git'" }, "a\\.git\\b");
}

test "hidden keys and notes" {
    try testing.expect(isHidden(".a.md") and isHidden("a/.b/c.md") and !isHidden("a/b.c.md"));
    try testing.expect(isNote("a/b.md") and !isNote("a/.b.md") and !isNote("a.MD") and !isNote("a.png"));
}

test "quoted follows Python's repr" {
    for ([_][2][]const u8{
        .{ "", "''" },
        .{ "a b", "'a b'" },
        .{ "it's", "\"it's\"" },
        .{ "say \"x\"", "'say \"x\"'" },
        .{ "'\"", "'\\'\"'" },
        .{ "a\\b\n\x01", "'a\\\\b\\n\\x01'" },
        .{ "\u{e9}\u{a0}\u{2028}", "'\u{e9}\\xa0\\u2028'" },
    }) |case| try testing.expectFmt(case[1], "{f}", .{quoted(case[0])});
}
