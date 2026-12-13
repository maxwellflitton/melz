//! YAML frontmatter: finding it, and reading the subset of YAML that notes use.
//!
//! The subset is a block or inline map at the top, with scalars (plain, quoted,
//! `|` and `>`) and lists of them. Scalars get the types PyYAML gives them.
//! Valid YAML beyond that becomes `Value.raw`. Invalid YAML is
//! `error.Malformed`, and the caller then treats the note as having none.
const std = @import("std");
const Allocator = std.mem.Allocator;
const note = @import("note.zig");
const text = @import("text.zig");
const Frontmatter = note.Frontmatter;
const Value = note.Value;

pub const Error = error{Malformed} || Allocator.Error;

pub const Split = struct { yaml: []const u8, body: []const u8 };

/// Separates frontmatter from body. Null if the text does not start with a
/// `---` line or no later line closes it. Expects trimmed text.
pub fn split(source: []const u8) ?Split {
    const open_end = fenceEnd(source, 0) orelse return null;
    var line = open_end;
    while (std.mem.findScalarPos(u8, source, line, '\n')) |newline| {
        line = newline + 1;
        if (fenceEnd(source, line)) |close_end| {
            return .{ .yaml = source[open_end..line], .body = text.trim(source[close_end..]) };
        }
    }
    return null;
}

/// Where the fence starting at `start` ends, if there is one: three or more
/// dashes and then nothing but whitespace on the line.
fn fenceEnd(source: []const u8, start: usize) ?usize {
    var i = start;
    while (i < source.len and source[i] == '-') i += 1;
    if (i - start < 3) return null;
    while (i < source.len and source[i] != '\n') {
        const c = text.decodeAt(source, i);
        if (!text.isSpace(c.codepoint)) return null;
        i += c.len;
    }
    return i;
}

/// Reads frontmatter. The result borrows from `yaml` and `arena`. YAML that is
/// valid but not a map gives an empty result.
pub fn parse(arena: Allocator, yaml: []const u8) Error!Frontmatter {
    if (!isPrintable(yaml)) return error.Malformed;
    var fields: Frontmatter = .empty;
    var parser: Parser = .{ .arena = arena, .src = yaml };
    try parser.skipToToken(.block);
    if (parser.pos == yaml.len) return fields;
    _ = try parser.parseNode(-1, .fresh, &fields);
    if (parser.pos != yaml.len) return error.Malformed;
    return fields;
}

/// YAML does not allow control characters, even in quotes.
fn isPrintable(yaml: []const u8) bool {
    var i: usize = 0;
    while (i < yaml.len) {
        const c = text.decodeAt(yaml, i);
        switch (c.codepoint) {
            '\t', '\n', 0x85 => {},
            0...0x08, 0x0B...0x1F, 0x7F...0x84, 0x86...0x9F, 0xFEFF, 0xFFFE, 0xFFFF => return false,
            else => {},
        }
        i += c.len;
    }
    return true;
}

