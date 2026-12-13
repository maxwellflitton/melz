//! Looking around and reading: `browse`, `get_note`, `get_notes`, `get_outline`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const codec = @import("../codec/root.zig");
const text = codec.text;
const errors = @import("errors.zig");
const paths = @import("paths.zig");
const times = @import("times.zig");
const Graph = @import("Graph.zig");
const Store = @import("Store.zig");
const Vault = @import("Vault.zig");
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;

const max_listing = 200;
const max_body_chars = 60_000;
const max_total_body_chars = 200_000;
const max_listed_anchors = 30;
const max_headings = 300;

/// Where a modified time came from. The storage backend is the only source.
pub const ModifiedSource = enum { mtime };

pub const BrowseArgs = struct {
    path: []const u8 = "",
    /// Clamped to 1..3.
    depth: i64 = 1,
};

pub const BrowseResult = struct {
    path: []const u8,
    dirs: []const DirectoryEntry,
    notes: []const NoteEntry,
    truncated: bool,
    hint: ?[]const u8,
};

pub const DirectoryEntry = struct {
    path: []const u8,
    note_count: usize,
    children: ?BrowseResult,
};

pub const NoteEntry = struct {
    path: []const u8,
    title: []const u8,
    modified: []const u8,
};

/// Lists the subdirectories and notes in a directory.
pub fn browse(io: Io, arena: Allocator, store: Store, args: BrowseArgs, diagnostic: *Diagnostic) Error!BrowseResult {
    const vault: Vault = try .load(io, arena, store.storage);
    const path = try directoryPath(arena, &vault, args.path, diagnostic);
    return listing(arena, &vault, path, std.math.clamp(args.depth, 1, 3));
}

fn listing(arena: Allocator, vault: *const Vault, path: []const u8, depth: i64) Allocator.Error!BrowseResult {
    const directory = vault.directories.get(path).?;
    var subdirectories: std.ArrayList([]const u8) = .empty;
    for (directory.subdirectories.items) |subdirectory| {
        if (vault.directories.get(subdirectory).?.note_count > 0) try subdirectories.append(arena, subdirectory);
    }
    const dirs_by_name = try sortedByName(arena, subdirectories.items);
    const notes_by_name = try notesByName(arena, vault, directory);

    const truncated = dirs_by_name.len + notes_by_name.len > max_listing;
    const dirs = try arena.alloc(DirectoryEntry, @min(dirs_by_name.len, max_listing));
    for (dirs, dirs_by_name[0..dirs.len]) |*entry, subdirectory| entry.* = .{
        .path = subdirectory,
        .note_count = vault.directories.get(subdirectory).?.note_count,
        .children = if (depth > 1) try listing(arena, vault, subdirectory, depth - 1) else null,
    };
    const notes = try arena.alloc(NoteEntry, @min(notes_by_name.len, max_listing - dirs.len));
    for (notes, notes_by_name[0..notes.len]) |*entry, index| {
        const note = &vault.notes[index];
        entry.* = .{ .path = note.path, .title = note.content.title, .modified = try printModified(arena, note) };
    }
    return .{
        .path = path,
        .dirs = dirs,
        .notes = notes,
        .truncated = truncated,
        .hint = if (truncated)
            std.fmt.comptimePrint("listing capped at {d} entries; browse a subdirectory to see the rest", .{max_listing})
        else
            null,
    };
}

pub const GetNoteArgs = struct {
    path: []const u8,
    /// Name of a heading. Null for the whole note.
    section: ?[]const u8 = null,
};

pub const NoteResult = struct {
    path: []const u8,
    title: []const u8,
    frontmatter: Metadata,
    tags: []const []const u8,
    links: []const ResolvedLink,
    backlink_count: usize,
    body: []const u8,
    modified: []const u8,
    modified_source: ModifiedSource = .mtime,
    section: ?[]const u8 = null,
    /// Characters in the whole body, when only a section of it was asked for.
    section_of: ?usize = null,
};

