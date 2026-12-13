//! The Obsidian-flavoured markdown codec.
const std = @import("std");
const Allocator = std.mem.Allocator;
const frontmatter = @import("frontmatter.zig");
const headings = @import("headings.zig");
const links = @import("links.zig");
const note = @import("note.zig");
const spans = @import("spans.zig");
const tags = @import("tags.zig");
const text = @import("text.zig");
const Note = note.Note;
const Value = note.Value;

/// Parses a note. Any bytes are accepted: the only possible failure is running
/// out of memory. `path` is only used to name a note without a title.
/// The result does not refer to `path` or `source`.
pub fn parse(gpa: Allocator, path: []const u8, source: []const u8) Allocator.Error!Note {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();

    const normalised = try text.normalise(arena, source);
    var body = text.trim(normalised);
    var fields: note.Frontmatter = .empty;
    var malformed = false;
    if (frontmatter.split(body)) |split| {
        if (frontmatter.parse(arena, split.yaml)) |parsed| {
            fields = parsed;
            body = split.body;
        } else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Malformed => {
                malformed = true;
                body = normalised;
            },
        }
    }

    const code_free = try spans.stripCode(arena, body);
    const found_links = try links.parse(arena, body, code_free);
    const link_targets = try links.noteTargets(arena, found_links);
    const found_tags = try tags.parse(arena, &fields, code_free.text);
    const found_headings = try headings.parse(arena, body);
    const note_title = try title(arena, &fields, path);
    const aliases = try parseAliases(arena, &fields);

    return .{
        // Taken last, so that it covers every allocation above.
        .arena = arena_state.state,
        .title = note_title,
        .frontmatter = fields,
        .frontmatter_malformed = malformed,
        .aliases = aliases,
        .tags = found_tags,
        .links = found_links,
        .link_targets = link_targets,
        .headings = found_headings,
        .body = body,
    };
}

/// The `title` field if it is text, or else the file name without extension.
/// A first heading is deliberately not considered.
fn title(arena: Allocator, fields: *const note.Frontmatter, path: []const u8) Allocator.Error![]const u8 {
    if (fields.get("title")) |value| {
        if (value == .string) {
            const trimmed = text.trim(value.string);
            if (trimmed.len > 0) return trimmed;
        }
    }
    const name = try text.normalise(arena, path);
    return text.trim(links.splitFileName(name).stem);
}

fn parseAliases(arena: Allocator, fields: *const note.Frontmatter) Allocator.Error![]const []const u8 {
    var aliases: std.ArrayList([]const u8) = .empty;
    const value = fields.get("aliases") orelse return aliases.items;
    const items: []const Value = if (value == .list) value.list else &.{value};
    for (items) |item| {
        switch (item) {
            .null, .list, .raw => continue,
            else => {},
        }
        var printed: std.ArrayList(u8) = .empty;
        try printed.print(arena, "{f}", .{item});
        const alias = text.trim(printed.items);
        if (alias.len > 0) try aliases.append(arena, alias);
    }
    return aliases.items;
}
