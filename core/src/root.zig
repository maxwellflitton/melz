//! Comb: an embedded engine for linked markdown notes, exposed through MCP.
//!
//! Each subdirectory owns one layer and has its own root.zig. Add code inside
//! the layer you are working on; this file should rarely need to change.
const std = @import("std");
const build_options = @import("build_options");

/// Storage interface and backends (memory, disk).
pub const storage = @import("storage/root.zig");
/// Note formats. Markdown is the only codec in v1.
pub const codec = @import("codec/root.zig");
/// The engine: notes, link resolution, graph, queries, writes.
pub const operations = @import("operations/root.zig");
/// JSON-RPC types and the MCP handler. One message in, one response out.
pub const mcp = @import("mcp/root.zig");

pub const version: [:0]const u8 = build_options.version ++ "";
pub const abi_version: u32 = build_options.abi_version;

test {
    std.testing.refAllDecls(@This());
}

test "version is semver-shaped" {
    _ = try std.SemanticVersion.parse(version);
}
