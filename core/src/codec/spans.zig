//! Finding and removing the inline markdown constructs that matter to more
//! than one part of the codec.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// How many times the first byte repeats at the start of `bytes`.
pub fn runLength(bytes: []const u8) usize {
    if (bytes.len == 0) return 0;
    return std.mem.findNone(u8, bytes, bytes[0..1]) orelse bytes.len;
}

pub const Wikilink = struct {
    /// Includes the `!` of an embed.
    start: usize,
    end: usize,
    inner_start: usize,
    inner_end: usize,
};

/// Finds `[[...]]` and `![[...]]`. The inside may be empty; it cannot hold `]`
/// or a line break.
pub const WikilinkIterator = struct {
    text: []const u8,
    index: usize = 0,

    pub fn next(it: *WikilinkIterator) ?Wikilink {
        while (std.mem.findPos(u8, it.text, it.index, "[[")) |open| {
            const inner = open + 2;
            const stop = std.mem.findAnyPos(u8, it.text, inner, "]\n") orelse break;
            if (!std.mem.startsWith(u8, it.text[stop..], "]]")) {
                // No link starting before `stop` can close either.
                it.index = stop;
                continue;
            }
            const embed = open > it.index and it.text[open - 1] == '!';
            it.index = stop + 2;
            return .{
                .start = open - @intFromBool(embed),
                .end = it.index,
                .inner_start = inner,
                .inner_end = stop,
            };
        }
        it.index = it.text.len;
        return null;
    }
};

/// Text with parts removed, and where what is left came from.
pub const Stripped = struct {
    text: []const u8,
    pieces: []const Piece,

    const Piece = struct { start: usize, source: usize };

    /// Where the byte at `index` was in the original text.
    pub fn sourceOffset(stripped: Stripped, index: usize) usize {
        const after = std.sort.partitionPoint(Piece, stripped.pieces, index, struct {
            fn before(wanted: usize, piece: Piece) bool {
                return piece.start <= wanted;
            }
        }.before);
        const piece = stripped.pieces[after - 1];
        return piece.source + (index - piece.start);
    }
};

/// Replaces each code block and each `code span` with a space.
pub fn stripCode(arena: Allocator, body: []const u8) Allocator.Error!Stripped {
    var out: std.ArrayList(u8) = .empty;
    var pieces: std.ArrayList(Stripped.Piece) = .empty;
    var copied: usize = 0;
    var i: usize = 0;
    while (i < body.len) {
        const line_start = i == 0 or body[i - 1] == '\n';
        const end = (if (line_start) fenceEnd(body, i) else null) orelse end: {
            // Anything but a code span ends at the next place one could start.
            if (body[i] != '`') {
                i = std.mem.findAnyPos(u8, body, i, "`\n") orelse body.len;
                if (i < body.len and body[i] == '\n') i += 1;
                continue;
            }
            const stop = std.mem.findAnyPos(u8, body, i + 1, "`\n") orelse break;
            if (body[stop] == '\n') {
                i = stop + 1;
                continue;
            }
            break :end stop + 1;
        };
        try pieces.append(arena, .{ .start = out.items.len, .source = copied });
        try out.appendSlice(arena, body[copied..i]);
        try pieces.append(arena, .{ .start = out.items.len, .source = i });
        try out.append(arena, ' ');
        copied = end;
        i = end;
    }
    try pieces.append(arena, .{ .start = out.items.len, .source = copied });
    try out.appendSlice(arena, body[copied..]);
    return .{ .text = out.items, .pieces = pieces.items };
}

/// Where the code block opening at `start` ends: after a line beginning with
/// the same fence, or at the end of the text if nothing closes it.
fn fenceEnd(body: []const u8, start: usize) ?usize {
    if (body[start] != '`' and body[start] != '~') return null;
    const run = runLength(body[start..]);
    if (run < 3) return null;
    const fence = body[start..][0..run];
    var line = start;
    var closing = false;
    while (std.mem.findScalarPos(u8, body, line, '\n')) |newline| {
        if (closing) return newline;
        line = newline + 1;
        closing = std.mem.startsWith(u8, body[line..], fence);
    }
    // An opening fence on the very last line is not a block.
    return if (line == start) null else body.len;
}

/// Replaces `$$...$$`, which may span lines, with a space.
pub fn stripBlockMath(arena: Allocator, body: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    while (std.mem.findPos(u8, body, copied, "$$")) |open| {
        const close = std.mem.findPos(u8, body, open + 2, "$$") orelse break;
        try out.appendSlice(arena, body[copied..open]);
        try out.append(arena, ' ');
        copied = close + 2;
    }
    try out.appendSlice(arena, body[copied..]);
    return out.items;
}

/// Replaces `$...$` within a line with a space.
pub fn stripInlineMath(arena: Allocator, body: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, body, i, '$')) |open| {
        const stop = std.mem.findAnyPos(u8, body, open + 1, "$\n") orelse break;
        i = stop;
        if (body[stop] == '\n' or stop == open + 1) continue;
        try out.appendSlice(arena, body[copied..open]);
        try out.append(arena, ' ');
        i = stop + 1;
        copied = i;
    }
    try out.appendSlice(arena, body[copied..]);
    return out.items;
}

/// Replaces `[[...]]` with a space.
pub fn stripWikilinks(arena: Allocator, body: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    var links: WikilinkIterator = .{ .text = body };
    while (links.next()) |link| {
        try out.appendSlice(arena, body[copied..link.start]);
        try out.append(arena, ' ');
        copied = link.end;
    }
    try out.appendSlice(arena, body[copied..]);
    return out.items;
}
