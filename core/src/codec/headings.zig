//! Markdown headings (`# Title`) and the section of the body each one covers.
const std = @import("std");
const Allocator = std.mem.Allocator;
const note = @import("note.zig");
const spans = @import("spans.zig");
const text = @import("text.zig");
const Heading = note.Heading;

/// Finds the headings outside code fences, `$$` blocks and quotes. The result
/// is allocated piecemeal, so `arena` should be one.
pub fn parse(arena: Allocator, body: []const u8) Allocator.Error![]Heading {
    var found: std.ArrayList(Heading) = .empty;
    var slug_counts: std.array_hash_map.String(usize) = .empty;
    var fence: ?[]const u8 = null;
    var in_math = false;

    var lines: text.LineIterator = .{ .text = body };
    var number: usize = 0;
    while (lines.next()) |line| : (number += 1) {
        if (fence) |open| {
            if (closesFence(line.text, open)) fence = null;
            continue;
        }
        fence = fenceOpening(line.text);
        if (fence != null) continue;
        if (std.mem.count(u8, line.text, "$$") % 2 == 1) {
            in_math = !in_math;
            continue;
        }
        if (in_math) continue;

        const raw = parseLine(line.text) orelse continue;
        const plain = try plainText(arena, raw.text);
        if (plain.len == 0) continue;
        try found.append(arena, .{
            .level = raw.level,
            .text = plain,
            .anchor = plain,
            .slug = try uniqueSlug(arena, &slug_counts, plain),
            .line = number,
            .start = line.start,
            .end = undefined,
            .chars = undefined,
        });
    }
    try measureSections(arena, found.items, body);
    return found.items;
}

/// Fills in `end` and `chars`. Works backwards, remembering the nearest later
/// heading of each level, so that it stays linear.
fn measureSections(arena: Allocator, headings: []Heading, body: []const u8) Allocator.Error!void {
    // chars_from[i] is the number of characters from heading i to the end.
    const chars_from = try arena.alloc(usize, headings.len + 1);
    chars_from[headings.len] = 0;
    var next_of_level: [7]usize = @splat(headings.len);
    var following = body.len;
    var i = headings.len;
    while (i > 0) {
        i -= 1;
        const heading = &headings[i];
        chars_from[i] = chars_from[i + 1] + text.countChars(body[heading.start..following]);
        following = heading.start;

        const next = std.mem.min(usize, next_of_level[1 .. @as(usize, heading.level) + 1]);
        heading.end = if (next < headings.len) headings[next].start else body.len;
        heading.chars = chars_from[i] - chars_from[next];
        next_of_level[heading.level] = i;
    }
}

/// The run of backticks or tildes that opens a code block, if the line has one.
fn fenceOpening(line: []const u8) ?[]const u8 {
    const start = std.mem.findNone(u8, line, " ") orelse return null;
    if (start > 3) return null;
    const run = spans.runLength(line[start..]);
    const is_fence = run >= 3 and (line[start] == '`' or line[start] == '~');
    return if (is_fence) line[start..][0..run] else null;
}

fn closesFence(line: []const u8, open: []const u8) bool {
    const candidate = text.trim(line);
    if (candidate.len < open.len) return false;
    return candidate[0] == open[0] and spans.runLength(candidate) == candidate.len;
}

const RawHeading = struct { level: u3, text: []const u8 };

fn parseLine(line: []const u8) ?RawHeading {
    if (line.len == 0 or line[0] != '#') return null;
    const level = spans.runLength(line);
    if (level > 6 or level == line.len) return null;
    if (line[level] != ' ' and line[level] != '\t') return null;

    const content = std.mem.trim(u8, line[level..], " \t");
    // A closing run of `#` is decoration, if something comes before it.
    const open = std.mem.trimEnd(u8, content, "#");
    const trimmed = std.mem.trimEnd(u8, open, " \t");
    const closed = open.len < content.len and trimmed.len > 0 and trimmed.len < open.len;
    return .{ .level = @intCast(level), .text = if (closed) trimmed else content };
}

/// Removes markdown formatting: links become their text, emphasis marks go.
fn plainText(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    var unlinked: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    var wikilinks: spans.WikilinkIterator = .{ .text = raw };
    while (wikilinks.next()) |link| {
        try unlinked.appendSlice(arena, raw[copied..link.start]);
        const inner = raw[link.inner_start..link.inner_end];
        const pipe = std.mem.findScalar(u8, inner, '|');
        try unlinked.appendSlice(arena, if (pipe) |i| inner[i + 1 ..] else inner);
        copied = link.end;
    }
    try unlinked.appendSlice(arena, raw[copied..]);

    const unmarked = try removeUrls(arena, unlinked.items);
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < unmarked.len) {
        if (unmarked[i] == '`') {
            i += 1;
            continue;
        }
        if (i + 1 < unmarked.len and unmarked[i] == unmarked[i + 1] and
            std.mem.findScalar(u8, "*_~=", unmarked[i]) != null)
        {
            i += 2;
            continue;
        }
        try out.append(arena, unmarked[i]);
        i += 1;
    }
    return text.collapseSpace(arena, out.items);
}

/// `[text](url)` and `![text](url)` become `text`.
fn removeUrls(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, raw, i, '[')) |open| {
        const close = std.mem.findScalarPos(u8, raw, open, ']') orelse break;
        i = close + 1;
        if (i == raw.len or raw[i] != '(') continue;
        const end = std.mem.findScalarPos(u8, raw, i, ')') orelse break;
        const start = if (open > copied and raw[open - 1] == '!') open - 1 else open;
        try out.appendSlice(arena, raw[copied..start]);
        try out.appendSlice(arena, raw[open + 1 .. close]);
        i = end + 1;
        copied = i;
    }
    try out.appendSlice(arena, raw[copied..]);
    return out.items;
}

fn uniqueSlug(
    arena: Allocator,
    counts: *std.array_hash_map.String(usize),
    plain: []const u8,
) Allocator.Error![]const u8 {
    const base = try slugify(arena, plain);
    const entry = try counts.getOrPut(arena, base);
    if (!entry.found_existing) {
        entry.value_ptr.* = 0;
        return base;
    }
    entry.value_ptr.* += 1;
    var slug: std.ArrayList(u8) = .empty;
    try slug.print(arena, "{s}-{d}", .{ base, entry.value_ptr.* });
    return slug.items;
}

/// Lowercase ASCII letters and digits, with `-` for spaces. Everything else is
/// dropped, accented letters included.
fn slugify(arena: Allocator, plain: []const u8) Allocator.Error![]const u8 {
    var slug: std.ArrayList(u8) = .empty;
    for (try text.lower(arena, plain)) |byte| switch (byte) {
        'a'...'z', '0'...'9' => try slug.append(arena, byte),
        ' ', '-' => if (slug.items.len > 0 and slug.items[slug.items.len - 1] != '-') {
            try slug.append(arena, '-');
        },
        else => {},
    };
    return std.mem.trimEnd(u8, slug.items, "-");
}
