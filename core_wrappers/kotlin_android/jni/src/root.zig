//! The native methods of Native.kt, with the Comb engine compiled in.
//!
//! Text crosses as byte arrays of UTF-8. JNI's own string functions use
//! "modified UTF-8", which differs for NUL and for anything past U+FFFF.
//!
//! A failure becomes a Java exception, which is raised when the native method
//! returns. Nothing here can panic on what a caller passes.
const std = @import("std");
const capi = @import("capi");
const jni = @import("jni.zig");

const gpa = std.heap.smp_allocator;
const Store = @typeInfo(@typeInfo(@TypeOf(capi.comb_close)).@"fn".param_types[0].?).optional.child;
const Code = @typeInfo(@TypeOf(capi.comb_open)).@"fn".return_type.?;

/// Returns the store's address, which the other methods take.
export fn Java_io_github_maxwellflitton_comb_Native_nativeOpen(env: jni.Env, native: jni.Class, config: jni.ByteArray) callconv(.c) i64 {
    const text = bytesIn(env, native, config) orelse return 0;
    defer gpa.free(text);
    var store: ?Store = null;
    const code = capi.comb_open(text.ptr, text.len, &store);
    if (code != .COMB_OK) {
        // A failed open may still return a handle, which holds the explanation.
        defer capi.comb_close(store);
        throwLast(env, native, store, code);
        return 0;
    }
    return @bitCast(@as(u64, @intFromPtr(store)));
}

/// Returns null if there is no response.
export fn Java_io_github_maxwellflitton_comb_Native_nativeHandle(env: jni.Env, native: jni.Class, address: i64, request: jni.ByteArray) callconv(.c) ?jni.ByteArray {
    const text = bytesIn(env, native, request) orelse return null;
    defer gpa.free(text);
    const store = storeAt(address);
    var out: ?[*]u8 = null;
    var len: usize = 0;
    const code = capi.comb_handle(store, text.ptr, text.len, &out, &len);
    if (code != .COMB_OK) {
        throwLast(env, native, store, code);
        return null;
    }
    const response = out orelse return null;
    defer capi.comb_free(response, len);
    return bytesOut(env, native, response[0..len]);
}

/// The store must not be in use, or be used again.
export fn Java_io_github_maxwellflitton_comb_Native_nativeClose(_: jni.Env, _: jni.Class, address: i64) callconv(.c) void {
    capi.comb_close(storeAt(address));
}

export fn Java_io_github_maxwellflitton_comb_Native_nativeVersion(env: jni.Env, native: jni.Class) callconv(.c) ?jni.ByteArray {
    return bytesOut(env, native, std.mem.span(capi.comb_version()));
}

export fn Java_io_github_maxwellflitton_comb_Native_nativeAbiVersion(_: jni.Env, _: jni.Class) callconv(.c) i32 {
    return @bitCast(capi.comb_abi_version());
}

fn storeAt(address: i64) ?Store {
    return @ptrFromInt(@as(usize, @truncate(@as(u64, @bitCast(address)))));
}

/// Copies an array, to be freed by the caller. Null if an exception is pending.
fn bytesIn(env: jni.Env, native: jni.Class, array: jni.ByteArray) ?[]u8 {
    const len = env.*.GetArrayLength(env, array);
    const bytes = gpa.alloc(u8, @intCast(len)) catch {
        throw(env, native, .COMB_ERR_OUT_OF_MEMORY, "out of memory");
        return null;
    };
    env.*.GetByteArrayRegion(env, array, 0, len, bytes.ptr);
    return bytes;
}

/// Null if an exception is pending.
fn bytesOut(env: jni.Env, native: jni.Class, bytes: []const u8) ?jni.ByteArray {
    const len = std.math.cast(jni.Size, bytes.len) orelse {
        throw(env, native, .COMB_ERR_OUT_OF_MEMORY, "the response is too long for a Java array");
        return null;
    };
    const array = env.*.NewByteArray(env, len) orelse return null;
    env.*.SetByteArrayRegion(env, array, 0, len, bytes.ptr);
    return array;
}

/// Throws the store's explanation of a call that has just returned `code`.
fn throwLast(env: jni.Env, native: jni.Class, store: ?Store, code: Code) void {
    var out: ?[*]u8 = null;
    var len: usize = 0;
    _ = capi.comb_last_error(store, &out, &len);
    defer capi.comb_free(out, len);
    throw(env, native, code, if (out) |text| text[0..len] else "the call into libcomb failed");
}

/// Calls `Native.fail`, which throws. If that cannot be done, the exception
/// that says why is pending instead.
fn throw(env: jni.Env, native: jni.Class, code: Code, message: []const u8) void {
    const name = std.mem.span(capi.comb_strerror(@intFromEnum(code)));
    const name_array = bytesOut(env, native, name) orelse return;
    const message_array = bytesOut(env, native, message) orelse return;
    const fail = env.*.GetStaticMethodID(env, native, "fail", "(I[B[B)V") orelse return;
    env.*.CallStaticVoidMethodA(env, native, fail, &.{
        .{ .int = @intFromEnum(code) },
        .{ .object = name_array },
        .{ .object = message_array },
    });
}
