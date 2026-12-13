//! Tags, from frontmatter and from `#tag` in the body.
const std = @import("std");
const Allocator = std.mem.Allocator;
const note = @import("note.zig");
const spans = @import("spans.zig");
const text = @import("text.zig");

const TagSet = std.array_hash_map.String(void);

/// All tags of a note, normalised, sorted and without duplicates. `code_free`
/// is the body without its code.
pub fn parse(
    arena: Allocator,
    frontmatter: *const note.Frontmatter,
    code_free: []const u8,
) Allocator.Error![]const []const u8 {
    var tags: TagSet = .empty;
    for ([_][]const u8{ "tags", "tag" }) |field| {
        const value = frontmatter.get(field) orelse continue;
        switch (value) {
            .string => |string| {
                var words = std.mem.splitScalar(u8, string, ',');
                while (words.next()) |word| try addWords(arena, &tags, word);
            },
            .list => |items| for (items) |item| try addValue(arena, &tags, item),
            else => try addValue(arena, &tags, value),
        }
    }

    const no_blocks = try spans.stripBlockMath(arena, code_free);
    const no_math = try spans.stripInlineMath(arena, no_blocks);
    try addInline(arena, &tags, try spans.stripWikilinks(arena, no_math));

    const names = tags.keys();
    std.mem.sort([]const u8, names, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lessThan);
    return names;
}

fn addWords(arena: Allocator, tags: *TagSet, words: []const u8) Allocator.Error!void {
    const spaced = try text.collapseSpace(arena, words);
    var parts = std.mem.splitScalar(u8, spaced, ' ');
    while (parts.next()) |part| try add(arena, tags, part);
}

fn addValue(arena: Allocator, tags: *TagSet, value: note.Value) Allocator.Error!void {
    switch (value) {
        // Nothing that could be meant as a tag name.
        .null, .list, .raw => {},
        .string => |string| try add(arena, tags, string),
        else => {
            var printed: std.ArrayList(u8) = .empty;
            try printed.print(arena, "{f}", .{value});
            try add(arena, tags, printed.items);
        },
    }
}

fn add(arena: Allocator, tags: *TagSet, raw: []const u8) Allocator.Error!void {
    const tag = try text.lower(arena, std.mem.trimStart(u8, text.trim(raw), "#"));
    if (tag.len == 0 or text.isDigits(tag)) return;
    try tags.put(arena, tag, {});
}

/// A `#` counts unless it follows a word character or `/`, as in a URL. The tag
/// starts with an ASCII letter, digit or `_`.
fn addInline(arena: Allocator, tags: *TagSet, body: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, body, i, '#')) |hash| {
        i = hash + 1;
        if (hash > 0) {
            const before = text.decodeBefore(body, hash).codepoint;
            if (before == '/' or text.isWord(before)) continue;
        }
        if (i == body.len or body[i] >= 0x80 or !text.isWord(body[i])) continue;
        while (i < body.len) {
            const c = text.decodeAt(body, i);
            if (c.codepoint != '/' and c.codepoint != '-' and !text.isWord(c.codepoint)) break;
            i += c.len;
        }
        try add(arena, tags, body[hash + 1 .. i]);
    }
}
