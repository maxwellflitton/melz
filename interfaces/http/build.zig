const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const comb = b.dependency("comb", .{ .target = target, .optimize = optimize });

    const exe = b.addExecutable(.{
        .name = "comb-http",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "comb", .module = comb.module("comb") }},
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run comb-http").dependOn(&run_cmd.step);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    // These need paths: the suite's cases, and the binary with a vault for it.
    const options = b.addOptions();
    options.addOptionPathDirectory("cases", b.path("../../core/tests/conformance/cases"));
    options.addOptionPath("exe", exe.getEmittedBin());
    options.addOptionPathDirectory("vault", b.path("../../core/tests/fixtures/vaults/basic"));
    for ([_][]const u8{ "conformance", "e2e" }) |name| {
        const path_tests = b.addTest(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("src/{s}_test.zig", .{name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "comb", .module = comb.module("comb") }},
            }),
        });
        path_tests.root_module.addOptions("options", options);
        test_step.dependOn(&b.addRunArtifact(path_tests).step);
    }
}