pub const ResolvedLink = struct {
    raw: []const u8,
    /// Null if the link is unresolved.
    resolved: ?[]const u8,
};

/// A note's frontmatter, serialised as a plain object.
pub const Metadata = struct {
    fields: codec.Frontmatter,

    pub fn jsonStringify(metadata: Metadata, json: *std.json.Stringify) std.json.Stringify.Error!void {
        try json.beginObject();
        for (metadata.fields.keys(), metadata.fields.values()) |name, value| {
            try json.objectField(name);
            try writeValue(json, value);
        }
        try json.endObject();
    }

    fn writeValue(json: *std.json.Stringify, value: codec.Value) std.json.Stringify.Error!void {
        switch (value) {
            .null => try json.write(null),
            .boolean => |b| try json.write(b),
            .integer => |i| try json.write(i),
            // Keeps the `.0` that tells 3.0 from 3. JSON has no infinities.
            .float => |f| if (std.math.isFinite(f)) try json.print("{f}", .{value}) else try json.write(null),
            .string, .timestamp, .raw => |s| try json.write(s),
            .list => |items| {
                try json.beginArray();
                for (items) |item| try writeValue(json, item);
                try json.endArray();
            },
        }
    }
};

/// Returns one note, or one section of it.
pub fn getNote(io: Io, arena: Allocator, store: Store, args: GetNoteArgs, diagnostic: *Diagnostic) Error!NoteResult {
    const vault: Vault = try .load(io, arena, store.storage);
    const index = try findNote(arena, &vault, args.path, diagnostic);
    const note = &vault.notes[index];
    const heading = if (args.section) |name| try findSection(arena, note, name, diagnostic) else null;

    const graph: Graph = try .build(arena, &vault);
    var result = try noteResult(arena, &vault, graph, index);
    if (heading) |found| {
        result.body = text.trimEnd(note.content.body[found.start..found.end]);
        result.section = found.anchor;
        result.section_of = text.countChars(note.content.body);
    }
    result.body = try truncate(arena, result.body);
    return result;
}

fn findSection(arena: Allocator, note: *const Vault.Note, name: []const u8, diagnostic: *Diagnostic) Error!codec.Heading {
    const headings = note.content.headings;
    if (headings.len == 0) return error.NoHeadings;
    const wanted = std.mem.trimStart(u8, text.trim(name), "#");
    if (codec.findHeading(headings, wanted)) |heading| return heading;

    var anchors: std.array_hash_map.String(void) = .empty;
    for (headings) |heading| try anchors.put(arena, heading.anchor, {});
    const listed = anchors.keys()[0..@min(anchors.count(), max_listed_anchors)];
    return diagnostic.fail(arena, error.SectionNotFound, "section \"{s}\" not found in {s}; headings: {s}{s}", .{
        name,
        note.path,
        try std.mem.join(arena, ", ", listed),
        if (listed.len < anchors.count()) ", …" else "",
    });
}

/// The note with its whole body.
fn noteResult(arena: Allocator, vault: *const Vault, graph: Graph, index: Vault.Index) Allocator.Error!NoteResult {
    const note = &vault.notes[index];
    const links = try arena.alloc(ResolvedLink, note.content.link_targets.len);
    for (links, note.content.link_targets) |*link, target| {
        const resolved = try vault.resolve(arena, target, index);
        link.* = .{ .raw = target, .resolved = if (resolved) |to| vault.notes[to].path else null };
    }
    return .{
        .path = note.path,
        .title = note.content.title,
        .frontmatter = .{ .fields = note.content.frontmatter },
        .tags = note.content.tags,
        .links = links,
        .backlink_count = graph.nodes[index].incoming.items.len,
        .body = note.content.body,
        .modified = try printModified(arena, note),
    };
}

