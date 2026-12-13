const std = @import("std");

pub fn build(b: *std.Build) void {
    // Freestanding, so that the module imports nothing and loads anywhere.
    const target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const optimize = b.standardOptimizeOption(.{});

    const core = b.dependency("comb", .{ .target = target, .optimize = optimize });

    // The C API's source, compiled in. The core does not offer it as a module,
    // and its own build makes a shared library, which WASM does not have.
    const capi = b.createModule(.{
        .root_source_file = core.path("src/capi/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "comb", .module = core.module("comb") }},
    });

    const root = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .imports = &.{.{ .name = "capi", .module = capi }},
    });
    // By name, because `rdynamic` would export the linker's stack pointer too.
    root.export_symbol_names = &.{
        "comb_open",    "comb_close",       "comb_handle",   "comb_free",
        "comb_version", "comb_abi_version", "comb_strerror", "comb_last_error",
        "comb_alloc",   "comb_set_time",
    };

    const exe = b.addExecutable(.{ .name = "comb", .root_module = root });
    // A library of functions, with no main.
    exe.entry = .disabled;

    b.getInstallStep().dependOn(&b.addInstallFile(exe.getEmittedBin(), "comb.wasm").step);
}
