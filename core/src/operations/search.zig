//! Finding notes: `search` by text and `search_meta` by tag or frontmatter.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const codec = @import("../codec/root.zig");
const text = codec.text;
const errors = @import("errors.zig");
const Store = @import("Store.zig");
const Vault = @import("Vault.zig");
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;

const title_score = 100;
const tag_score = 30;
const max_body_score = 20;
const snippet_chars = 200;
const max_snippets = 3;

pub const SearchArgs = struct {
    query: []const u8,
    path: []const u8 = "",
    /// Clamped to 1..50.
    limit: i64 = 20,
};

pub const SearchResult = struct {
    query: []const u8,
    path: []const u8,
    total_matches: usize,
    results: []const Hit,

    pub const Hit = struct {
        path: []const u8,
        title: []const u8,
        score: usize,
        snippets: []const []const u8,
    };
};

/// Finds the notes that contain every term of the query, best match first.
pub fn search(io: Io, arena: Allocator, store: Store, args: SearchArgs, diagnostic: *Diagnostic) Error!SearchResult {
    const terms = try splitTerms(arena, args.query);
    if (terms.len == 0) return error.EmptyQuery;
    const vault: Vault = try .load(io, arena, store.storage);
    const scope = try vault.scopeOf(arena, args.path, diagnostic);

    const Scored = struct {
        note: *const Vault.Note,
        score: usize,

        fn isBetter(_: void, a: @This(), b: @This()) bool {
            return a.score > b.score;
        }
    };
    var matched: std.ArrayList(Scored) = .empty;
    for (vault.notes, 0..) |*note, index| {
        if (!scope.contains(&vault, index)) continue;
        const points = try score(arena, &note.content, terms) orelse continue;
        try matched.append(arena, .{ .note = note, .score = points });
    }
    // The sort is stable, so notes with equal scores stay in order of path.
    std.mem.sort(Scored, matched.items, {}, Scored.isBetter);

    const limit: usize = @intCast(std.math.clamp(args.limit, 1, 50));
    const results = try arena.alloc(SearchResult.Hit, @min(matched.items.len, limit));
    for (results, matched.items[0..results.len]) |*result, hit| result.* = .{
        .path = hit.note.path,
        .title = hit.note.content.title,
        .score = hit.score,
        .snippets = try snippets(arena, try text.collapseSpace(arena, hit.note.content.body), terms),
    };
    return .{ .query = args.query, .path = args.path, .total_matches = matched.items.len, .results = results };
}

/// The distinct lower-cased words of a query.
fn splitTerms(arena: Allocator, query: []const u8) Allocator.Error![]const []const u8 {
    var terms: std.array_hash_map.String(void) = .empty;
    var words = std.mem.tokenizeScalar(u8, try text.collapseSpace(arena, try text.lower(arena, query)), ' ');
    while (words.next()) |word| try terms.put(arena, word, {});
    return terms.keys();
}

/// Null if a term appears nowhere in the note.
fn score(arena: Allocator, note: *const codec.Note, terms: []const []const u8) Allocator.Error!?usize {
    const title = try text.lower(arena, note.title);
    const body = try text.lower(arena, note.body);
    var total: usize = 0;
    for (terms) |term| {
        const in_title = std.mem.find(u8, title, term) != null;
        const in_tag = for (note.tags) |tag| {
            if (std.mem.find(u8, tag, term) != null) break true;
        } else false;
        const in_body = std.mem.count(u8, body, term);
        if (!in_title and !in_tag and in_body == 0) return null;
        if (in_title) total += title_score;
        if (in_tag) total += tag_score;
        total += @min(in_body, max_body_score);
    }
    return total;
}

/// A range of bytes.
const Span = struct { start: usize, end: usize };

/// Windows around the first hits: each term's first, then each term's second,
/// and so on, leaving out any that would overlap.
fn snippets(arena: Allocator, body: []const u8, terms: []const []const u8) Allocator.Error![]const []const u8 {
    const searches = try arena.alloc(MatchIterator, terms.len);
    for (searches, terms) |*it, term| it.* = .{ .text = body, .term = term };

    var chosen: [max_snippets]Span = undefined;
    var count: usize = 0;
    var found_any = true;
    while (found_any and count < max_snippets) {
        found_any = false;
        for (searches) |*it| {
            const hit = it.next() orelse continue;
            found_any = true;
            const span = window(body, hit);
            const overlaps = for (chosen[0..count]) |other| {
                if (span.end > other.start and span.start < other.end) break true;
            } else false;
            if (overlaps) continue;
            chosen[count] = span;
            count += 1;
            if (count == max_snippets) break;
        }
    }

    const out = try arena.alloc([]const u8, count);
    for (out, chosen[0..count]) |*snippet, span| snippet.* = try std.mem.concat(arena, u8, &.{
        if (span.start > 0) "…" else "",
        body[span.start..span.end],
        if (span.end < body.len) "…" else "",
    });
    return out;
}

/// Finds a lower-cased term in text of any case, without overlaps. Works on the
/// original text because lower-casing can change its length.
const MatchIterator = struct {
    text: []const u8,
    term: []const u8,
    index: usize = 0,

    fn next(it: *MatchIterator) ?Span {
        while (it.index < it.text.len) {
            const start = it.index;
            if (matchEnd(it.text, start, it.term)) |end| {
                it.index = end;
                return .{ .start = start, .end = end };
            }
            it.index += text.decodeAt(it.text, start).len;
        }
        return null;
    }

    fn matchEnd(haystack: []const u8, start: usize, term: []const u8) ?usize {
        var at = start;
        var i: usize = 0;
        while (i < term.len) {
            if (at == haystack.len) return null;
            const have = text.decodeAt(haystack, at);
            const want = text.decodeAt(term, i);
            if (have.codepoint != want.codepoint and
                !text.eqlFold(haystack[at..][0..have.len], term[i..][0..want.len])) return null;
            at += have.len;
            i += want.len;
        }
        return at;
    }
};