/// Cuts a long body at a line break and says how much is missing.
fn truncate(arena: Allocator, body: []const u8) Allocator.Error![]const u8 {
    const limit = limit: {
        var chars: usize = 0;
        for (body, 0..) |byte, i| {
            if (byte & 0xC0 == 0x80) continue;
            if (chars == max_body_chars) break :limit i;
            chars += 1;
        }
        return body;
    };
    const newline = std.mem.findScalarLast(u8, body[0..limit], '\n') orelse 0;
    const cut = if (newline > 0) newline else limit;
    return std.fmt.allocPrint(arena, "{s}\n\n[truncated: {d} more chars]", .{ body[0..cut], text.countChars(body[cut..]) });
}

pub const GetNotesArgs = struct {
    path: []const u8,
    /// Clamped to 1..40.
    max_notes: i64 = 20,
    include_body: bool = true,
};

pub const NotesResult = struct {
    path: []const u8,
    count: usize,
    notes: []const Item,
    warning: ?[]const u8,

    /// Serialised as the note or the stub itself.
    pub const Item = union(enum) {
        note: NoteResult,
        stub: NoteStub,

        pub fn jsonStringify(item: Item, json: *std.json.Stringify) std.json.Stringify.Error!void {
            switch (item) {
                inline else => |value| try json.write(value),
            }
        }
    };
};

pub const NoteStub = struct {
    path: []const u8,
    title: []const u8,
    modified: []const u8,
    modified_source: ModifiedSource = .mtime,
};

/// Returns every note directly in a directory, or only their titles if there
/// are more than `max_notes`.
pub fn getNotes(io: Io, arena: Allocator, store: Store, args: GetNotesArgs, diagnostic: *Diagnostic) Error!NotesResult {
    const vault: Vault = try .load(io, arena, store.storage);
    const path = try directoryPath(arena, &vault, args.path, diagnostic);
    const indexes = try notesByName(arena, &vault, vault.directories.get(path).?);
    const items = try arena.alloc(NotesResult.Item, indexes.len);

    const max_notes: usize = @intCast(std.math.clamp(args.max_notes, 1, 40));
    if (indexes.len > max_notes) {
        for (items, indexes) |*item, index| {
            const note = &vault.notes[index];
            item.* = .{ .stub = .{
                .path = note.path,
                .title = note.content.title,
                .modified = try printModified(arena, note),
            } };
        }
        return .{ .path = path, .count = items.len, .notes = items, .warning = try std.fmt.allocPrint(
            arena,
            "directory has {d} notes (> max_notes={d}); returning titles only. " ++
                "Call get_note on the ones you need or raise max_notes (cap 40).",
            .{ items.len, max_notes },
        ) };
    }

    const graph: Graph = try .build(arena, &vault);
    for (items, indexes) |*item, index| {
        item.* = .{ .note = try noteResult(arena, &vault, graph, index) };
        item.note.body = if (args.include_body) try truncate(arena, item.note.body) else "";
    }
    return .{ .path = path, .count = items.len, .notes = items, .warning = try dropLargestBodies(arena, items) };
}

/// Empties the largest bodies until the rest fit. Returns a warning naming
/// them, or null if they all fitted.
fn dropLargestBodies(arena: Allocator, items: []NotesResult.Item) Allocator.Error!?[]const u8 {
    const Body = struct {
        note: *NoteResult,
        chars: usize,

        fn isLarger(_: void, a: @This(), b: @This()) bool {
            return a.chars > b.chars;
        }
    };
    const bodies = try arena.alloc(Body, items.len);
    var total: usize = 0;
    for (bodies, items) |*body, *item| {
        body.* = .{ .note = &item.note, .chars = text.countChars(item.note.body) };
        total += body.chars;
    }
    if (total <= max_total_body_chars) return null;

    std.mem.sort(Body, bodies, {}, Body.isLarger);
    var dropped: std.ArrayList([]const u8) = .empty;
    for (bodies) |body| {
        if (total <= max_total_body_chars) break;
        total -= body.chars;
        body.note.body = "";
        try dropped.append(arena, body.note.path);
    }
    return try std.fmt.allocPrint(
        arena,
        "total body size exceeded {d} chars; bodies omitted for {s}. Call get_note on those individually.",
        .{ max_total_body_chars, try std.mem.join(arena, ", ", dropped.items) },
    );
}

