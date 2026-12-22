const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const gpuzi = b.dependency("gpuzi", .{ .target = target, .optimize = optimize });
    const app = b.addExecutable(.{
        .name = "hello",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi.module("gpuzi") }},
        }),
    });
    b.installArtifact(app);
    const run = b.addRunArtifact(app);
    run.setCwd(b.path("."));
    b.step("run", "Open the window").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = app.root_module });
    const run_tests = b.addRunArtifact(tests);
    run_tests.setCwd(b.path("."));
    b.step("test", "Run the tests").dependOn(&run_tests.step);
}
