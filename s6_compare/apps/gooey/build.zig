const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const gooey = b.dependency("gooey", .{ .target = target, .optimize = optimize });
    const color = b.createModule(.{ .root_source_file = b.path("src/color.zig"), .target = target });
    const data = b.createModule(.{
        .root_source_file = b.path("src/data.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "gpuzi", .module = color }},
    });
    const exe = b.addExecutable(.{
        .name = "gooey-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "gooey", .module = gooey.module("gooey") },
                .{ .name = "gooey-components", .module = gooey.module("gooey-components") },
                .{ .name = "data", .module = data },
            },
        }),
    });
    b.installArtifact(exe);
}