const Parser = struct {
    arena: Allocator,
    src: []const u8,
    pos: usize = 0,
    line_start: usize = 0,
    /// End of the last thing read that was not whitespace or a comment.
    content_end: usize = 0,
    depth: usize = 0,
    anchors: std.ArrayList([]const u8) = .empty,

    /// Stack guard. Nobody nests metadata this deep on purpose.
    const max_depth = 64;
    /// YAML's own limit on how far a key may be from its colon.
    const max_key_len = 1024;

    const Context = enum { block, flow };
    /// Whether a block list or map may start here: `fresh` at the start of a
    /// line or after `- `, `value` after `key: `.
    const Place = enum { fresh, value };

    fn byteAt(p: *const Parser, index: usize) ?u8 {
        return if (index < p.src.len) p.src[index] else null;
    }

    fn peek(p: *const Parser) ?u8 {
        return p.byteAt(p.pos);
    }

    fn isBlankAt(p: *const Parser, index: usize) bool {
        return switch (p.byteAt(index) orelse return true) {
            ' ', '\t', '\n' => true,
            else => false,
        };
    }

    fn column(p: *const Parser) isize {
        return @intCast(p.pos - p.line_start);
    }

    /// An indicator such as `- ` or `: `, which needs whitespace after it.
    fn atIndicator(p: *const Parser, indicator: u8) bool {
        return p.peek() == indicator and p.isBlankAt(p.pos + 1);
    }

    fn newline(p: *Parser) void {
        p.pos += 1;
        p.line_start = p.pos;
    }

    fn skipBlanks(p: *Parser) void {
        while (p.peek()) |c| : (p.pos += 1) {
            if (c != ' ' and c != '\t') return;
        }
    }

    /// Skips whitespace, line breaks and comments. Tabs may separate things but
    /// not indent them.
    fn skipToToken(p: *Parser, context: Context) Error!void {
        while (p.peek()) |c| switch (c) {
            ' ' => p.pos += 1,
            '\t' => {
                const indent = p.src[p.line_start..p.pos];
                if (context == .block and std.mem.findNone(u8, indent, " ") == null) return error.Malformed;
                p.pos += 1;
            },
            '\n' => p.newline(),
            '#' => p.pos = std.mem.findScalarPos(u8, p.src, p.pos, '\n') orelse p.src.len,
            else => {
                if (context == .block and p.atDocumentMarker()) return error.Malformed;
                return;
            },
        };
    }

    /// `---` or `...` at the start of a line would begin a second document.
    fn atDocumentMarker(p: *const Parser) bool {
        if (p.pos != p.line_start or !p.isBlankAt(p.pos + 3)) return false;
        const rest = p.src[p.pos..];
        return std.mem.startsWith(u8, rest, "---") or std.mem.startsWith(u8, rest, "...");
    }

    /// After a value in block context: moves to the next token, which may not
    /// be on the line the value ended on.
    fn finishLine(p: *Parser) Error!void {
        if (p.content_end > p.line_start) {
            p.skipBlanks();
            switch (p.peek() orelse '\n') {
                '\n', '#' => {},
                else => return error.Malformed,
            }
        }
        try p.skipToToken(.block);
    }

    /// Reads a block node and moves to the token after it. `parent` is the
    /// indentation of the enclosing list or map. Fields of a map go to `fields`
    /// when it is given.
    fn parseNode(p: *Parser, parent: isize, place: Place, fields: ?*Frontmatter) Error!Value {
        if (p.depth == max_depth) return error.Malformed;
        p.depth += 1;
        defer p.depth -= 1;

        const start = p.pos;
        if (p.atIndicator('-')) {
            return if (place == .fresh) p.parseBlockList() else error.Malformed;
        }
        if (p.atIndicator('?') or p.atIndicator(':')) return error.Malformed;

        const value: Value = switch (p.src[start]) {
            '[', '{' => try p.parseFlowNode(fields),
            '"', '\'' => quoted: {
                const line = p.line_start;
                const string = try p.parseQuoted();
                p.skipBlanks();
                if (p.line_start == line and p.atIndicator(':')) return p.parseKeyed(start, place, fields);
                break :quoted .{ .string = string };
            },
            '|', '>' => return p.parseBlockScalar(parent),
            '&', '*', '!' => {
                if (!try p.skipProperty()) {
                    _ = try p.parseEntry(parent, .value);
                } else try p.finishLine();
                return .{ .raw = p.src[start..p.content_end] };
            },
            '%', '@', '`', ',', ']', '}' => return error.Malformed,
            else => plain: {
                _ = p.scanPlain(.block);
                if (p.peek() == ':') return p.parseKeyed(start, place, fields);
                p.pos = start;
                break :plain try resolve(p.arena, try p.parsePlain(.block, parent));
            },
        };
        try p.finishLine();
        return value;
    }

    /// `start` turned out to be the first key of a block map.
    fn parseKeyed(p: *Parser, start: usize, place: Place, fields: ?*Frontmatter) Error!Value {
        if (place != .fresh) return error.Malformed;
        p.pos = start;
        return p.parseBlockMap(fields);
    }

    fn parseBlockList(p: *Parser) Error!Value {
        const indent = p.column();
        var items: std.ArrayList(Value) = .empty;
        while (p.pos < p.src.len and p.column() == indent and p.atIndicator('-')) {
            p.pos += 1;
            p.content_end = p.pos;
            try items.append(p.arena, try p.parseEntry(indent, .fresh));
        }
        return .{ .list = items.items };
    }

    fn parseBlockMap(p: *Parser, fields: ?*Frontmatter) Error!Value {
        const start = p.pos;
        const indent = p.column();
        while (p.pos < p.src.len and p.column() == indent) {
            const key = try p.parseKey();
            const value = try p.parseMapValue(indent);
            if (fields) |map| try map.put(p.arena, key, value);
        }
        if (p.pos < p.src.len and p.column() > indent) return error.Malformed;
        return .{ .raw = p.src[start..p.content_end] };
    }

    /// Reads a key and its colon. Keys are always text, whatever they look like.
    fn parseKey(p: *Parser) Error![]const u8 {
        const start = p.pos;
        const line = p.line_start;
        const key = switch (p.src[start]) {
            '"', '\'' => try p.parseQuoted(),
            '[', ']', '{', '}', ',', '&', '*', '!', '|', '>', '%', '@', '`' => return error.Malformed,
            else => key: {
                if (p.atIndicator('-') or p.atIndicator('?') or p.atIndicator(':')) return error.Malformed;
                break :key p.scanPlain(.block);
            },
        };
        p.skipBlanks();
        if (p.line_start != line or p.pos - start > max_key_len) return error.Malformed;
        if (!p.atIndicator(':')) return error.Malformed;
        p.pos += 1;
        p.content_end = p.pos;
        return key;
    }

    fn parseMapValue(p: *Parser, indent: isize) Error!Value {
        const line = p.line_start;
        const value = try p.parseEntry(indent, .value);
        // A list may sit at the same indentation as the key it belongs to.
        const empty = value == .null and p.line_start != line;
        if (empty and p.column() == indent and p.atIndicator('-')) return p.parseBlockList();
        return value;
    }

    /// Reads what follows `key:` or `-`, on the same line or indented below it.
    fn parseEntry(p: *Parser, indent: isize, place: Place) Error!Value {
        const start = p.pos;
        p.skipBlanks();
        if (place == .fresh and std.mem.findScalar(u8, p.src[start..p.pos], '\t') != null) {
            return error.Malformed; // the space after `- ` is indentation
        }
        switch (p.peek() orelse '\n') {
            '\n', '#' => {
                try p.skipToToken(.block);
                if (p.pos == p.src.len or p.column() <= indent) return .null;
                return p.parseNode(indent, .fresh, null);
            },
            else => return p.parseNode(indent, place, null),
        }
    }

    /// Reads an anchor, alias or type tag. True if it was an alias, which is a
    /// value in itself; the others come before one.
    fn skipProperty(p: *Parser) Error!bool {
        const start = p.pos;
        while (p.peek()) |c| : (p.pos += 1) switch (c) {
            ' ', '\t', '\n', ',', '[', ']', '{', '}' => break,
            else => {},
        };
        p.content_end = p.pos;
        const name = p.src[start + 1 .. p.pos];
        switch (p.src[start]) {
            // Only YAML's own types have a meaning here.
            '!' => return if (name.len > 1 and name[0] == '!') false else error.Malformed,
            '&' => {
                if (!isAnchorName(name)) return error.Malformed;
                try p.anchors.append(p.arena, name);
                return false;
            },
            else => {
                for (p.anchors.items) |anchor| {
                    if (std.mem.eql(u8, anchor, name)) return true;
                }
                return error.Malformed;
            },
        }
    }

    fn isAnchorName(name: []const u8) bool {
        for (name) |c| switch (c) {
            '0'...'9', 'A'...'Z', 'a'...'z', '-', '_' => {},
            else => return false,
        };
        return name.len > 0;
    }

    fn parseFlowNode(p: *Parser, fields: ?*Frontmatter) Error!Value {
        if (p.depth == max_depth) return error.Malformed;
        p.depth += 1;
        defer p.depth -= 1;

        const start = p.pos;
        switch (p.peek() orelse return error.Malformed) {
            '[' => return p.parseFlowList(),
            '{' => return p.parseFlowMap(fields),
            '"', '\'' => return .{ .string = try p.parseQuoted() },
            '&', '*', '!' => {
                if (!try p.skipProperty()) {
                    try p.skipToToken(.flow);
                    if (!p.atFlowEnd()) _ = try p.parseFlowNode(null);
                }
                return .{ .raw = p.src[start..p.content_end] };
            },
            '|', '>', '%', '@', '`', ',', ']', '}', '?', ':' => return error.Malformed,
            else => {
                if (p.atIndicator('-')) return error.Malformed;
                return resolve(p.arena, try p.parsePlain(.flow, -1));
            },
        }
    }

    fn atFlowEnd(p: *const Parser) bool {
        return switch (p.peek() orelse return true) {
            ',', ']', '}' => true,
            else => false,
        };
    }

    fn parseFlowList(p: *Parser) Error!Value {
        var items: std.ArrayList(Value) = .empty;
        p.pos += 1;
        while (true) {
            try p.skipToToken(.flow);
            if (p.peek() == ']') break;
            const start = p.pos;
            var item = try p.parseFlowNode(null);
            try p.skipToToken(.flow);
            if (p.peek() == ':') {
                // `[key: value]` is a list holding a one-field map.
                _ = try p.parseFlowValue(item);
                item = .{ .raw = p.src[start..p.content_end] };
            }
            try items.append(p.arena, item);
            if (!try p.nextFlowItem(']')) break;
        }
        p.pos += 1;
        p.content_end = p.pos;
        return .{ .list = items.items };
    }

    fn parseFlowMap(p: *Parser, fields: ?*Frontmatter) Error!Value {
        const start = p.pos;
        p.pos += 1;
        while (true) {
            try p.skipToToken(.flow);
            if (p.peek() == '}') break;
            const key_start = p.pos;
            const key = try p.parseFlowNode(null);
            const key_end = p.content_end;
            try p.skipToToken(.flow);
            const value = try p.parseFlowValue(key);
            if (fields) |map| {
                const name = if (key == .string) key.string else p.src[key_start..key_end];
                try map.put(p.arena, name, value);
            }
            if (!try p.nextFlowItem('}')) break;
        }
        p.pos += 1;
        p.content_end = p.pos;
        return .{ .raw = p.src[start..p.pos] };
    }

    /// Reads the optional `: value` after a key inside brackets.
    fn parseFlowValue(p: *Parser, key: Value) Error!Value {
        // This is also what rejects an unfilled `{{placeholder}}`.
        if (key == .list or key == .raw) return error.Malformed;
        if (p.peek() != ':') return .null;
        p.pos += 1;
        p.content_end = p.pos;
        try p.skipToToken(.flow);
        if (p.atFlowEnd()) return .null;
        const value = try p.parseFlowNode(null);
        try p.skipToToken(.flow);
        return value;
    }

    /// Steps over a comma. False at the closing bracket.
    fn nextFlowItem(p: *Parser, close: u8) Error!bool {
        const c = p.peek() orelse return error.Malformed;
        if (c == close) return false;
        if (c != ',') return error.Malformed;
        p.pos += 1;
        return true;
    }

    /// Reads plain text up to the end of the line or whatever ends it sooner,
    /// and moves past the blanks after it.
    fn scanPlain(p: *Parser, context: Context) []const u8 {
        const start = p.pos;
        while (p.peek()) |c| : (p.pos += 1) switch (c) {
            '\n' => break,
            '#' => if (p.pos > start and p.isBlankAt(p.pos - 1)) break,
            ':' => {
                if (p.isBlankAt(p.pos + 1)) break;
                if (context == .flow and std.mem.findScalar(u8, ",[]{}", p.src[p.pos + 1]) != null) break;
            },
            ',', '[', ']', '{', '}' => if (context == .flow) break,
            else => {},
        };
        const plain = std.mem.trimEnd(u8, p.src[start..p.pos], " \t");
        if (plain.len > 0) p.content_end = start + plain.len;
        return plain;
    }

    /// Reads a plain scalar and the lines that continue it.
    fn parsePlain(p: *Parser, context: Context, parent: isize) Error![]const u8 {
        const first = p.scanPlain(context);
        var joined: std.ArrayList(u8) = .empty;
        while (p.peek() == '\n') {
            var breaks: usize = 0;
            while (p.peek()) |c| switch (c) {
                '\n' => {
                    p.newline();
                    breaks += 1;
                },
                ' ' => p.pos += 1,
                '\t' => {
                    if (context == .block and p.column() <= parent) return error.Malformed;
                    p.pos += 1;
                },
                else => break,
            };
            const c = p.peek() orelse break;
            if (c == '#' or (context == .block and p.column() <= parent)) break;
            const more = p.scanPlain(context);
            if (p.peek() == ':') return error.Malformed;
            if (more.len == 0) break;
            if (joined.items.len == 0) try joined.appendSlice(p.arena, first);
            try p.appendFold(&joined, breaks);
            try joined.appendSlice(p.arena, more);
        }
        return if (joined.items.len == 0) first else joined.items;
    }

    /// One line break joins two lines with a space; more keep all but the first.
    fn appendFold(p: *Parser, out: *std.ArrayList(u8), breaks: usize) Error!void {
        if (breaks == 1) return out.append(p.arena, ' ');
        try out.appendNTimes(p.arena, '\n', breaks - 1);
    }

    fn parseQuoted(p: *Parser) Error![]const u8 {
        const quote = p.src[p.pos];
        p.pos += 1;
        var out: std.ArrayList(u8) = .empty;
        while (p.peek()) |c| switch (c) {
            ' ', '\t', '\n' => {
                const start = p.pos;
                const breaks = p.skipBreaks();
                if (breaks == 0) {
                    try out.appendSlice(p.arena, p.src[start..p.pos]);
                } else try p.appendFold(&out, breaks);
            },
            '\\' => if (quote == '"') {
                p.pos += 1;
                try p.parseEscape(&out);
            } else {
                try out.append(p.arena, c);
                p.pos += 1;
            },
            else => {
                p.pos += 1;
                if (c == quote) {
                    if (quote == '"' or p.peek() != '\'') {
                        p.content_end = p.pos;
                        return out.items;
                    }
                    p.pos += 1; // '' is an escaped quote
                }
                try out.append(p.arena, c);
            },
        };
        return error.Malformed;
    }

    fn skipBreaks(p: *Parser) usize {
        var breaks: usize = 0;
        while (p.peek()) |c| switch (c) {
            ' ', '\t' => p.pos += 1,
            '\n' => {
                p.newline();
                breaks += 1;
            },
            else => break,
        };
        return breaks;
    }

    fn parseEscape(p: *Parser, out: *std.ArrayList(u8)) Error!void {
        const c = p.peek() orelse return error.Malformed;
        if (c == '\n') {
            const breaks = p.skipBreaks();
            return out.appendNTimes(p.arena, '\n', breaks - 1);
        }
        p.pos += 1;
        const codepoint: u21 = switch (c) {
            '0' => 0,
            'a' => 0x07,
            'b' => 0x08,
            't', '\t' => '\t',
            'n' => '\n',
            'v' => 0x0B,
            'f' => 0x0C,
            'r' => '\r',
            'e' => 0x1B,
            ' ', '"', '/', '\\' => c,
            'N' => 0x85,
            '_' => 0xA0,
            'L' => 0x2028,
            'P' => 0x2029,
            'x' => try p.parseHex(2),
            'u' => try p.parseHex(4),
            'U' => try p.parseHex(8),
            else => return error.Malformed,
        };
        var buffer: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(codepoint, &buffer) catch return error.Malformed;
        try out.appendSlice(p.arena, buffer[0..len]);
    }

    fn parseHex(p: *Parser, digits: usize) Error!u21 {
        if (p.src.len - p.pos < digits) return error.Malformed;
        var value: u32 = 0;
        for (p.src[p.pos..][0..digits]) |c| {
            value = value << 4 | (std.fmt.charToDigit(c, 16) catch return error.Malformed);
        }
        p.pos += digits;
        return std.math.cast(u21, value) orelse error.Malformed;
    }

    /// Reads `|` and `>` text.
    fn parseBlockScalar(p: *Parser, parent: isize) Error!Value {
        const folded = p.src[p.pos] == '>';
        p.pos += 1;
        var chomp: enum { clip, strip, keep } = .clip;
        var indent: isize = 0;
        for (0..2) |_| switch (p.peek() orelse '\n') {
            '-', '+' => |c| {
                if (chomp != .clip) return error.Malformed;
                chomp = if (c == '-') .strip else .keep;
                p.pos += 1;
            },
            '1'...'9' => |c| {
                if (indent != 0) return error.Malformed;
                indent = @max(parent, 0) + (c - '0');
                p.pos += 1;
            },
            else => break,
        };
        p.content_end = p.pos;
        p.skipBlanks();
        if (p.peek() == '#') p.pos = std.mem.findScalarPos(u8, p.src, p.pos, '\n') orelse p.src.len;
        if (p.peek()) |c| {
            if (c != '\n') return error.Malformed;
            p.newline();
        }

        var breaks: usize = 0;
        if (indent == 0) {
            var widest: isize = 0;
            while (p.peek()) |c| switch (c) {
                ' ' => p.pos += 1,
                '\n' => {
                    widest = @max(widest, p.column());
                    p.newline();
                    breaks += 1;
                },
                '\t' => return error.Malformed,
                else => break,
            };
            indent = @max(widest, p.column(), parent + 1, 1);
        } else breaks = try p.skipBlockIndent(indent);

        var out: std.ArrayList(u8) = .empty;
        var after_text = false; // the previous line exists and is not extra-indented
        var ended = false; // the previous line's own line break is still to be written
        while (p.pos < p.src.len and p.column() == indent) {
            const is_text = !p.isBlankAt(p.pos);
            if (ended) {
                if (!folded or !after_text or !is_text) {
                    try out.append(p.arena, '\n');
                } else if (breaks == 0) try out.append(p.arena, ' ');
            }
            try out.appendNTimes(p.arena, '\n', breaks);
            const end = std.mem.findScalarPos(u8, p.src, p.pos, '\n') orelse p.src.len;
            try out.appendSlice(p.arena, p.src[p.pos..end]);
            p.pos = end;
            p.content_end = end;
            after_text = is_text;
            ended = end < p.src.len;
            breaks = 0;
            if (ended) {
                p.newline();
                breaks = try p.skipBlockIndent(indent);
            }
        }
        if (chomp != .strip and ended) try out.append(p.arena, '\n');
        if (chomp == .keep) try out.appendNTimes(p.arena, '\n', breaks);
        try p.skipToToken(.block);
        return .{ .string = out.items };
    }

    /// Skips up to `indent` spaces, and any empty lines before them. Returns
    /// how many empty lines there were.
    fn skipBlockIndent(p: *Parser, indent: isize) Error!usize {
        var breaks: usize = 0;
        while (p.peek()) |c| {
            if (c == '\n') {
                p.newline();
                breaks += 1;
            } else if (p.column() >= indent) {
                break;
            } else switch (c) {
                ' ' => p.pos += 1,
                '\t' => return error.Malformed,
                else => break,
            }
        }
        return breaks;
    }
};

