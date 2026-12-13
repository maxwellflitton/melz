const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const core = b.dependency("comb", .{ .target = target, .optimize = optimize });

    // The C API's source, compiled in. The core does not offer it as a module,
    // and its two libraries share one name, so neither can be asked for by name.
    const capi = b.createModule(.{
        .root_source_file = core.path("src/capi/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "comb", .module = core.module("comb") }},
    });

    const addon = b.addLibrary(.{
        // Not "comb": loaders match libraries by this name, and would take the
        // addon for libcomb if something else in the process wants that.
        .name = "comb_node",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/addon.zig"),
            .target = target,
            .optimize = optimize,
            // On Linux, debug information is most of the file.
            .strip = optimize != .debug,
            .imports = &.{.{ .name = "capi", .module = capi }},
        }),
        .win32_module_definition = b.addWriteFiles().add("addon.def",
            \\EXPORTS
            \\  napi_register_module_v1
            \\
        ),
    });
    if (target.result.os.tag == .windows) addon.dll_export_fns = false;
    // The Node-API functions are in the program that loads the addon. Linux and
    // macOS look them up then; Windows cannot, so napi.zig asks for them itself.
    addon.linker_allow_shlib_undefined = true;

    b.getInstallStep().dependOn(&b.addInstallFile(addon.getEmittedBin(), "comb.node").step);
}
