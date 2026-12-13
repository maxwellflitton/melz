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

    const lib = b.addLibrary(.{
        .name = "comb_jni",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            // Debug information is most of the file.
            .strip = optimize != .debug,
            .imports = &.{.{ .name = "capi", .module = capi }},
        }),
    });
    // Otherwise the C API that is compiled in would be exported as well.
    if (target.result.ofmt == .elf) lib.setVersionScript(b.addWriteFiles().add("exports.map",
        \\{ global: Java_*; local: *; };
        \\
    ));
    if (target.result.abi.isAndroid()) {
        // Devices may have 16 KB pages, and Google Play requires support for
        // them. Zig's default for x86_64 is 4 KB.
        lib.link_z_max_page_size = 16 * 1024;
        lib.root_module.addObjectFile(androidLibc(b, target).getEmittedBin());
    }
    b.installArtifact(lib);
}

/// A stand-in for Android's libc.so, to link against without the NDK. The same
/// as in core/build.zig, which explains it and does not offer it to others.
fn androidLibc(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const source = b.addWriteFiles().add("libc.zig",
        \\export fn getauxval(_: usize) callconv(.c) usize {
        \\    return 0;
        \\}
        \\export fn __tls_get_addr(_: *anyopaque) callconv(.c) ?*anyopaque {
        \\    return null;
        \\}
        \\
    );
    return b.addLibrary(.{
        .name = "c",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = .small,
        }),
    });
}
