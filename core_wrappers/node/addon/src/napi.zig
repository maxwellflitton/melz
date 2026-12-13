//! The few Node-API functions the addon calls, declared by hand from Node's
//! `js_native_api.h`. All of them have been there since Node-API version 1.
const std = @import("std");
const builtin = @import("builtin");

pub const Env = *opaque {};
pub const Value = *opaque {};
pub const CallbackInfo = *opaque {};
pub const Callback = *const fn (Env, CallbackInfo) callconv(.c) ?Value;

/// `napi_status`. Anything but `ok` is a failure.
pub const Status = enum(c_int) { ok = 0, _ };

/// For functions that take text with its length: the text ends with a NUL.
pub const auto_length = std.math.maxInt(usize);

const Functions = struct {
    napi_create_function: *const fn (Env, ?[*]const u8, usize, Callback, ?*anyopaque, *Value) callconv(.c) Status,
    napi_set_named_property: *const fn (Env, Value, [*:0]const u8, Value) callconv(.c) Status,
    napi_get_cb_info: *const fn (Env, CallbackInfo, *usize, [*]Value, ?*Value, ?*?*anyopaque) callconv(.c) Status,
    napi_get_value_string_utf8: *const fn (Env, Value, ?[*]u8, usize, *usize) callconv(.c) Status,
    napi_get_value_int32: *const fn (Env, Value, *i32) callconv(.c) Status,
    napi_get_value_external: *const fn (Env, Value, *?*anyopaque) callconv(.c) Status,
    napi_create_string_utf8: *const fn (Env, [*]const u8, usize, *Value) callconv(.c) Status,
    napi_create_int32: *const fn (Env, i32, *Value) callconv(.c) Status,
    napi_create_uint32: *const fn (Env, u32, *Value) callconv(.c) Status,
    napi_create_external: *const fn (Env, ?*anyopaque, ?*const anyopaque, ?*anyopaque, *Value) callconv(.c) Status,
    napi_create_array_with_length: *const fn (Env, usize, *Value) callconv(.c) Status,
    napi_set_element: *const fn (Env, Value, u32, Value) callconv(.c) Status,
    napi_get_null: *const fn (Env, *Value) callconv(.c) Status,
    napi_throw_error: *const fn (Env, ?[*:0]const u8, [*:0]const u8) callconv(.c) Status,
};

/// Filled by `load`. Every Node environment in the process stores the same
/// addresses, so loading twice is harmless.
pub var api: Functions = undefined;

/// False if the program is not one that offers Node-API.
pub fn load() bool {
    inline for (@typeInfo(Functions).@"struct".field_names, @typeInfo(Functions).@"struct".field_types) |name, Fn| {
        @field(api, name) = if (builtin.os.tag == .windows)
            // Linking would take an import library, and would tie the addon to a
            // program called node.exe, which Electron for one is not.
            @ptrCast(@alignCast(GetProcAddress(GetModuleHandleW(null), name) orelse return false))
        else
            @extern(Fn, .{ .name = name });
    }
    return true;
}

extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: ?*anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
