//! Tests of the codec as a whole. The first half ports the reference's
//! test_parse.py and test_headings.py; the fixture notes are copied from there.
const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const note = @import("note.zig");
const markdown = @import("markdown.zig");
const Note = note.Note;

const alpha =
    \\---
    \\tags:
    \\  - concept
    \\  - math
    \\area: cad
    \\status: learning
    \\---
    \\
    \\# Alpha
    \\
    \\> [!summary]
    \\> Alpha is a small concept note used to exercise the index. #inline-tag
    \\
    \\The function $f(x) = x^2$ is a parabola, and its derivative is $f'(x) = 2x$.
    \\
    \\See [[beta|alias]] for the project that uses it, and [[gamma#Heading]] for the curve details.
    \\
;

const long =
    \\# Long Note
    \\
    \\Opening paragraph for the long fixture note.
    \\
    \\## First
    \\
    \\Some words in the first section.
    \\
    \\```python
    \\# not a heading
    \\x = 1
    \\```
    \\
    \\> ## callout heading
    \\> Text inside a callout.
    \\
    \\## Second
    \\
    \\Text of the second section.
    \\
    \\### Nested
    \\
    \\Nested detail under the second section.
    \\
    \\## **Bold** and [[nowhere|alias]]
    \\
    \\Formatted heading body.
    \\
    \\## Repeat
    \\
    \\First repeated section.
    \\
    \\## Repeat
    \\
    \\Second repeated section.
    \\
    \\## Foo ##
    \\
    \\Final section body.
    \\
;

const no_frontmatter =
    "A note whose filename contains spaces and has no frontmatter title. Links to [[alpha]].\n";

fn parse(source: []const u8) !Note {
    return markdown.parse(gpa, "note.md", source);
}

fn expectStrings(expected: []const []const u8, actual: []const []const u8) !void {
    errdefer std.debug.print("got: {f}\n", .{std.json.fmt(actual, .{})});
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| try testing.expectEqualStrings(e, a);
}

fn expectTags(expected: []const []const u8, source: []const u8) !void {
    var parsed = try parse(source);
    defer parsed.deinit(gpa);
    try expectStrings(expected, parsed.tags);
}

fn expectTargets(expected: []const []const u8, source: []const u8) !void {
    var parsed = try parse(source);
    defer parsed.deinit(gpa);
    try expectStrings(expected, parsed.link_targets);
}

fn expectHeadings(expected: []const []const u8, source: []const u8) !void {
    var parsed = try parse(source);
    defer parsed.deinit(gpa);
    try testing.expectEqual(expected.len, parsed.headings.len);
    for (expected, parsed.headings) |e, heading| try testing.expectEqualStrings(e, heading.text);
}

fn expectTitle(expected: []const u8, path: []const u8, source: []const u8) !void {
    var parsed = try markdown.parse(gpa, path, source);
    defer parsed.deinit(gpa);
    try testing.expectEqualStrings(expected, parsed.title);
}

// -- ported from test_parse.py --------------------------------------------------------------

test "alpha: tags are the union of frontmatter and inline" {
    var parsed = try markdown.parse(gpa, "alpha.md", alpha);
    defer parsed.deinit(gpa);
    try expectStrings(&.{ "concept", "inline-tag", "math" }, parsed.tags);
    try testing.expectEqualStrings("cad", parsed.frontmatter.get("area").?.string);
    try testing.expectEqualStrings("alpha", parsed.title);
    try testing.expect(std.mem.find(u8, parsed.body, "---") == null);
}

test "alpha: link targets lose alias and heading" {
    try expectTargets(&.{ "beta", "gamma" }, alpha);
}

test "title from frontmatter" {
    try expectTitle("Gamma Note", "projects/deep/gamma.md", "---\ntitle: Gamma Note\ntags:\n  - geometry\n---\n\n# Gamma\n");
    try expectTitle("Home", "index.md", "---\ntitle: Home\naliases:\n  - Home\n---\n\nEntry point.\n");
}

test "title falls back to the file name" {
    var parsed = try markdown.parse(gpa, "notes with spaces.md", no_frontmatter);
    defer parsed.deinit(gpa);
    try testing.expectEqualStrings("notes with spaces", parsed.title);
    try testing.expectEqual(0, parsed.frontmatter.count());
}

test "frontmatter tag shapes" {
    try expectTags(&.{ "a", "b" }, "---\ntags: [\"A\", \"#b\", null, \"3\"]\n---\n");
    try expectTags(&.{"single"}, "---\ntags: single\n---\n");
    try expectTags(&.{ "one", "three", "two" }, "---\ntags: one, two three\n---\n");
    try expectTags(&.{"solo"}, "---\ntag: solo\n---\n");
    try expectTags(&.{ "x", "y" }, "---\ntags: [x]\ntag: \"y\"\n---\n");
    try expectTags(&.{"dup"}, "---\ntags: [Dup, dup]\n---\n");
}

test "a heading is not a tag" {
    try expectTags(&.{"real"}, "# Title\n\n## Sub\n\ntext #real");
}

test "math is not a tag" {
    try expectTags(&.{}, "Inline $#$ and $a #b$.\n\n$$\n\\#set #inmath\n$$\n");
}

test "code is not a tag" {
    try expectTags(&.{"yes"}, "```python\n# comment #notatag\n```\n\n~~~\n#nope\n~~~\n\nuse `#inline` here #yes");
}

test "wikilink headings and URLs are not tags" {
    try expectTags(&.{}, "See [[#Heading]] and [[note#Sec]] and https://example.com/#frag");
}

test "numeric tags are ignored and nested ones kept" {
    try expectTags(&.{"area/sub-topic"}, "issue #1 and #area/sub-topic");
}

test "link variants" {
    try expectTargets(
        &.{ "plain", "with", "head", "both", "spaced", "embedded", "embedded-md.md", "table" },
        "[[plain]] [[with|alias]] [[head#H]] [[both#H|alias]] [[ spaced ]] " ++
            "![[diagram.svg]] ![[embedded]] ![[embedded-md.md]] [[plain]] [[#local]] " ++
            "| [[table\\|alias]] |",
    );
}

test "links in code are ignored" {
    try expectTargets(&.{"yes"}, "```\n[[nope]]\n```\n`[[nope2]]` [[yes]]");
}

test "malformed frontmatter is tolerated" {
    const source = "---\ntags: [unclosed\ntitle: : bad\n---\n\nBody #tag [[alpha]]\n";
    var parsed = try markdown.parse(gpa, "bad.md", source);
    defer parsed.deinit(gpa);
    try testing.expect(parsed.frontmatter_malformed);
    try testing.expectEqual(0, parsed.frontmatter.count());
    try testing.expectEqualStrings(source, parsed.body);
    try testing.expectEqualStrings("bad", parsed.title);
    try expectStrings(&.{"alpha"}, parsed.link_targets);
}

test "frontmatter that is not a map is empty" {
    var parsed = try parse("---\n- a\n- b\n---\nbody\n");
    defer parsed.deinit(gpa);
    try testing.expectEqual(0, parsed.frontmatter.count());
    try testing.expect(!parsed.frontmatter_malformed);
    try testing.expectEqualStrings("body", parsed.body);
}

// -- ported from test_headings.py -----------------------------------------------------------

test "long: levels, order and cleaning" {
    var parsed = try parse(long);
    defer parsed.deinit(gpa);
    const expected = [_]struct { u3, []const u8 }{
        .{ 1, "Long Note" },      .{ 2, "First" },  .{ 2, "Second" }, .{ 3, "Nested" },
        .{ 2, "Bold and alias" }, .{ 2, "Repeat" }, .{ 2, "Repeat" }, .{ 2, "Foo" },
    };
    // Also covers the fenced and quoted headings being left out.
    try testing.expectEqual(expected.len, parsed.headings.len);
    for (expected, parsed.headings) |e, heading| {
        try testing.expectEqual(e[0], heading.level);
        try testing.expectEqualStrings(e[1], heading.text);
        try testing.expectEqualStrings(heading.text, heading.anchor);
    }
}

test "long: line and start match the body" {
    var parsed = try parse(long);
    defer parsed.deinit(gpa);
    for (parsed.headings) |heading| {
        var lines = std.mem.splitScalar(u8, parsed.body, '\n');
        for (0..heading.line) |_| _ = lines.next();
        const line = lines.next().?;
        try testing.expect(std.mem.startsWith(u8, line, "#"));
        try testing.expect(std.mem.startsWith(u8, parsed.body[heading.start..], line));
    }
}

test "long: a section includes its children" {
    var parsed = try parse(long);
    defer parsed.deinit(gpa);
    const headings = parsed.headings;
    const second = note.findHeading(headings, "Second").?;
    const nested = note.findHeading(headings, "Nested").?;
    const following = note.findHeading(headings, "Bold and alias").?;
    try testing.expectEqual(following.start, second.end);
    try testing.expectEqual(second.end, nested.end);
    try testing.expect(second.start < nested.start and nested.start < nested.end);
    try testing.expect(std.mem.find(u8, parsed.body[second.start..second.end], "Nested detail") != null);
    try testing.expectEqual(parsed.body.len, headings[0].end);
    try testing.expectEqual(parsed.body.len, headings[headings.len - 1].end);
}

test "long: duplicate slugs" {
    var parsed = try parse(long);
    defer parsed.deinit(gpa);
    try testing.expectEqualStrings("repeat", parsed.headings[5].slug);
    try testing.expectEqualStrings("repeat-1", parsed.headings[6].slug);
}

test "long: finding a heading" {
    var parsed = try parse(long);
    defer parsed.deinit(gpa);
    const headings = parsed.headings;
    const first_repeat = headings[5].start;
    try testing.expectEqual(first_repeat, note.findHeading(headings, "REPEAT").?.start);
    try testing.expectEqual(first_repeat, note.findHeading(headings, "  repeat ").?.start);
    try testing.expectEqual(headings[6].start, note.findHeading(headings, "repeat-1").?.start);
    try testing.expectEqualStrings("Bold and alias", note.findHeading(headings, "bold-and-alias").?.text);
    try testing.expectEqual(1, note.findHeading(headings, "long-note").?.level);
    try testing.expectEqual(null, note.findHeading(headings, "missing"));
}

test "heading text cleaning" {
    const cases = [_][2][]const u8{
        .{ "## Foo ##", "Foo" },
        .{ "### Foo #####   ", "Foo" },
        .{ "## C#", "C#" },
        .{ "## Uses `code` and __under__", "Uses code and under" },
        .{ "## See [[target]] and [[a/b#h|shown]]", "See target and shown" },
        .{ "## A [link](https://x.y) here", "A link here" },
        .{ "## ~~old~~ ==hi==", "old hi" },
    };
    for (cases) |case| try expectHeadings(&.{case[1]}, case[0]);
}

test "not headings" {
    const cases = [_][]const u8{
        "#tag not a heading",
        "####### seven",
        "> ## callout",
        "   ",
        "## **",
        "```\n# in fence\n```",
        "~~~~md\n# in tilde fence\n~~~\n# still in fence\n",
        "````\n```\n# nested fence\n````",
        "$$\n# in math\n$$",
    };
    for (cases) |case| try expectHeadings(&.{}, case);
}

test "heading parsing resumes after blocks" {
    try expectHeadings(
        &.{ "after fence", "after inline math", "after math" },
        "```\n# a\n```\n# after fence\n$$x$$\n# after inline math\n$$\n# m\n$$\n# after math\n",
    );
}

test "slug rules" {
    var parsed = try parse("# Key results / formulas\n## Déjà  vu -- 2!\n## x\n## x\n## x\n");
    defer parsed.deinit(gpa);
    const expected = [_][]const u8{ "key-results-formulas", "dj-vu-2", "x", "x-1", "x-2" };
    for (expected, parsed.headings) |e, heading| try testing.expectEqualStrings(e, heading.slug);
}

test "CRLF headings" {
    var parsed = try parse("# A\r\ntext\r\n## B ##\r\nmore\r\n");
    defer parsed.deinit(gpa);
    try testing.expectEqual(2, parsed.headings.len);
    try testing.expectEqualStrings("A", parsed.headings[0].text);
    try testing.expectEqualStrings("B", parsed.headings[1].text);
    try testing.expect(std.mem.startsWith(u8, parsed.body[parsed.headings[1].start..], "## B"));
}

test "a note without headings" {
    try expectHeadings(&.{}, no_frontmatter);
}

// -- beyond the reference -------------------------------------------------------------------

test "an empty note" {
    for ([_][]const u8{ "", "\n \n", "---\n---" }) |source| {
        var parsed = try parse(source);
        defer parsed.deinit(gpa);
        try testing.expectEqualStrings("note", parsed.title);
        try testing.expectEqualStrings("", parsed.body);
        try testing.expectEqual(0, parsed.frontmatter.count() + parsed.links.len + parsed.headings.len);
        try testing.expect(!parsed.frontmatter_malformed);
    }
}

test "unterminated frontmatter is body" {
    var parsed = try parse("---\ntitle: X\n\nText [[a]] #t\n");
    defer parsed.deinit(gpa);
    try testing.expectEqual(0, parsed.frontmatter.count());
    try testing.expect(!parsed.frontmatter_malformed);
    try testing.expectEqualStrings("---\ntitle: X\n\nText [[a]] #t", parsed.body);
    try testing.expectEqualStrings("note", parsed.title);
    try expectStrings(&.{"a"}, parsed.link_targets);
}

test "CRLF throughout" {
    var parsed = try parse("---\r\ntitle: X\r\ntags:\r\n  - a\r\n---\r\n\r\nOne\r\n\r\n```\r\n[[no]]\r\n```\r\n[[yes]]\r\n");
    defer parsed.deinit(gpa);
    try testing.expectEqualStrings("X", parsed.title);
    try expectStrings(&.{"a"}, parsed.tags);
    try expectStrings(&.{"yes"}, parsed.link_targets);
    try testing.expectEqualStrings("One\n\n```\n[[no]]\n```\n[[yes]]", parsed.body);
}

test "unclosed and nested brackets" {
    try expectTargets(&.{"ok"}, "[[open\n[[ok]] [[never");
    try expectTargets(&.{"b"}, "[[a] [[b]]");
    try expectTargets(&.{ "[a", "a [[b" }, "[[[a]]] [[a [[b]] c]]");
    try expectTargets(&.{}, "[[]] [[ ]] [[|x]]");
}

test "a fence is recognised after blank lines and hides an unclosed rest" {
    try expectTargets(&.{"a"}, "[[a]]\n\n\n```\n[[b]]\n\n[[c]]");
}

test "link parts and offsets" {
    const source = "é `x` [[T#H|shown `code`]] ![[T#^id]] [[#Here]] ![[pic.png|100]] [[a#B#C]] [[t#h\\|d]]";
    var parsed = try parse(source);
    defer parsed.deinit(gpa);
    const expected = [_]note.Link{
        .{ .target = "T", .heading = "H", .display = "shown `code`", .offset = 7 },
        .{ .target = "T", .block = "id", .embed = true, .offset = 0 },
        .{ .target = "", .heading = "Here", .offset = 0 },
        .{ .target = "pic.png", .display = "100", .embed = true, .offset = 0 },
        .{ .target = "a", .heading = "B#C", .offset = 0 },
        .{ .target = "t", .heading = "h", .display = "d", .offset = 0 },
    };
    try testing.expectEqual(expected.len, parsed.links.len);
    for (expected, parsed.links) |e, link| {
        var compared = link;
        compared.offset = e.offset;
        try testing.expectEqualDeep(e, compared);
        try testing.expect(std.mem.startsWith(u8, parsed.body[link.offset..], if (e.embed) "![[" else "[["));
    }
    try testing.expectEqual(7, parsed.links[0].offset);
    try expectStrings(&.{ "T", "a", "t" }, parsed.link_targets);
}

test "non-ASCII titles, headings and tags" {
    var parsed = try markdown.parse(gpa, "заметки/日本語.md", "---\ntags: [ÉTUDE]\n---\n# Über Straße\nText\n## 語\n");
    defer parsed.deinit(gpa);
    try testing.expectEqualStrings("日本語", parsed.title);
    try expectStrings(&.{"étude"}, parsed.tags);
    try testing.expectEqualStrings("## 語", parsed.section("語").?);
    try testing.expectEqualStrings("# Über Straße\nText\n## 語", parsed.section("ÜBER STRASSE").?);
    try testing.expectEqual(23, parsed.headings[0].chars);
    try testing.expectEqualStrings("", parsed.headings[1].slug);
}

test "section text" {
    var parsed = try parse(long);
    defer parsed.deinit(gpa);
    try testing.expectEqualStrings(
        "## Second\n\nText of the second section.\n\n### Nested\n\nNested detail under the second section.",
        parsed.section("second").?,
    );
    try testing.expectEqual(null, parsed.section("nope"));
}

test "title must be text" {
    try expectTitle("2026-01-31", "daily/2026-01-31.md", "---\ntitle: 2026-01-30\n---\n# H1\n");
    try expectTitle("note", "note.md", "---\ntitle: 2026\n---\n");
    try expectTitle("note", "note.md", "---\ntitle: \"  \"\n---\n");
    try expectTitle("2026", "note.md", "---\ntitle: \"2026\"\n---\n");
    try expectTitle("v1.2", "a.b/v1.2.md", "# Not the title\n");
}

test "aliases" {
    var list = try parse("---\naliases: [One, \"Two, too\", 3, null]\n---\n");
    defer list.deinit(gpa);
    try expectStrings(&.{ "One", "Two, too", "3" }, list.aliases);
    var single = try parse("---\naliases: Just one\n---\n");
    defer single.deinit(gpa);
    try expectStrings(&.{"Just one"}, single.aliases);
}

fn expectField(expected: note.Value, yaml_value: []const u8) !void {
    errdefer std.debug.print("for value: {s}\n", .{yaml_value});
    const source = try std.mem.concat(gpa, u8, &.{ "---\nk: ", yaml_value, "\nnext: 1\n---\nbody" });
    defer gpa.free(source);
    var parsed = try parse(source);
    defer parsed.deinit(gpa);
    try testing.expect(!parsed.frontmatter_malformed);
    try testing.expectEqualDeep(expected, parsed.frontmatter.get("k").?);
    try testing.expectEqual(1, parsed.frontmatter.get("next").?.integer);
}

test "frontmatter values" {
    try expectField(.null, "");
    try expectField(.null, "~");
    try expectField(.null, "# comment");
    try expectField(.{ .boolean = true }, "yes");
    try expectField(.{ .boolean = false }, "Off");
    try expectField(.{ .integer = -5 }, "-5");
    try expectField(.{ .integer = 1000 }, "1_000");
    try expectField(.{ .integer = 31 }, "0x1F");
    try expectField(.{ .integer = 8 }, "010");
    try expectField(.{ .integer = 750 }, "12:30");
    try expectField(.{ .string = "08:30" }, "08:30");
    try expectField(.{ .string = "99999999999999999999" }, "99999999999999999999");
    try expectField(.{ .float = 1.5 }, "1.5");
    try expectField(.{ .string = "1e3" }, "1e3");
    try expectField(.{ .timestamp = "2026-01-31" }, "2026-01-31");
    try expectField(.{ .timestamp = "2026-01-31T09:30:00.500000+00:00" }, "2026-1-31 9:30:00.5Z");
    try expectField(.{ .string = "2026-01-31T09:30" }, "2026-01-31T09:30");
    try expectField(.{ .string = "a#b http://x.y" }, "a#b http://x.y # comment");
    try expectField(.{ .string = "it's" }, "'it''s'");
    try expectField(.{ .string = "a: \"b\"\té" }, "\"a: \\\"b\\\"\\t\\u00e9\"");
    try expectField(.{ .string = "one two\nthree" }, "one\n  two\n\n  three");
    try expectField(.{ .string = "a\n b\n" }, "|\n  a\n   b");
    try expectField(.{ .string = "a b\nc" }, ">-\n  a\n  b\n\n  c");
}

test "frontmatter lists" {
    const abc: note.Value = .{ .list = &.{ .{ .string = "a" }, .{ .integer = 2 }, .{ .string = "c, d" } } };
    try expectField(abc, "[a, 2, \"c, d\"]");
    try expectField(abc, "[a,\n  2, # two\n  'c, d',\n]");
    try expectField(abc, "\n  - a\n  - 2\n  - c, d");
    try expectField(abc, "\n- a\n- 2\n- c, d");
    try expectField(.{ .list = &.{} }, "[]");
    try expectField(.{ .list = &.{.{ .list = &.{.{ .string = "Link" }} }} }, "[[Link]]");
}

test "valid YAML beyond the subset is kept raw" {
    try expectField(.{ .raw = "{a: 1, b: [c]}" }, "{a: 1, b: [c]}");
    try expectField(.{ .raw = "a: 1\n  b:\n    - c" }, "\n  a: 1\n  b:\n    - c");
    try expectField(.{ .raw = "!!str 5" }, "!!str 5");
    try expectField(.{ .raw = "&x foo" }, "&x foo");
    try expectField(.{ .list = &.{.{ .raw = "a: 1\n    b: 2" }} }, "\n  - a: 1\n    b: 2");
}

test "invalid YAML is malformed" {
    const cases = [_][]const u8{
        "k: a: b", "k: {{date}}",   "k: \"open",  "k: [a, b",   "k: *emphasis*",
        "k: @x",   "k: 2026-13-01", "k: - a",     "just\nk: v", "k: 1\n  j: 2",
        "\tk: v",  "k: \"a\" b",    "k: \"\\q\"", "k: [a,,b]",  "k: !custom x",
    };
    for (cases) |yaml| {
        errdefer std.debug.print("for: {s}\n", .{yaml});
        const source = try std.mem.concat(gpa, u8, &.{ "---\n", yaml, "\n---\nbody\n" });
        defer gpa.free(source);
        var parsed = try parse(source);
        defer parsed.deinit(gpa);
        try testing.expect(parsed.frontmatter_malformed);
        try testing.expectEqualStrings(source, parsed.body);
    }
}

test "deep nesting does not exhaust the stack" {
    const brackets: [10_000]u8 = @splat('[');
    var parsed = try parse("---\nk: " ++ brackets ++ "\n---\n");
    defer parsed.deinit(gpa);
    try testing.expect(parsed.frontmatter_malformed);
}

test "every allocation failure is clean" {
    const run = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var parsed = try markdown.parse(allocator, "alpha.md", alpha ++ long);
            parsed.deinit(allocator);
        }
    }.run;
    try testing.checkAllAllocationFailures(gpa, run, .{});
}