/// Gives a plain scalar its type, by the YAML 1.1 rules PyYAML follows.
fn resolve(arena: Allocator, plain: []const u8) Error!Value {
    if (plain.len == 0) return .null;
    for ([_][]const u8{ "~", "null", "Null", "NULL" }) |word| {
        if (std.mem.eql(u8, plain, word)) return .null;
    }
    for ([_][]const u8{ "yes", "Yes", "YES", "true", "True", "TRUE", "on", "On", "ON" }) |word| {
        if (std.mem.eql(u8, plain, word)) return .{ .boolean = true };
    }
    for ([_][]const u8{ "no", "No", "NO", "false", "False", "FALSE", "off", "Off", "OFF" }) |word| {
        if (std.mem.eql(u8, plain, word)) return .{ .boolean = false };
    }
    // YAML 1.1 gives these two a meaning that PyYAML cannot load.
    if (std.mem.eql(u8, plain, "=") or std.mem.eql(u8, plain, "<<")) return error.Malformed;

    switch (plain[0]) {
        '0'...'9', '+', '-', '.' => {},
        else => return .{ .string = plain },
    }
    if (try resolveNumber(arena, plain)) |value| return value;
    if (try resolveTimestamp(arena, plain)) |value| return value;
    return .{ .string = plain };
}