pub const OutlineArgs = struct { path: []const u8 };

pub const OutlineResult = struct {
    path: []const u8,
    title: []const u8,
    headings: []const OutlineHeading,
    truncated: bool,
    hint: ?[]const u8,
};

pub const OutlineHeading = struct {
    level: u3,
    text: []const u8,
    anchor: []const u8,
    slug: []const u8,
    /// Characters in the heading's section, subsections included.
    chars: usize,
};

/// Returns a note's headings without its body.
pub fn getOutline(io: Io, arena: Allocator, store: Store, args: OutlineArgs, diagnostic: *Diagnostic) Error!OutlineResult {
    const vault: Vault = try .load(io, arena, store.storage);
    const note = &vault.notes[try findNote(arena, &vault, args.path, diagnostic)];
    const all = note.content.headings;
    const headings = try arena.alloc(OutlineHeading, @min(all.len, max_headings));
    for (headings, all[0..headings.len]) |*out, heading| out.* = .{
        .level = heading.level,
        .text = heading.text,
        .anchor = heading.anchor,
        .slug = heading.slug,
        .chars = heading.chars,
    };
    const truncated = all.len > max_headings;
    return .{
        .path = note.path,
        .title = note.content.title,
        .headings = headings,
        .truncated = truncated,
        .hint = if (all.len == 0)
            try std.fmt.allocPrint(arena, "note has no headings; call get_note for the body ({d} chars)", .{text.countChars(note.content.body)})
        else if (truncated)
            std.fmt.comptimePrint("outline capped at {d} headings; call get_note for the rest", .{max_headings})
        else
            null,
    };
}

pub fn findNote(arena: Allocator, vault: *const Vault, raw: []const u8, diagnostic: *Diagnostic) Error!Vault.Index {
    return try vault.find(arena, raw) orelse
        diagnostic.fail(arena, error.NoteNotFound, "note not found: {s}", .{raw});
}

/// The normalised path of a directory that exists.
fn directoryPath(arena: Allocator, vault: *const Vault, raw: []const u8, diagnostic: *Diagnostic) Error![]const u8 {
    switch (try paths.normalise(arena, raw)) {
        .path => |path| if (vault.directories.contains(path)) return path,
        .refused => {},
    }
    return diagnostic.fail(arena, error.DirectoryNotFound, "directory not found: {s}", .{raw});
}

pub fn printModified(arena: Allocator, note: *const Vault.Note) Allocator.Error![]const u8 {
    return times.print(arena, times.fromNanos(note.modified));
}

/// The notes directly in a directory, by lower-cased file name.
fn notesByName(arena: Allocator, vault: *const Vault, directory: Vault.Directory) Allocator.Error![]const Vault.Index {
    const note_paths = try arena.alloc([]const u8, directory.notes.items.len);
    for (note_paths, directory.notes.items) |*path, index| path.* = vault.notes[index].path;
    const indexes = try arena.alloc(Vault.Index, note_paths.len);
    for (indexes, try sortedByName(arena, note_paths)) |*index, path| index.* = vault.by_path.get(path).?;
    return indexes;
}

/// Orders paths by lower-cased last segment, then by the path itself.
fn sortedByName(arena: Allocator, unsorted: []const []const u8) Allocator.Error![]const []const u8 {
    const Named = struct {
        name: []const u8,
        path: []const u8,

        fn isBefore(_: void, a: @This(), b: @This()) bool {
            return switch (std.mem.order(u8, a.name, b.name)) {
                .lt => true,
                .gt => false,
                .eq => std.mem.lessThan(u8, a.path, b.path),
            };
        }
    };
    const named = try arena.alloc(Named, unsorted.len);
    for (named, unsorted) |*out, path| out.* = .{ .name = try text.lower(arena, paths.name(path)), .path = path };
    std.mem.sort(Named, named, {}, Named.isBefore);
    const sorted = try arena.alloc([]const u8, unsorted.len);
    for (sorted, named) |*out, item| out.* = item.path;
    return sorted;
}