/// Parses anything, and checks what must hold whatever the input.
fn checkInvariants(source: []const u8) !void {
    var parsed = try parse(source);
    defer parsed.deinit(gpa);
    const body = parsed.body;
    try testing.expect(std.unicode.utf8ValidateSlice(body));
    try testing.expect(std.mem.findScalar(u8, body, '\r') == null);
    var last: usize = 0;
    for (parsed.links) |link| {
        try testing.expect(link.offset >= last);
        try testing.expect(std.mem.startsWith(u8, body[link.offset..], if (link.embed) "![[" else "[["));
        last = link.offset;
    }
    for (parsed.headings) |heading| {
        try testing.expect(heading.level >= 1 and heading.level <= 6);
        try testing.expectEqual('#', body[heading.start]);
        const section = body[heading.start..heading.end];
        try testing.expectEqual(try std.unicode.utf8CountCodepoints(section), heading.chars);
        try testing.expect(parsed.section(heading.anchor) != null);
    }
    for (parsed.tags) |tag| try testing.expect(tag.len > 0);
}

test "fuzz: arbitrary bytes" {
    try testing.fuzz({}, struct {
        fn one(_: void, smith: *testing.Smith) !void {
            var buffer: [1024]u8 = undefined;
            const len = smith.slice(&buffer);
            try checkInvariants(buffer[0..len]);
        }
    }.one, .{});
}