fn resolveNumber(arena: Allocator, plain: []const u8) Error!?Value {
    const negative = plain[0] == '-';
    const unsigned = if (negative or plain[0] == '+') plain[1..] else plain;
    if (unsigned.len == 0) return null;

    if (std.mem.eql(u8, unsigned, ".inf") or std.mem.eql(u8, unsigned, ".Inf") or
        std.mem.eql(u8, unsigned, ".INF"))
    {
        return .{ .float = if (negative) -std.math.inf(f64) else std.math.inf(f64) };
    }
    if (std.mem.eql(u8, plain, ".nan") or std.mem.eql(u8, plain, ".NaN") or std.mem.eql(u8, plain, ".NAN")) {
        return .{ .float = std.math.nan(f64) };
    }

    // `_` may separate digits anywhere, but not come first.
    if (unsigned[0] == '_') return null;
    const compact = try std.mem.replaceOwned(u8, arena, unsigned, "_", "");

    if (std.mem.findScalar(u8, unsigned, ':') != null) return resolveSexagesimal(unsigned, compact, negative);
    if (std.mem.findScalar(u8, unsigned, '.') != null) {
        // A sign before a leading point is not a number in YAML 1.1.
        if (compact[0] == '.' and (unsigned.len != plain.len or compact.len == 1 or unsigned[1] == '_')) return null;
        if (!isFloat(unsigned)) return null;
        const size = std.fmt.parseFloat(f64, compact) catch return null;
        return .{ .float = if (negative) -size else size };
    }

    const base: u8, const body = if (std.mem.startsWith(u8, unsigned, "0b"))
        .{ 2, compact[2..] }
    else if (std.mem.startsWith(u8, unsigned, "0x"))
        .{ 16, compact[2..] }
    else if (unsigned[0] == '0' and unsigned.len > 1)
        .{ 8, compact }
    else
        .{ 10, compact };
    if (body.len == 0) return if (unsigned.len > 2) error.Malformed else null;
    for (body) |c| _ = std.fmt.charToDigit(c, base) catch return null;
    const size = std.fmt.parseInt(i128, body, base) catch return .{ .string = plain };
    const value = std.math.cast(i64, if (negative) -size else size) orelse return .{ .string = plain };
    return .{ .integer = value };
}

