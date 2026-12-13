//! Node addon with the Comb engine compiled in.
//!
//! The functions mirror the C API and report failures as codes. src/store.js
//! turns those into exceptions, the same way for Node, Bun and Deno.
const std = @import("std");
const capi = @import("capi");
const napi = @import("napi.zig");
const api = &napi.api;

const gpa = std.heap.smp_allocator;
const Store = @typeInfo(@typeInfo(@TypeOf(capi.comb_close)).@"fn".param_types[0].?).optional.child;
const Error = error{ OutOfMemory, NodeApi };

export fn napi_register_module_v1(env: napi.Env, exports: napi.Value) callconv(.c) ?napi.Value {
    if (!napi.load()) return null;
    inline for (@typeInfo(functions).@"struct".decl_names) |name| {
        var function: napi.Value = undefined;
        check(api.napi_create_function(env, name.ptr, name.len, callback(@field(functions, name)), null, &function)) catch return null;
        check(api.napi_set_named_property(env, exports, name, function)) catch return null;
    }
    return exports;
}

/// What the addon exports.
const functions = struct {
    /// (config) -> [code, handle or null]. Close the handle whatever the code.
    pub fn open(env: napi.Env, args: [2]napi.Value) Error!napi.Value {
        const config = try textArg(env, args[0]);
        defer gpa.free(config);
        var store: ?Store = null;
        const code = capi.comb_open(config.ptr, config.len, &store);
        errdefer capi.comb_close(store);
        const result = if (store) |pointer| try external(env, pointer) else try nullValue(env);
        return pair(env, @intFromEnum(code), result);
    }

    /// (handle, request) -> [code, response or null]
    pub fn handle(env: napi.Env, args: [2]napi.Value) Error!napi.Value {
        const store = try storeArg(env, args[0]);
        const request = try textArg(env, args[1]);
        defer gpa.free(request);
        var out: ?[*]u8 = null;
        var len: usize = 0;
        const code = capi.comb_handle(store, request.ptr, request.len, &out, &len);
        defer capi.comb_free(out, len);
        return pair(env, @intFromEnum(code), try textOrNull(env, out, len));
    }

    /// (handle) -> null. The handle must not be used again.
    pub fn close(env: napi.Env, args: [2]napi.Value) Error!napi.Value {
        capi.comb_close(try storeArg(env, args[0]));
        return nullValue(env);
    }

    /// (handle) -> message or null
    pub fn lastError(env: napi.Env, args: [2]napi.Value) Error!napi.Value {
        var out: ?[*]u8 = null;
        var len: usize = 0;
        _ = capi.comb_last_error(try storeArg(env, args[0]), &out, &len);
        defer capi.comb_free(out, len);
        return textOrNull(env, out, len);
    }

    /// (code) -> its name in comb.h
    pub fn strerror(env: napi.Env, args: [2]napi.Value) Error!napi.Value {
        var code: i32 = undefined;
        try check(api.napi_get_value_int32(env, args[0], &code));
        return string(env, capi.comb_strerror(code), napi.auto_length);
    }

    pub fn version(env: napi.Env, _: [2]napi.Value) Error!napi.Value {
        return string(env, capi.comb_version(), napi.auto_length);
    }

    pub fn abiVersion(env: napi.Env, _: [2]napi.Value) Error!napi.Value {
        var result: napi.Value = undefined;
        try check(api.napi_create_uint32(env, capi.comb_abi_version(), &result));
        return result;
    }
};

/// Missing arguments arrive as `undefined`. Errors become JavaScript exceptions.
fn callback(comptime function: fn (napi.Env, [2]napi.Value) Error!napi.Value) napi.Callback {
    return struct {
        fn call(env: napi.Env, info: napi.CallbackInfo) callconv(.c) ?napi.Value {
            return run(env, info) catch |err| {
                // Does nothing if an exception is already on its way.
                _ = api.napi_throw_error(env, null, switch (err) {
                    error.OutOfMemory => "comb: out of memory",
                    error.NodeApi => "comb: a Node-API call failed",
                });
                return null;
            };
        }

        fn run(env: napi.Env, info: napi.CallbackInfo) Error!napi.Value {
            var args: [2]napi.Value = undefined;
            var count: usize = args.len;
            try check(api.napi_get_cb_info(env, info, &count, &args, null, null));
            return function(env, args);
        }
    }.call;
}

fn check(status: napi.Status) Error!void {
    if (status != .ok) return error.NodeApi;
}

/// The caller frees the result.
fn textArg(env: napi.Env, value: napi.Value) Error![]u8 {
    var len: usize = undefined;
    try check(api.napi_get_value_string_utf8(env, value, null, 0, &len));
    // Node writes a NUL after the text.
    const buffer = try gpa.alloc(u8, len + 1);
    errdefer gpa.free(buffer);
    try check(api.napi_get_value_string_utf8(env, value, buffer.ptr, buffer.len, &len));
    return gpa.realloc(buffer, len);
}

fn storeArg(env: napi.Env, value: napi.Value) Error!Store {
    var pointer: ?*anyopaque = null;
    try check(api.napi_get_value_external(env, value, &pointer));
    return @ptrCast(@alignCast(pointer orelse return error.NodeApi));
}

fn external(env: napi.Env, store: Store) Error!napi.Value {
    var result: napi.Value = undefined;
    try check(api.napi_create_external(env, store, null, null, &result));
    return result;
}

fn string(env: napi.Env, text: [*]const u8, len: usize) Error!napi.Value {
    var result: napi.Value = undefined;
    try check(api.napi_create_string_utf8(env, text, len, &result));
    return result;
}

fn textOrNull(env: napi.Env, text: ?[*]const u8, len: usize) Error!napi.Value {
    return if (text) |bytes| string(env, bytes, len) else nullValue(env);
}

fn nullValue(env: napi.Env) Error!napi.Value {
    var result: napi.Value = undefined;
    try check(api.napi_get_null(env, &result));
    return result;
}

fn pair(env: napi.Env, code: i32, second: napi.Value) Error!napi.Value {
    var first: napi.Value = undefined;
    try check(api.napi_create_int32(env, code, &first));
    var result: napi.Value = undefined;
    try check(api.napi_create_array_with_length(env, 2, &result));
    try check(api.napi_set_element(env, result, 0, first));
    try check(api.napi_set_element(env, result, 1, second));
    return result;
}
