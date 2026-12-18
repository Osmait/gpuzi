//! A project that is not ours and installs the package the way anybody would.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const trazo = b.dependency("trazo", .{}).module("trazo");
    const consumer = b.addExecutable(.{
        .name = "consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = b.graph.host,
            .imports = &.{.{ .name = "trazo", .module = trazo }},
        }),
    });
    const run = b.addRunArtifact(consumer);
    run.expectExitCode(0);
    b.getInstallStep().dependOn(&run.step);
}