/// Digits, a point, more digits, and an exponent that must have a sign.
fn isFloat(unsigned: []const u8) bool {
    const point = std.mem.findScalar(u8, unsigned, '.').?;
    if (std.mem.findNone(u8, unsigned[0..point], "0123456789_") != null) return false;
    const rest = unsigned[point + 1 ..];
    const fraction_len = std.mem.findNone(u8, rest, "0123456789_") orelse return true;
    const exponent = rest[fraction_len..];
    return exponent.len > 2 and (exponent[0] == 'e' or exponent[0] == 'E') and
        (exponent[1] == '+' or exponent[1] == '-') and
        std.mem.findNone(u8, exponent[2..], "0123456789") == null;
}

/// `12:30` is 750 in YAML 1.1: base 60, most significant part first.
fn resolveSexagesimal(unsigned: []const u8, compact: []const u8, negative: bool) ?Value {
    const point = std.mem.findScalar(u8, unsigned, '.');
    if (point == null and unsigned[0] == '0') return null;
    if (std.mem.findNone(u8, unsigned, "0123456789_:.") != null) return null;

    const whole = unsigned[0 .. point orelse unsigned.len];
    var parts = std.mem.splitScalar(u8, whole, ':');
    if (parts.first().len == 0) return null;
    while (parts.next()) |part| switch (part.len) {
        1 => if (!std.ascii.isDigit(part[0])) return null,
        2 => if (part[0] > '5' or !std.ascii.isDigit(part[0]) or !std.ascii.isDigit(part[1])) return null,
        else => return null,
    };
    if (point) |i| {
        if (std.mem.findNone(u8, unsigned[i + 1 ..], "0123456789_") != null) return null;
        var total: f64 = 0;
        var values = std.mem.splitScalar(u8, compact, ':');
        while (values.next()) |part| total = total * 60 + (std.fmt.parseFloat(f64, part) catch return null);
        return .{ .float = if (negative) -total else total };
    }
    var total: i64 = 0;
    var values = std.mem.splitScalar(u8, compact, ':');
    while (values.next()) |part| {
        const value = std.fmt.parseInt(i64, part, 10) catch return null;
        total = std.math.add(i64, std.math.mul(i64, total, 60) catch return null, value) catch return null;
    }
    return .{ .integer = if (negative) -total else total };
}

