//! Text primitives with the semantics of Python's `str`, which is what the
//! reference implementation is written against. Everything here expects valid
//! UTF-8; `normalise` is the way in for arbitrary bytes.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tables = @import("unicode_tables.zig");

/// Valid UTF-8 with `\n` line endings: ill-formed sequences become U+FFFD, and
/// `\r\n` and lone `\r` become `\n`.
pub fn normalise(gpa: Allocator, bytes: []const u8) Allocator.Error![]u8 {
    var utf8: std.ArrayList(u8) = .empty;
    defer utf8.deinit(gpa);
    if (std.unicode.utf8ValidateSlice(bytes)) {
        try utf8.appendSlice(gpa, bytes);
    } else {
        try utf8.print(gpa, "{f}", .{std.unicode.fmtUtf8(bytes)});
    }

    var kept: usize = 0;
    const items = utf8.items;
    for (items, 0..) |byte, i| {
        if (byte == '\r') {
            if (i + 1 < items.len and items[i + 1] == '\n') continue;
            items[kept] = '\n';
        } else {
            items[kept] = byte;
        }
        kept += 1;
    }
    utf8.shrinkRetainingCapacity(kept);
    return utf8.toOwnedSlice(gpa);
}

pub const Decoded = struct { codepoint: u21, len: u3 };

/// The codepoint starting at `index`.
pub fn decodeAt(text: []const u8, index: usize) Decoded {
    const len = std.unicode.utf8ByteSequenceLength(text[index]) catch return invalid;
    if (index + len > text.len) return invalid;
    const codepoint = std.unicode.utf8Decode(text[index..][0..len]) catch return invalid;
    return .{ .codepoint = codepoint, .len = len };
}

/// The codepoint ending just before `index`, which must not be 0.
pub fn decodeBefore(text: []const u8, index: usize) Decoded {
    var start = index - 1;
    while (start > 0 and index - start < 4 and text[start] & 0xC0 == 0x80) start -= 1;
    const decoded = decodeAt(text[0..index], start);
    return if (start + decoded.len == index) decoded else invalid;
}

const invalid: Decoded = .{ .codepoint = std.unicode.replacement_character, .len = 1 };

/// `str.isspace`, also what `\s` matches.
pub fn isSpace(codepoint: u21) bool {
    return switch (codepoint) {
        '\t'...'\r', 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A => true,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => true,
        else => false,
    };
}

/// What `\w` matches.
pub fn isWord(codepoint: u21) bool {
    return switch (codepoint) {
        '0'...'9', 'A'...'Z', 'a'...'z', '_' => true,
        0...'0' - 1, '9' + 1...'A' - 1, 'Z' + 1...'_' - 1, '_' + 1...'a' - 1, 'z' + 1...0x7F => false,
        else => inRanges(&tables.word, codepoint),
    };
}

/// `str.isdigit` for a whole string: false when empty.
pub fn isDigits(text: []const u8) bool {
    if (text.len == 0) return false;
    var i: usize = 0;
    while (i < text.len) {
        const c = decodeAt(text, i);
        i += c.len;
        if (c.codepoint < 0x80) {
            if (!std.ascii.isDigit(@intCast(c.codepoint))) return false;
        } else if (!inRanges(&tables.digit, c.codepoint)) return false;
    }
    return true;
}

fn inRanges(ranges: []const tables.Range, codepoint: u21) bool {
    const i = std.sort.partitionPoint(tables.Range, ranges, codepoint, struct {
        fn before(wanted: u21, range: tables.Range) bool {
            return range[1] < wanted;
        }
    }.before);
    return i < ranges.len and ranges[i][0] <= codepoint;
}

pub fn trimStart(text: []const u8) []const u8 {
    var i: usize = 0;
    while (i < text.len) {
        const c = decodeAt(text, i);
        if (!isSpace(c.codepoint)) break;
        i += c.len;
    }
    return text[i..];
}

pub fn trimEnd(text: []const u8) []const u8 {
    var end = text.len;
    while (end > 0) {
        const c = decodeBefore(text, end);
        if (!isSpace(c.codepoint)) break;
        end -= c.len;
    }
    return text[0..end];
}

/// `str.strip`.
pub fn trim(text: []const u8) []const u8 {
    return trimEnd(trimStart(text));
}

/// `" ".join(text.split())`: trimmed, with each run of whitespace made one space.
pub fn collapseSpace(gpa: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    var pending = false;
    while (i < text.len) {
        const c = decodeAt(text, i);
        defer i += c.len;
        if (isSpace(c.codepoint)) {
            pending = out.items.len > 0;
            continue;
        }
        if (pending) try out.append(gpa, ' ');
        pending = false;
        try out.appendSlice(gpa, text[i..][0..c.len]);
    }
    return out.toOwnedSlice(gpa);
}

/// Number of codepoints, the unit the reference measures text in.
pub fn countChars(text: []const u8) usize {
    var count: usize = 0;
    for (text) |byte| count += @intFromBool(byte & 0xC0 != 0x80);
    return count;
}

const Buffer = [4]u8;

fn encode(codepoint: u21, buffer: *Buffer) []const u8 {
    const len = std.unicode.utf8Encode(codepoint, buffer) catch unreachable; // only from tables or decoded text
    return buffer[0..len];
}

