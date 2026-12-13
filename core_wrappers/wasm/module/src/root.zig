//! comb.wasm: the C API of comb.h, and the two things that a host which shares
//! neither memory nor a clock with it needs besides.
const std = @import("std");
const capi = @import("capi");

comptime {
    // Its functions are exported by being compiled in.
    _ = capi;
}

/// Memory for `len` bytes of text to pass in, or null if there is none left.
/// Release it with `comb_free` and the same length.
export fn comb_alloc(len: usize) ?[*]u8 {
    // `comb_free` expects what the C API returns: a NUL after the text, and the
    // allocator that capi/root.zig uses on WASM.
    const text = std.heap.wasm_allocator.allocSentinel(u8, len, 0) catch return null;
    return text.ptr;
}

/// Sets the engine's clock, in milliseconds since the Unix epoch. It stands still
/// until the next call. A time given as `24h` counts back from it.
export fn comb_set_time(milliseconds: f64) void {
    // Also refuses NaN. The limit is JavaScript's for a Date.
    if (!(@abs(milliseconds) <= 8.64e15)) return;
    const ms: i64 = @trunc(milliseconds);
    capi.host_time.* = ms *| std.time.ns_per_ms;
}
