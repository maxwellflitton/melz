//! The link graph: `backlinks` and `link_report`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const errors = @import("errors.zig");
const navigate = @import("navigate.zig");
const Graph = @import("Graph.zig");
const Store = @import("Store.zig");
const Vault = @import("Vault.zig");
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;

const max_backlinks = 200;

pub const BacklinksArgs = struct { path: []const u8 };

pub const BacklinksResult = struct {
    path: []const u8,
    /// All of them, even when `results` is cut.
    count: usize,
    results: []const NoteReference,
    truncated: bool,
};

pub const NoteReference = struct {
    path: []const u8,
    title: []const u8,
};

/// Lists the other notes that link to a note.
pub fn backlinks(io: Io, arena: Allocator, store: Store, args: BacklinksArgs, diagnostic: *Diagnostic) Error!BacklinksResult {
    const vault: Vault = try .load(io, arena, store.storage);
    const index = try navigate.findNote(arena, &vault, args.path, diagnostic);
    const graph: Graph = try .build(arena, &vault);
    const incoming = graph.nodes[index].incoming.items;
    const results = try arena.alloc(NoteReference, @min(incoming.len, max_backlinks));
    for (results, incoming[0..results.len]) |*result, from| result.* = reference(&vault, from);
    return .{
        .path = vault.notes[index].path,
        .count = incoming.len,
        .results = results,
        .truncated = incoming.len > results.len,
    };
}

fn reference(vault: *const Vault, index: Vault.Index) NoteReference {
    return .{ .path = vault.notes[index].path, .title = vault.notes[index].content.title };
}

pub const LinkReportArgs = struct {
    path: []const u8 = "",
    /// For each list. Clamped to 1..500.
    limit: i64 = 100,
};

pub const LinkReportResult = struct {
    path: []const u8,
    notes_checked: usize,
    unresolved: []const UnresolvedLink,
    orphans: []const NoteReference,
    ambiguous: []const AmbiguousLink,
    counts: Counts,
    truncated: bool,
    hint: ?[]const u8,

    /// All of them, even when the lists are cut.
    pub const Counts = struct { unresolved: usize, orphans: usize, ambiguous: usize };
};

pub const UnresolvedLink = struct {
    in_note: []const u8,
    title: []const u8,
    link: []const u8,
};

pub const AmbiguousLink = struct {
    in_note: []const u8,
    link: []const u8,
    candidates: []const []const u8,
};

/// Reports the links in a scope that match no note or several, and the notes
/// in it that no link joins to any other in the whole vault.
pub fn linkReport(io: Io, arena: Allocator, store: Store, args: LinkReportArgs, diagnostic: *Diagnostic) Error!LinkReportResult {
    const vault: Vault = try .load(io, arena, store.storage);
    const scope = try vault.scopeOf(arena, args.path, diagnostic);
    const graph: Graph = try .build(arena, &vault);

    var notes_checked: usize = 0;
    var unresolved: std.ArrayList(UnresolvedLink) = .empty;
    var orphans: std.ArrayList(NoteReference) = .empty;
    var ambiguous: std.ArrayList(AmbiguousLink) = .empty;
    for (vault.notes, graph.nodes, 0..) |*note, node, index| {
        if (!scope.contains(&vault, index)) continue;
        notes_checked += 1;
        if (graph.isOrphan(index)) try orphans.append(arena, reference(&vault, index));

        std.mem.sort([]const u8, node.unresolved.items, {}, isBefore);
        for (node.unresolved.items) |target| {
            try unresolved.append(arena, .{ .in_note = note.path, .title = note.content.title, .link = target });
        }
        std.mem.sort(Graph.Ambiguous, node.ambiguous.items, {}, isTargetBefore);
        for (node.ambiguous.items) |link| {
            const candidates = try arena.alloc([]const u8, link.candidates.len);
            for (candidates, link.candidates) |*path, candidate| path.* = vault.notes[candidate].path;
            try ambiguous.append(arena, .{ .in_note = note.path, .link = link.target, .candidates = candidates });
        }
    }

    const limit: usize = @intCast(std.math.clamp(args.limit, 1, 500));
    const truncated = @max(unresolved.items.len, orphans.items.len, ambiguous.items.len) > limit;
    return .{
        .path = args.path,
        .notes_checked = notes_checked,
        .unresolved = unresolved.items[0..@min(limit, unresolved.items.len)],
        .orphans = orphans.items[0..@min(limit, orphans.items.len)],
        .ambiguous = ambiguous.items[0..@min(limit, ambiguous.items.len)],
        .counts = .{
            .unresolved = unresolved.items.len,
            .orphans = orphans.items.len,
            .ambiguous = ambiguous.items.len,
        },
        .truncated = truncated,
        .hint = if (truncated) "narrow path or raise limit" else null,
    };
}

fn isBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn isTargetBefore(_: void, a: Graph.Ambiguous, b: Graph.Ambiguous) bool {
    return std.mem.lessThan(u8, a.target, b.target);
}
