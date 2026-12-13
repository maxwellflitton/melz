const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const comb = b.dependency("comb", .{ .target = target, .optimize = optimize });

    const exe = b.addExecutable(.{
        .name = "comb-stdio",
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
    b.step("run", "Run comb-stdio").dependOn(&run_cmd.step);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    // Spawns the binary, so it needs to know where that and a vault are.
    const options = b.addOptions();
    options.addOptionPath("exe", exe.getEmittedBin());
    options.addOptionPathDirectory("vault", b.path("../../core/tests/fixtures/vaults/basic"));
    const e2e_tests = b.addTest(.{
        .name = "e2e",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/e2e_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "comb", .module = comb.module("comb") }},
        }),
    });
    e2e_tests.root_module.addOptions("options", options);
    test_step.dependOn(&b.addRunArtifact(e2e_tests).step);
}
