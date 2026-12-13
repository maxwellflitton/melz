//! The engine: vault model, link resolution, graph, queries and writes.
//!
//! Every operation has the same form:
//!
//!     fn operation(io, arena, store, args, *diagnostic) Error!Result
//!
//! Arguments and results are plain structs. Serialised with `std.json`, a
//! result has the shape documented for its tool. On failure, the diagnostic
//! turns the error into a message for the caller.
//!
//! Results share memory with each other and with the notes they came from, and
//! nothing is freed on its own. Use one arena per call and free it when done
//! with the result and the diagnostic.
const std = @import("std");

const errors = @import("errors.zig");
const navigate = @import("navigate.zig");
const links = @import("links.zig");
const searching = @import("search.zig");
const changes = @import("changes.zig");
const writing = @import("write.zig");

pub const Error = errors.Error;
pub const Diagnostic = errors.Diagnostic;
pub const Store = @import("Store.zig");
pub const Vault = @import("Vault.zig");
pub const Graph = @import("Graph.zig");

pub const browse = navigate.browse;
pub const BrowseArgs = navigate.BrowseArgs;
pub const BrowseResult = navigate.BrowseResult;

pub const getNote = navigate.getNote;
pub const GetNoteArgs = navigate.GetNoteArgs;
pub const NoteResult = navigate.NoteResult;
pub const ResolvedLink = navigate.ResolvedLink;

pub const getNotes = navigate.getNotes;
pub const GetNotesArgs = navigate.GetNotesArgs;
pub const NotesResult = navigate.NotesResult;

pub const getOutline = navigate.getOutline;
pub const OutlineArgs = navigate.OutlineArgs;
pub const OutlineResult = navigate.OutlineResult;

pub const backlinks = links.backlinks;
pub const BacklinksArgs = links.BacklinksArgs;
pub const BacklinksResult = links.BacklinksResult;

pub const linkReport = links.linkReport;
pub const LinkReportArgs = links.LinkReportArgs;
pub const LinkReportResult = links.LinkReportResult;

pub const search = searching.search;
pub const SearchArgs = searching.SearchArgs;
pub const SearchResult = searching.SearchResult;

pub const searchMeta = searching.searchMeta;
pub const SearchMetaArgs = searching.SearchMetaArgs;
pub const SearchMetaResult = searching.SearchMetaResult;

pub const recentChanges = changes.recentChanges;
pub const RecentChangesArgs = changes.RecentChangesArgs;
pub const RecentChangesResult = changes.RecentChangesResult;

pub const writeNote = writing.writeNote;
pub const WriteNoteArgs = writing.WriteNoteArgs;
pub const WriteNoteResult = writing.WriteNoteResult;

pub const deleteNote = writing.deleteNote;
pub const DeleteNoteArgs = writing.DeleteNoteArgs;
pub const DeleteNoteResult = writing.DeleteNoteResult;

test {
    std.testing.refAllDecls(@This());
    _ = errors;
    _ = @import("paths.zig");
    _ = @import("times.zig");
    _ = @import("tests.zig");
    _ = @import("conformance_test.zig");
}
