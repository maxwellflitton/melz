//! What a codec produces: the structure of one note, whatever format it was
//! stored in. Nothing here knows about markdown.
const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");

/// One parsed note. Owns all of its memory; release it with `deinit`.
///
/// Offsets count bytes into `body`, not into the stored file: the body has had
/// its frontmatter, surrounding whitespace and line ending differences removed.
pub const Note = struct {
    arena: std.heap.ArenaAllocator.State,
    /// From the note's metadata, or else its file name.
    title: []const u8,
    /// Metadata fields in the order they were written.
    frontmatter: Frontmatter,
    /// The note had metadata that could not be read. `frontmatter` is then
    /// empty and the unread text is still at the top of `body`.
    frontmatter_malformed: bool,
    /// Other names the note goes by, as written in its `aliases` field.
    aliases: []const []const u8,
    /// Lowercase, without `#`, sorted, no duplicates.
    tags: []const []const u8,
    /// Every link occurrence, in document order.
    links: []const Link,
    /// The distinct notes linked to, in order of first appearance. Links within
    /// the same note and embedded attachments are left out.
    link_targets: []const []const u8,
    headings: []const Heading,
    /// Valid UTF-8 with `\n` line endings.
    body: []const u8,

    pub fn deinit(note: *Note, gpa: Allocator) void {
        note.arena.promote(gpa).deinit();
        note.* = undefined;
    }

    /// The text of the named section: its heading, its content and all of its
    /// subsections, without trailing whitespace. Null if there is no such heading.
    pub fn section(note: *const Note, name: []const u8) ?[]const u8 {
        const heading = findHeading(note.headings, name) orelse return null;
        return text.trimEnd(note.body[heading.start..heading.end]);
    }
};

pub const Frontmatter = std.array_hash_map.String(Value);

/// A metadata value.
pub const Value = union(enum) {
    null,
    boolean: bool,
    integer: i64,
    float: f64,
    string: []const u8,
    /// A date (`2026-01-31`) or a date and time (`2026-01-31T09:30:00`), ISO 8601.
    timestamp: []const u8,
    list: []const Value,
    /// Source text of a value the codec has no structure for, such as a nested map.
    raw: []const u8,

    /// Writes the value as Python's `str` would. Tags and metadata searches
    /// compare values in this form.
    pub fn format(value: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (value) {
            .null => try writer.writeAll("None"),
            .boolean => |b| try writer.writeAll(if (b) "True" else "False"),
            .integer => |i| try writer.print("{d}", .{i}),
            .float => |f| try formatFloat(f, writer),
            .string, .raw => |s| try writer.writeAll(s),
            .timestamp => |t| for (t) |byte| try writer.writeByte(if (byte == 'T') ' ' else byte),
            .list => |items| {
                try writer.writeByte('[');
                for (items, 0..) |item, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try item.format(writer);
                }
                try writer.writeByte(']');
            },
        }
    }

    fn formatFloat(f: f64, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (std.math.isNan(f)) return writer.writeAll("nan");
        if (std.math.isInf(f)) return writer.writeAll(if (f < 0) "-inf" else "inf");
        const size = @abs(f);
        if (size != 0 and (size < 1e-4 or size >= 1e16)) {
            var buffer: [64]u8 = undefined;
            const digits = std.fmt.bufPrint(&buffer, "{e}", .{f}) catch unreachable; // 17 digits at most
            const mantissa, const exponent = std.mem.cutScalar(u8, digits, 'e').?;
            const negative = exponent[0] == '-';
            const magnitude = if (negative) exponent[1..] else exponent;
            return writer.print("{s}e{c}{s}{s}", .{
                mantissa,
                @as(u8, if (negative) '-' else '+'),
                if (magnitude.len < 2) "0" else "",
                magnitude,
            });
        }
        try writer.print("{d}", .{f});
        if (@trunc(f) == f) try writer.writeAll(".0");
    }
};

pub const Link = struct {
    /// The note linked to, as written. Empty for a link within the same note.
    target: []const u8,
    /// Heading linked to within the target. `A#B` means heading B under heading A.
    heading: ?[]const u8 = null,
    /// Identifier of the block linked to within the target.
    block: ?[]const u8 = null,
    /// Text to show instead of the target.
    display: ?[]const u8 = null,
    /// The target's content is shown in place, rather than linked to.
    embed: bool = false,
    /// Where the link starts in the body.
    offset: usize,
};

pub const Heading = struct {
    /// 1 to 6.
    level: u3,
    /// Plain text, formatting removed.
    text: []const u8,
    /// What a link uses to point at this heading.
    anchor: []const u8,
    /// URL-style name. Repeats within the note are numbered `-1`, `-2` and so
    /// on. Empty if the text has no ASCII letters or digits.
    slug: []const u8,
    /// Line in the body, from 0.
    line: usize,
    /// Where the heading starts in the body.
    start: usize,
    /// Where its section ends: at the next heading of the same or a higher
    /// level, or at the end of the body.
    end: usize,
    /// Size of the section in characters, the heading itself included.
    chars: usize,
};

/// The first heading whose anchor matches, ignoring case, or else the first
/// whose slug does.
pub fn findHeading(headings: []const Heading, name: []const u8) ?Heading {
    const wanted = text.trim(name);
    for (headings) |heading| {
        if (text.eqlFold(heading.anchor, wanted)) return heading;
    }
    for (headings) |heading| {
        if (text.eqlFold(heading.slug, wanted)) return heading;
    }
    return null;
}

test "values print as Python prints them" {
    const cases = [_]struct { Value, []const u8 }{
        .{ .null, "None" },
        .{ .{ .boolean = true }, "True" },
        .{ .{ .integer = -12 }, "-12" },
        .{ .{ .float = 3 }, "3.0" },
        .{ .{ .float = 3.25 }, "3.25" },
        .{ .{ .float = -0.0 }, "-0.0" },
        .{ .{ .float = 1e16 }, "1e+16" },
        .{ .{ .float = 1.5e-5 }, "1.5e-05" },
        .{ .{ .float = -std.math.inf(f64) }, "-inf" },
        .{ .{ .timestamp = "2026-01-31T09:30:00" }, "2026-01-31 09:30:00" },
        .{ .{ .list = &.{ .{ .string = "a" }, .{ .integer = 1 } } }, "[a, 1]" },
    };
    for (cases) |case| try std.testing.expectFmt(case[1], "{f}", .{case[0]});
}