/// Dates, and dates with a time, rewritten in ISO 8601 form.
fn resolveTimestamp(arena: Allocator, plain: []const u8) Error!?Value {
    var scan: Scanner = .{ .rest = plain };
    const year = scan.number(4, 4) orelse return null;
    if (!scan.skip('-')) return null;
    const month = scan.number(1, 2) orelse return null;
    if (!scan.skip('-')) return null;
    const day = scan.number(1, 2) orelse return null;
    const date_only = scan.rest.len == 0;
    if (date_only and plain.len != "2026-01-31".len) return null;

    var hour: u32 = 0;
    var minute: u32 = 0;
    var second: u32 = 0;
    var micros: u32 = 0;
    var zone: ?Zone = null;
    if (!date_only) {
        if (!scan.skip('T') and !scan.skip('t') and !scan.skipBlanks()) return null;
        hour = scan.number(1, 2) orelse return null;
        if (!scan.skip(':')) return null;
        minute = scan.number(2, 2) orelse return null;
        if (!scan.skip(':')) return null;
        second = scan.number(2, 2) orelse return null;
        if (scan.skip('.')) {
            const len = std.mem.findNone(u8, scan.rest, "0123456789") orelse scan.rest.len;
            for (0..6) |i| micros = micros * 10 + if (i < len) scan.rest[i] - '0' else 0;
            scan.rest = scan.rest[len..];
        }
        if (scan.rest.len > 0) {
            _ = scan.skipBlanks();
            zone = scan.zone() orelse return null;
            if (scan.rest.len > 0) return null;
        }
    }

    // It has the shape of a date, so a wrong number is an error, not a string.
    if (year == 0 or month < 1 or month > 12) return error.Malformed;
    const days = std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(@intCast(month)));
    if (day < 1 or day > days or hour > 23 or minute > 59 or second > 59) return error.Malformed;

    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "{d:0>4}-{d:0>2}-{d:0>2}", .{ year, month, day });
    if (date_only) return .{ .timestamp = out.items };
    try out.print(arena, "T{d:0>2}:{d:0>2}:{d:0>2}", .{ hour, minute, second });
    if (micros != 0) try out.print(arena, ".{d:0>6}", .{micros});
    if (zone) |z| {
        if (z.minutes >= 24 * 60) return error.Malformed;
        const sign: u8 = if (z.negative and z.minutes != 0) '-' else '+';
        try out.print(arena, "{c}{d:0>2}:{d:0>2}", .{ sign, z.minutes / 60, z.minutes % 60 });
    }
    return .{ .timestamp = out.items };
}

