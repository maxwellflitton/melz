//! Wikilinks: `[[Target]]`, `[[Target#Heading|shown]]`, `![[Target]]`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const note = @import("note.zig");
const spans = @import("spans.zig");
const text = @import("text.zig");
const Link = note.Link;

/// Every link outside code, in document order. `code_free` is `body` without
/// its code; results borrow from both.
pub fn parse(arena: Allocator, body: []const u8, code_free: spans.Stripped) Allocator.Error![]Link {
    var links: std.ArrayList(Link) = .empty;
    var found: spans.WikilinkIterator = .{ .text = code_free.text };
    while (found.next()) |span| {
        if (span.inner_start == span.inner_end) continue;
        const inner = code_free.text[span.inner_start..span.inner_end];
        const target_len = std.mem.findAny(u8, inner, "#|") orelse inner.len;

        var link: Link = .{
            .target = trimPart(inner[0..target_len]),
            .embed = code_free.text[span.start] == '!',
            .offset = code_free.sourceOffset(span.start),
        };
        if (target_len < inner.len) {
            // From here on use the body, so that code in the shown text survives.
            const from = code_free.sourceOffset(span.inner_start + target_len);
            const to = code_free.sourceOffset(span.inner_end);
            const pipe = std.mem.findScalarPos(u8, body[0..to], from, '|') orelse to;
            if (pipe < to) link.display = text.trim(body[pipe + 1 .. to]);
            if (pipe > from) {
                const place = trimPart(body[from + 1 .. pipe]);
                if (std.mem.startsWith(u8, place, "^")) {
                    link.block = place[1..];
                } else link.heading = place;
            }
        }
        try links.append(arena, link);
    }
    return links.items;
}

/// In a table the `|` is written `\|`, which leaves a backslash behind.
fn trimPart(part: []const u8) []const u8 {
    return text.trim(std.mem.trimEnd(u8, part, "\\"));
}

/// The distinct targets that name notes, in order of first appearance.
pub fn noteTargets(arena: Allocator, links: []const Link) Allocator.Error![]const []const u8 {
    var targets: std.array_hash_map.String(void) = .empty;
    for (links) |link| {
        if (link.target.len == 0 or (link.embed and isAttachment(link.target))) continue;
        try targets.put(arena, link.target, {});
    }
    return targets.keys();
}

/// Whether the target has a file extension other than `.md`.
fn isAttachment(target: []const u8) bool {
    const extension = splitFileName(target).extension;
    return extension.len > 0 and !std.ascii.eqlIgnoreCase(extension, ".md");
}

pub const FileName = struct { stem: []const u8, extension: []const u8 };

/// Splits the last component of a `/` path. Leading dots are part of the stem.
pub fn splitFileName(path: []const u8) FileName {
    var name: []const u8 = "";
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len > 0 and !std.mem.eql(u8, part, ".")) name = part;
    }
    const first = std.mem.findNone(u8, name, ".") orelse name.len;
    const dot = std.mem.findScalarLast(u8, name, '.') orelse name.len;
    const cut = if (dot < first) name.len else dot;
    return .{ .stem = name[0..cut], .extension = name[cut..] };
}