test "random markdown and YAML fragments" {
    // `zig build test` runs the fuzz test above only once, so this covers some
    // ground on every run.
    const fragments = [_][]const u8{
        "---\n", "\n---\n", "\n",   "\r\n", "  ",  "\t", "- ",  ": ", "k: ", "tags: ", "[",          "]",
        "[[",    "]]",      "{",    "}",    "![[", "|",  ">",   "#",  "# ",  "#tag",   "\"",         "'",
        "\\",    "`",       "```",  "~~~",  "$$",  "$",  "&a",  "*a", "!!",
        "é",
        "語",
        "\xFF",  "\xE2",    "\x00", "a",    "1:2", "0x", "0b_", ".",  "-.5", "^",      "2026-01-31",
    };
    var prng: std.Random.DefaultPrng = .init(0x6d656c7a);
    const random = prng.random();
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    for (0..5_000) |_| {
        source.clearRetainingCapacity();
        if (random.boolean()) try source.appendSlice(gpa, "---\n");
        for (0..random.uintLessThan(usize, 24)) |_| {
            try source.appendSlice(gpa, fragments[random.uintLessThan(usize, fragments.len)]);
        }
        errdefer std.debug.print("for: \"{f}\"\n", .{std.zig.fmtString(source.items)});
        try checkInvariants(source.items);
    }
}
