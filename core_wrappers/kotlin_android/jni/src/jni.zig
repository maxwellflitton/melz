//! The few JNI functions the shim calls, declared by hand from the function
//! table in the JNI specification. Translating `jni.h` instead would make every
//! build need a JDK, for a table whose layout has never changed.
const std = @import("std");

pub const Env = *const *const Functions;
pub const Class = *opaque {};
pub const ByteArray = *opaque {};
pub const MethodId = *opaque {};
/// `jsize`
pub const Size = i32;

/// `jvalue`
pub const Value = extern union {
    int: i32,
    object: ?*anyopaque,
    /// Makes the union 8 bytes on 32-bit machines too.
    long: i64,
};

/// `struct JNINativeInterface_`. The numbers are the indexes in the table.
const Functions = extern struct {
    before_113: [113]*const anyopaque,
    GetStaticMethodID: *const fn (Env, Class, name: [*:0]const u8, signature: [*:0]const u8) callconv(.c) ?MethodId,
    before_143: [143 - 114]*const anyopaque,
    CallStaticVoidMethodA: *const fn (Env, Class, MethodId, [*]const Value) callconv(.c) void,
    before_171: [171 - 144]*const anyopaque,
    GetArrayLength: *const fn (Env, ByteArray) callconv(.c) Size,
    before_176: [176 - 172]*const anyopaque,
    NewByteArray: *const fn (Env, Size) callconv(.c) ?ByteArray,
    before_200: [200 - 177]*const anyopaque,
    GetByteArrayRegion: *const fn (Env, ByteArray, start: Size, len: Size, [*]u8) callconv(.c) void,
    before_208: [208 - 201]*const anyopaque,
    SetByteArrayRegion: *const fn (Env, ByteArray, start: Size, len: Size, [*]const u8) callconv(.c) void,
};

comptime {
    for (.{
        .{ "GetStaticMethodID", 113 },
        .{ "CallStaticVoidMethodA", 143 },
        .{ "GetArrayLength", 171 },
        .{ "NewByteArray", 176 },
        .{ "GetByteArrayRegion", 200 },
        .{ "SetByteArrayRegion", 208 },
    }) |entry| std.debug.assert(@offsetOf(Functions, entry[0]) == entry[1] * @sizeOf(usize));
}