const Zone = struct { negative: bool, minutes: u32 };

const Scanner = struct {
    rest: []const u8,

    fn skip(s: *Scanner, byte: u8) bool {
        if (s.rest.len == 0 or s.rest[0] != byte) return false;
        s.rest = s.rest[1..];
        return true;
    }

    fn skipBlanks(s: *Scanner) bool {
        const before = s.rest.len;
        s.rest = std.mem.trimStart(u8, s.rest, " \t");
        return s.rest.len < before;
    }

    fn number(s: *Scanner, min: usize, max: usize) ?u32 {
        var value: u32 = 0;
        var len: usize = 0;
        while (len < max and len < s.rest.len and std.ascii.isDigit(s.rest[len])) : (len += 1) {
            value = value * 10 + (s.rest[len] - '0');
        }
        if (len < min) return null;
        s.rest = s.rest[len..];
        return value;
    }

    fn zone(s: *Scanner) ?Zone {
        if (s.skip('Z')) return .{ .negative = false, .minutes = 0 };
        const negative = s.skip('-');
        if (!negative and !s.skip('+')) return null;
        const hours = s.number(1, 2) orelse return null;
        const minutes = if (s.skip(':')) s.number(2, 2) orelse return null else 0;
        return .{ .negative = negative, .minutes = hours * 60 + minutes };
    }
};
