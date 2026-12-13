//! The C API. Every exported symbol is declared in include/comb.h, which is
//! also its documentation; keep the two in step and bump `abi_version` in
//! build.zig on any incompatible change.
//!
//! Nothing here may panic or return a Zig error across the C boundary.
const std = @import("std");
const builtin = @import("builtin");
const comb = @import("comb");
const Code = @import("code.zig").Code;
const Handle = @import("Handle.zig");

/// Thread-safe, and needs no libc. Tests use one that reports leaks.
const gpa = if (builtin.is_test)
    std.testing.allocator
else if (builtin.cpu.arch.isWasm())
    std.heap.wasm_allocator
else
    std.heap.smp_allocator;

/// For a Zig package that compiles this in on a target without a clock. Not part
/// of the C API.
pub const host_time = &Handle.host_time;

pub export fn comb_open(config_json: ?[*]const u8, len: usize, out: ?*?*Handle) callconv(.c) Code {
    const handle_out = out orelse return .COMB_ERR_INVALID_ARGUMENT;
    handle_out.* = null;
    const config = textIn(config_json, len) orelse return .COMB_ERR_INVALID_ARGUMENT;
    const handle = Handle.create(gpa, config) catch |err| return .fromError(err);
    handle_out.* = handle;
    return switch (handle.state) {
        .open => .COMB_OK,
        .failed => |failure| failure.code,
    };
}

pub export fn comb_close(s: ?*Handle) callconv(.c) void {
    if (s) |handle| handle.destroy(gpa);
}

pub export fn comb_handle(
    s: ?*Handle,
    req: ?[*]const u8,
    req_len: usize,
    out: ?*?[*]u8,
    out_len: ?*usize,
) callconv(.c) Code {
    clear(out, out_len);
    const handle = s orelse return .COMB_ERR_INVALID_ARGUMENT;
    switch (handle.state) {
        .open => {},
        .failed => |failure| return failure.code,
    }
    if (out == null or out_len == null)
        return handle.fail(.COMB_ERR_INVALID_ARGUMENT, "comb_handle: out and out_len must not be NULL");
    const request = textIn(req, req_len) orelse
        return handle.fail(.COMB_ERR_INVALID_ARGUMENT, "comb_handle: req is NULL but req_len is not 0");

    const response = handle.call(gpa, request) catch |err| return handle.fail(.fromError(err), switch (err) {
        error.OutOfMemory => "out of memory; if the message was a write, it may have been carried out",
        error.Canceled => "canceled",
    });
    if (response) |text| {
        out.?.* = text.ptr;
        out_len.?.* = text.len;
    }
    return .COMB_OK;
}

pub export fn comb_free(buf: ?[*]u8, len: usize) callconv(.c) void {
    const text = buf orelse return;
    // The length is wrong. Leaking is better than corrupting the heap.
    if (text[len] != 0) return;
    gpa.free(text[0 .. len + 1]);
}

pub export fn comb_version() callconv(.c) [*:0]const u8 {
    return comb.version.ptr;
}

pub export fn comb_abi_version() callconv(.c) u32 {
    return comb.abi_version;
}

pub export fn comb_strerror(code: c_int) callconv(.c) [*:0]const u8 {
    return Code.name(code).ptr;
}

pub export fn comb_last_error(s: ?*Handle, out: ?*?[*]u8, out_len: ?*usize) callconv(.c) Code {
    clear(out, out_len);
    const handle = s orelse return .COMB_ERR_INVALID_ARGUMENT;
    if (out == null or out_len == null) return .COMB_ERR_INVALID_ARGUMENT;
    const message = handle.lastError() orelse return .COMB_OK;
    const text = gpa.dupeSentinel(u8, message, 0) catch return .COMB_ERR_OUT_OF_MEMORY;
    out.?.* = text.ptr;
    out_len.?.* = text.len;
    return .COMB_OK;
}

/// Null if the pointer is NULL and the length is not 0.
fn textIn(ptr: ?[*]const u8, len: usize) ?[]const u8 {
    if (ptr) |bytes| return bytes[0..len];
    return if (len == 0) "" else null;
}

fn clear(out: ?*?[*]u8, out_len: ?*usize) void {
    if (out) |ptr| ptr.* = null;
    if (out_len) |ptr| ptr.* = 0;
}

test {
    _ = @import("code.zig");
    _ = @import("tests.zig");
}
