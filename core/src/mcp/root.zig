//! JSON-RPC 2.0 types and the MCP handler. Knows nothing about transports.
//!
//!     var diagnostic: mcp.Diagnostic = .{};
//!     const config: mcp.Config = try .parse(arena, config_json, &diagnostic);
//!     const store: *mcp.Store = try .open(io, gpa, arena, config, &diagnostic);
//!     defer store.close(io);
//!     if (try mcp.handle(store, io, gpa, request)) |response| {
//!         defer gpa.free(response);
//!     }
const std = @import("std");

/// JSON-RPC 2.0 messages: parse one, serialise one response.
pub const jsonrpc = @import("jsonrpc.zig");

/// What a caller opens. Its file documents the config.
pub const Store = @import("Store.zig");
pub const Config = Store.Config;
pub const OpenError = Store.OpenError;
pub const Diagnostic = Store.Diagnostic;

const handler = @import("handler.zig");
pub const handle = handler.handle;
pub const HandleError = handler.HandleError;
pub const protocol_versions = handler.protocol_versions;

test {
    std.testing.refAllDecls(@This());
    _ = @import("tools.zig");
    _ = @import("tests.zig");
    _ = @import("conformance_test.zig");
}