fn convert(
    codepoint: u21,
    mappings: []const tables.Mapping,
    expansions: []const tables.Expansion,
    buffer: *Buffer,
) []const u8 {
    if (codepoint < 0x80) return encode(std.ascii.toLower(@intCast(codepoint)), buffer);

    const m = std.sort.partitionPoint(tables.Mapping, mappings, codepoint, struct {
        fn before(wanted: u21, mapping: tables.Mapping) bool {
            return mapping.last < wanted;
        }
    }.before);
    if (m < mappings.len and mappings[m].first <= codepoint and
        (codepoint - mappings[m].first) % mappings[m].step == 0)
    {
        return encode(@intCast(@as(i32, codepoint) + mappings[m].delta), buffer);
    }

    const e = std.sort.partitionPoint(tables.Expansion, expansions, codepoint, struct {
        fn before(wanted: u21, expansion: tables.Expansion) bool {
            return expansion.from < wanted;
        }
    }.before);
    if (e < expansions.len and expansions[e].from == codepoint) return expansions[e].to;
    return encode(codepoint, buffer);
}

/// `str.lower`.
pub fn lower(gpa: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, text.len);
    var buffer: Buffer = undefined;
    var i: usize = 0;
    while (i < text.len) {
        const c = decodeAt(text, i);
        const capital_sigma = 0x3A3;
        if (c.codepoint == capital_sigma and endsWord(text, i, i + c.len)) {
            try out.appendSlice(gpa, "ς");
        } else {
            try out.appendSlice(gpa, convert(c.codepoint, &tables.lower, &tables.lower_expansions, &buffer));
        }
        i += c.len;
    }
    return out.toOwnedSlice(gpa);
}

/// Whether text[start..end] is the last letter of a word of several letters.
fn endsWord(text: []const u8, start: usize, end: usize) bool {
    if (start == 0 or !isLetter(decodeBefore(text, start).codepoint)) return false;
    return end == text.len or !isLetter(decodeAt(text, end).codepoint);
}

/// Near enough to Unicode's "cased letter" for telling where a word ends.
fn isLetter(codepoint: u21) bool {
    if (codepoint < 0x80) return std.ascii.isAlphabetic(@intCast(codepoint));
    return isWord(codepoint) and !inRanges(&tables.digit, codepoint);
}

const FoldIterator = struct {
    text: []const u8,
    buffer: Buffer = undefined,
    pending: []const u8 = "",

    fn next(it: *FoldIterator) ?u8 {
        if (it.pending.len == 0) {
            if (it.text.len == 0) return null;
            const c = decodeAt(it.text, 0);
            it.text = it.text[c.len..];
            it.pending = convert(c.codepoint, &tables.fold, &tables.fold_expansions, &it.buffer);
        }
        defer it.pending = it.pending[1..];
        return it.pending[0];
    }
};

/// `a.casefold() == b.casefold()`.
pub fn eqlFold(a: []const u8, b: []const u8) bool {
    var left: FoldIterator = .{ .text = a };
    var right: FoldIterator = .{ .text = b };
    while (left.next()) |byte| {
        if (right.next() != byte) return false;
    }
    return right.next() == null;
}

/// `str.splitlines(keepends=True)`, which breaks on more than `\n`.
pub const LineIterator = struct {
    text: []const u8,
    index: usize = 0,

    pub const Line = struct {
        start: usize,
        /// Without its trailing `\n`, `\r` or `\r\n`.
        text: []const u8,
    };

    pub fn next(it: *LineIterator) ?Line {
        const start = it.index;
        if (start >= it.text.len) return null;
        while (it.index < it.text.len) {
            const c = decodeAt(it.text, it.index);
            it.index += c.len;
            switch (c.codepoint) {
                '\r' => {
                    if (it.index < it.text.len and it.text[it.index] == '\n') it.index += 1;
                    break;
                },
                '\n', 0x0B, 0x0C, 0x1C...0x1E, 0x85, 0x2028, 0x2029 => break,
                else => {},
            }
        }
        const line = it.text[start..it.index];
        return .{ .start = start, .text = std.mem.trimEnd(u8, line, "\r\n") };
    }
};

const testing = std.testing;

fn expectText(expected: []const u8, actual: Allocator.Error![]u8) !void {
    const text = try actual;
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

test "normalise fixes line endings and ill-formed bytes" {
    const gpa = testing.allocator;
    try expectText("a\nb\nc\n\nd", normalise(gpa, "a\r\nb\rc\r\r\nd"));
    try expectText("a\u{FFFD}b\u{FFFD}", normalise(gpa, "a\xFFb\xE2\x82"));
    try expectText("", normalise(gpa, ""));
}

test "trim and collapse use Unicode whitespace" {
    try testing.expectEqualStrings("é x", trim("\u{A0}\n é x\u{3000}\t"));
    try testing.expectEqualStrings("", trim(" \n\u{2003}"));
    try expectText("a b c", collapseSpace(testing.allocator, "  a\u{A0} b\n\nc "));
}

test "lower and fold follow Python" {
    const gpa = testing.allocator;
    try expectText("déjà ñ жук i̇", lower(gpa, "DÉJÀ Ñ ЖУК İ"));
    try expectText("οδος σ", lower(gpa, "ΟΔΟΣ Σ"));
    try testing.expect(eqlFold("Straße", "STRASSE"));
    try testing.expect(eqlFold("ΟΔΟΣ", "οδος"));
    try testing.expect(!eqlFold("Déjà", "deja"));
    try testing.expect(!eqlFold("ab", "a"));
    try testing.expect(!eqlFold("a", "ab"));
}

test "character classes" {
    try testing.expect(isWord('é') and isWord('語') and isWord('_') and !isWord('-') and !isWord('—'));
    try testing.expect(isDigits("2024") and isDigits("²") and !isDigits("") and !isDigits("1a"));
    try testing.expectEqual(4, countChars("déjà"));
}
