//! A project that is not ours and installs the package the way anybody would.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const gpuzi = b.dependency("gpuzi", .{}).module("gpuzi");
    const consumer = b.addExecutable(.{
        .name = "counter",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = b.graph.host,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
        }),
    });
    const run = b.addRunArtifact(consumer);
    run.setCwd(b.path("."));
    run.addArg("--check");
    run.expectExitCode(0);
    b.getInstallStep().dependOn(&run.step);
}
