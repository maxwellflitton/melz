//! Which note links to which.
const Graph = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Vault = @import("Vault.zig");
const Index = Vault.Index;

/// One per note, in the order of `Vault.notes`.
nodes: []const Node,

pub const Node = struct {
    /// Distinct notes linked to, itself perhaps included, in order of appearance.
    outgoing: std.ArrayList(Index) = .empty,
    /// Other notes linking here, in ascending order of path.
    incoming: std.ArrayList(Index) = .empty,
    /// Distinct link targets that match no note, in order of appearance.
    unresolved: std.ArrayList([]const u8) = .empty,
    ambiguous: std.ArrayList(Ambiguous) = .empty,
};

/// A link by a bare name or alias that several notes share.
pub const Ambiguous = struct {
    target: []const u8,
    /// In ascending order of path.
    candidates: []const Index,
};

/// Resolves every link in the vault. Nothing is freed on its own, so `arena`
/// should be one.
pub fn build(arena: Allocator, vault: *const Vault) Allocator.Error!Graph {
    const nodes = try arena.alloc(Node, vault.notes.len);
    @memset(nodes, .{});
    for (vault.notes, nodes, 0..) |note, *node, from| {
        for (note.content.link_targets) |target| {
            const candidates = try vault.candidates(arena, target);
            if (candidates.len > 1) {
                try node.ambiguous.append(arena, .{ .target = target, .candidates = candidates });
            }
            const to = try vault.resolve(arena, target, from) orelse {
                try node.unresolved.append(arena, target);
                continue;
            };
            if (std.mem.findScalar(Index, node.outgoing.items, to) != null) continue;
            try node.outgoing.append(arena, to);
            if (to != from) try nodes[to].incoming.append(arena, from);
        }
    }
    return .{ .nodes = nodes };
}

/// Whether no link joins the note to another, in either direction.
pub fn isOrphan(graph: Graph, index: Index) bool {
    const node = graph.nodes[index];
    if (node.incoming.items.len > 0) return false;
    for (node.outgoing.items) |to| if (to != index) return false;
    return true;
}