/// About `snippet_chars` characters around a hit, cut between words.
fn window(body: []const u8, hit: Span) Span {
    const padding = (snippet_chars -| text.countChars(body[hit.start..hit.end])) / 2;
    var start = stepBack(body, hit.start, padding);
    var end = stepForward(body, hit.end, padding);
    // What one side cannot use goes to the other.
    if (start == 0) end = @max(end, stepForward(body, 0, snippet_chars));
    if (end == body.len) start = @min(start, stepBack(body, body.len, snippet_chars));
    if (start > 0) {
        if (std.mem.findScalar(u8, body[start..hit.start], ' ')) |space| start += space + 1;
    }
    if (end < body.len) {
        if (std.mem.findScalarLast(u8, body[hit.end..end], ' ')) |space| end = hit.end + space;
    }
    return .{ .start = start, .end = end };
}

/// The offset `chars` characters after `from`, or the end.
fn stepForward(body: []const u8, from: usize, chars: usize) usize {
    var at = from;
    for (0..chars) |_| {
        if (at == body.len) break;
        at += text.decodeAt(body, at).len;
    }
    return at;
}

/// The offset `chars` characters before `from`, or the start.
fn stepBack(body: []const u8, from: usize, chars: usize) usize {
    var at = from;
    for (0..chars) |_| {
        if (at == 0) break;
        at -= text.decodeBefore(body, at).len;
    }
    return at;
}

pub const SearchMetaArgs = struct {
    /// Give this or `field`, not both.
    tag: ?[]const u8 = null,
    field: ?[]const u8 = null,
    /// Needs `field`. Null to accept any value.
    value: ?[]const u8 = null,
    path: []const u8 = "",
    /// Clamped to 1..100.
    limit: i64 = 50,
};

pub const SearchMetaResult = struct {
    total_matches: usize,
    results: []const Hit,

    pub const Hit = struct {
        path: []const u8,
        title: []const u8,
        tags: []const []const u8,
    };
};

const usage = "give exactly one of `tag` (e.g. tag='math') or `field` (optionally with `value`, " ++
    "e.g. field='status', value='learning')";

/// Finds notes by tag, nested tags included, or by frontmatter field.
pub fn searchMeta(io: Io, arena: Allocator, store: Store, args: SearchMetaArgs, diagnostic: *Diagnostic) Error!SearchMetaResult {
    if ((args.tag == null) == (args.field == null) or (args.value != null and args.field == null)) {
        return diagnostic.fail(arena, error.InvalidArguments, "invalid arguments: {s}", .{usage});
    }
    const vault: Vault = try .load(io, arena, store.storage);
    const scope = try vault.scopeOf(arena, args.path, diagnostic);
    const wanted: Wanted = if (args.tag) |tag| .{
        .tag = try text.lower(arena, std.mem.trimStart(u8, text.trim(tag), "#")),
    } else .{ .field = .{
        .name = try text.lower(arena, args.field.?),
        .value = if (args.value) |value| try text.lower(arena, value) else null,
    } };
    if (wanted == .tag and wanted.tag.len == 0) {
        return diagnostic.fail(arena, error.EmptyTag, "empty tag: {s}", .{usage});
    }

    const Titled = struct {
        note: *const Vault.Note,
        title: []const u8,

        fn isBefore(_: void, a: @This(), b: @This()) bool {
            return std.mem.lessThan(u8, a.title, b.title);
        }
    };
    var matched: std.ArrayList(Titled) = .empty;
    for (vault.notes, 0..) |*note, index| {
        if (!scope.contains(&vault, index) or !try wanted.matches(arena, &note.content)) continue;
        try matched.append(arena, .{ .note = note, .title = try text.lower(arena, note.content.title) });
    }
    // The sort is stable, so notes with equal titles stay in order of path.
    std.mem.sort(Titled, matched.items, {}, Titled.isBefore);

    const limit: usize = @intCast(std.math.clamp(args.limit, 1, 100));
    const results = try arena.alloc(SearchMetaResult.Hit, @min(matched.items.len, limit));
    for (results, matched.items[0..results.len]) |*result, hit| result.* = .{
        .path = hit.note.path,
        .title = hit.note.content.title,
        .tags = hit.note.content.tags,
    };
    return .{ .total_matches = matched.items.len, .results = results };
}

/// All in lower case.
const Wanted = union(enum) {
    tag: []const u8,
    field: struct { name: []const u8, value: ?[]const u8 },

    fn matches(wanted: Wanted, arena: Allocator, note: *const codec.Note) Allocator.Error!bool {
        switch (wanted) {
            .tag => |tag| for (note.tags) |candidate| {
                const rest = std.mem.cutPrefix(u8, candidate, tag) orelse continue;
                if (rest.len == 0 or rest[0] == '/') return true;
            },
            .field => |field| for (note.frontmatter.keys(), note.frontmatter.values()) |name, *value| {
                if (!std.mem.eql(u8, try text.lower(arena, name), field.name)) continue;
                const wanted_value = field.value orelse return true;
                const items = if (value.* == .list) value.list else value[0..1];
                for (items) |item| {
                    const printed = try std.fmt.allocPrint(arena, "{f}", .{item});
                    if (std.mem.eql(u8, try text.lower(arena, printed), wanted_value)) return true;
                }
            },
        }
        return false;
    }
};
