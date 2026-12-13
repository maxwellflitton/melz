const std = @import("std");

const manifest = @import("build.zig.zon");

/// Bumped whenever the C API in include/comb.h changes incompatibly.
/// Wrappers compare this with the value they were written against.
const abi_version: u32 = 1;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const options = b.addOptions();
    options.addOption([]const u8, "version", manifest.version);
    options.addOption(u32, "abi_version", abi_version);

    // The engine as a Zig module. interfaces/* import this by path dependency.
    const mod = b.addModule("comb", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        // The static library ends up in other people's shared libraries and
        // position-independent programs, which is what Rust makes on Linux.
        .pic = true,
    });
    mod.addOptions("build_options", options);
    // The tool definitions, embedded by src/mcp/tools.zig.
    for ([_][]const u8{ "tools.json", "tools.read_only.json" }) |name| {
        mod.addAnonymousImport(name, .{
            .root_source_file = b.path(b.fmt("tests/conformance/{s}", .{name})),
        });
    }

    // The C API, built twice: libcomb.a and libcomb.{so,dylib} or comb.dll.
    const static_lib = addCapi(b, mod, .static);
    const shared_lib = addCapi(b, mod, .dynamic);

    const windows = target.result.os.tag == .windows;
    // A DLL comes with an import library called comb.lib, so on Windows the
    // static library needs another name.
    b.getInstallStep().dependOn(&b.addInstallArtifact(static_lib, .{
        .dest_sub_path = if (windows) "comb_static.lib" else null,
    }).step);
    // Linking a dylib for iOS takes Apple's SDK, which a Linux machine does not
    // have. Apps use the static library, packaged as an XCFramework.
    if (target.result.os.tag != .ios) b.installArtifact(shared_lib);
    b.installFile("include/comb.h", "include/comb.h");
    const pc = b.addWriteFiles().add("comb.pc", b.fmt(
        \\prefix=${{pcfiledir}}/../..
        \\libdir=${{prefix}}/lib
        \\includedir=${{prefix}}/include
        \\
        \\Name: comb
        \\Description: Embedded engine for linked markdown notes, exposed through MCP
        \\Version: {s}
        \\Cflags: -I${{includedir}}
        \\Libs: -L${{libdir}} -lcomb
        \\
    , .{manifest.version}));
    b.getInstallStep().dependOn(&b.addInstallLibFile(pc, "pkgconfig/comb.pc").step);

    const test_step = b.step("test", "Run all core tests");

    const mod_tests = b.addTest(.{ .root_module = mod });
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);

    const capi_tests = b.addTest(.{ .root_module = capiModule(b, mod) });
    capi_tests.root_module.addAnonymousImport("comb.h", .{ .root_source_file = b.path("include/comb.h") });
    test_step.dependOn(&b.addRunArtifact(capi_tests).step);

    // The C program in tests/capi, once against each kind of library.
    for ([_]*std.Build.Step.Compile{ static_lib, shared_lib }) |lib| {
        const exe = b.addExecutable(.{
            .name = b.fmt("capi-test-{t}", .{lib.linkage.?}),
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        exe.root_module.addCSourceFiles(.{
            .root = b.path("tests/capi"),
            .files = &.{ "main.c", "json.c" },
            .flags = &.{ "-std=gnu11", "-Wall", "-Wextra", "-Werror", "-pedantic" },
        });
        exe.root_module.addIncludePath(b.path("include"));
        exe.root_module.linkLibrary(lib);
        const run = b.addRunArtifact(exe);
        run.addDirectoryArg(b.path("tests/conformance/cases"));
        run.expectExitCode(0);
        test_step.dependOn(&run.step);
    }
}

fn capiModule(b: *std.Build, mod: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/capi/root.zig"),
        .target = mod.resolved_target,
        .optimize = mod.optimize,
        .pic = true,
        .imports = &.{.{ .name = "comb", .module = mod }},
    });
}

fn addCapi(b: *std.Build, mod: *std.Build.Module, linkage: std.builtin.LinkMode) *std.Build.Step.Compile {
    const target = mod.resolved_target.?.result;
    const windows_exports = b.addWriteFiles().add("comb.def",
        \\EXPORTS
        \\  comb_open
        \\  comb_close
        \\  comb_handle
        \\  comb_free
        \\  comb_version
        \\  comb_abi_version
        \\  comb_strerror
        \\  comb_last_error
        \\
    );
    const lib = b.addLibrary(.{
        .name = "comb",
        .linkage = linkage,
        .root_module = capiModule(b, mod),
        .win32_module_definition = windows_exports,
    });
    // A DLL would otherwise export the start-up symbols of Zig's runtime too.
    if (target.os.tag == .windows) lib.dll_export_fns = false;
    // Whoever links the static library may use a compiler other than Zig, which
    // does not have these.
    lib.bundle_compiler_rt = true;
    // Found next to whatever loads it, through that binary's rpath. ELF gets the
    // matching soname, libcomb.so, by default.
    if (linkage == .dynamic and target.os.tag.isDarwin())
        lib.install_name = "@rpath/libcomb.dylib";
    // As a file, because `linkLibrary` would add an rpath into the build cache.
    if (linkage == .dynamic and target.abi.isAndroid())
        lib.root_module.addObjectFile(androidLibc(b, mod).getEmittedBin());
    return lib;
}

/// A stand-in for Android's libc.so, to link against without the NDK.
///
/// Zig's standard library uses two symbols of the platform's libc even when it
/// does not link one. Other systems find them because the host program has
/// loaded libc; Android only looks in libraries that are declared as needed.
/// Linking this declares `libc.so`. It is not installed: the device has its own.
fn androidLibc(b: *std.Build, mod: *std.Build.Module) *std.Build.Step.Compile {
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
            .target = mod.resolved_target,
            .optimize = .small,
        }),
    });
}
