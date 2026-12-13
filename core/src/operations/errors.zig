//! What an operation can fail with, and how a failure is explained.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const storage = @import("../storage/root.zig");

pub const Error = error{
    /// The path is malformed or not allowed.
    InvalidPath,
    NoteNotFound,
    DirectoryNotFound,
    /// Neither a note nor a directory has the path given as a scope.
    PathNotFound,
    /// A section was asked for in a note that has none.
    NoHeadings,
    SectionNotFound,
    /// The search query has no terms.
    EmptyQuery,
    /// The arguments contradict each other or leave out a required choice.
    InvalidArguments,
    EmptyTag,
    InvalidSince,
    /// The note is not at the version the caller expected. Nothing changed.
    VersionConflict,
    /// The store was opened read-only. Nothing changed.
    ReadOnly,
    /// Something that is not a note is in the way of a write.
    PathConflict,
    AccessDenied,
    NoSpaceLeft,
    /// Any other failure of the underlying store.
    StoreFailure,
} || Allocator.Error || Io.Cancelable;

/// Says what went wrong. Pass a fresh one to each operation and, if it fails,
/// read the explanation with `message`.
pub const Diagnostic = struct {
    /// Allocated with the operation's allocator.
    detail: ?[]const u8 = null,
    /// After `error.VersionConflict`: the version the note is at, or null if
    /// there is no such note.
    current_version: ?storage.Version = null,

    /// Text that tells the caller what to do about `err`.
    pub fn message(diagnostic: *const Diagnostic, err: Error) []const u8 {
        return diagnostic.detail orelse switch (err) {
            error.InvalidPath => "invalid path",
            error.NoteNotFound => "note not found",
            error.DirectoryNotFound => "directory not found",
            error.PathNotFound => "path not found",
            error.NoHeadings => "note has no headings",
            error.SectionNotFound => "section not found",
            error.EmptyQuery => "query must contain at least one non-whitespace term",
            error.InvalidArguments => "invalid arguments",
            error.EmptyTag => "empty tag",
            error.InvalidSince => "invalid since",
            error.VersionConflict => "version conflict; read the note again and retry",
            error.ReadOnly => "the store is read-only; notes cannot be written or deleted",
            error.PathConflict => "something that is not a note is in the way of this path",
            error.AccessDenied => "the store refused access",
            error.NoSpaceLeft => "the store is full",
            error.StoreFailure => "the store failed; try again",
            error.OutOfMemory => "out of memory",
            error.Canceled => "the operation was canceled",
        };
    }

    /// Records an explanation and returns `err`, for use as `return diagnostic.fail(...)`.
    pub fn fail(
        diagnostic: *Diagnostic,
        allocator: Allocator,
        err: Error,
        comptime format: []const u8,
        args: anytype,
    ) Error {
        diagnostic.detail = try std.fmt.allocPrint(allocator, format, args);
        return err;
    }
};

/// Translates a storage failure that says nothing about the caller's arguments.
pub fn fromStorage(err: storage.Error) Error {
    return switch (err) {
        error.InvalidKey, error.EscapesRoot => error.InvalidPath,
        error.NotFound => error.NoteNotFound,
        error.IoFailure => error.StoreFailure,
        error.VersionConflict => error.VersionConflict,
        error.PathConflict => error.PathConflict,
        error.AccessDenied => error.AccessDenied,
        error.NoSpaceLeft => error.NoSpaceLeft,
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
    };
}

test "every error has a message, and a detail replaces it" {
    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = .{};
    inline for (@typeInfo(Error).error_set.error_names.?) |name| {
        try std.testing.expect(diagnostic.message(@field(anyerror, name)).len > 0);
    }
    try std.testing.expectEqual(error.NoteNotFound, diagnostic.fail(gpa, error.NoteNotFound, "note not found: {s}", .{"x"}));
    defer gpa.free(diagnostic.detail.?);
    try std.testing.expectEqualStrings("note not found: x", diagnostic.message(error.NoteNotFound));
}
