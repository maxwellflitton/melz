//! `recent_changes`: notes by when they last changed.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const errors = @import("errors.zig");
const navigate = @import("navigate.zig");
const paths = @import("paths.zig");
const times = @import("times.zig");
const Store = @import("Store.zig");
const Vault = @import("Vault.zig");
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;

pub const RecentChangesArgs = struct {
    /// Lower bound, inclusive: a date, a date and time, or a span such as `7d`.
    since: ?[]const u8 = null,
    path: []const u8 = "",
    /// Clamped to 1..200.
    limit: i64 = 50,
    /// What a span in `since` counts back from, in nanoseconds since the Unix
    /// epoch. Null for the clock of `io`. Not part of the tool's arguments.
    now: ?i64 = null,
};

pub const RecentChangesResult = struct {
    /// The resolved bound.
    since: ?[]const u8,
    path: []const u8,
    /// All of them, even when `results` is cut.
    total: usize,
    results: []const Change,
    truncated: bool,
    hint: ?[]const u8,
};

pub const Change = struct {
    path: []const u8,
    title: []const u8,
    modified: []const u8,
    source: navigate.ModifiedSource = .mtime,
};

/// Lists notes, newest first.
pub fn recentChanges(io: Io, arena: Allocator, store: Store, args: RecentChangesArgs, diagnostic: *Diagnostic) Error!RecentChangesResult {
    const since: ?times.Micros = if (args.since) |raw| since: {
        const now: i96 = args.now orelse Io.Timestamp.now(io, .real).nanoseconds;
        break :since times.parseSince(raw, times.fromNanos(now)) orelse
            return diagnostic.fail(arena, error.InvalidSince, "invalid since: {f}; use " ++
                "an ISO 8601 date (2026-09-20, midnight UTC), an ISO 8601 datetime " ++
                "(2026-09-20T09:00:00Z or 2026-09-20T09:00:00+02:00), or a relative span " ++
                "(24h, 7d, 2w)", .{paths.quoted(raw)});
    } else null;
    const vault: Vault = try .load(io, arena, store.storage);
    const scope = try vault.scopeOf(arena, args.path, diagnostic);

    var matched: std.ArrayList(*const Vault.Note) = .empty;
    for (vault.notes, 0..) |*note, index| {
        if (!scope.contains(&vault, index)) continue;
        if (since) |bound| if (times.fromNanos(note.modified) < bound) continue;
        try matched.append(arena, note);
    }
    // The sort is stable, so notes with equal times stay in order of path.
    std.mem.sort(*const Vault.Note, matched.items, {}, isNewer);

    const limit: usize = @intCast(std.math.clamp(args.limit, 1, 200));
    const results = try arena.alloc(Change, @min(matched.items.len, limit));
    for (results, matched.items[0..results.len]) |*result, note| result.* = .{
        .path = note.path,
        .title = note.content.title,
        .modified = try navigate.printModified(arena, note),
    };
    const truncated = matched.items.len > limit;
    return .{
        .since = if (since) |bound| try times.print(arena, bound) else null,
        .path = args.path,
        .total = matched.items.len,
        .results = results,
        .truncated = truncated,
        .hint = if (truncated) "raise limit or narrow path/since" else null,
    };
}

fn isNewer(_: void, a: *const Vault.Note, b: *const Vault.Note) bool {
    return a.modified > b.modified;
}
