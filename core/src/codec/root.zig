//! Note codecs. v1 has one: Obsidian-flavoured markdown (frontmatter, wikilinks).
//!
//! A codec turns the stored text of one note into a `Note`. It does no I/O and
//! knows nothing of other notes; resolving links is up to the operations layer.
const std = @import("std");
const note = @import("note.zig");

pub const markdown = @import("markdown.zig");
/// Case and whitespace handling that matches the reference implementation.
pub const text = @import("text.zig");

pub const Note = note.Note;
pub const Frontmatter = note.Frontmatter;
pub const Value = note.Value;
pub const Link = note.Link;
pub const Heading = note.Heading;
pub const findHeading = note.findHeading;

test {
    std.testing.refAllDecls(@This());
    _ = note;
    _ = @import("tests.zig");
}
