const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dvui = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 });
    const color = b.createModule(.{ .root_source_file = b.path("src/color.zig"), .target = target });
    const data = b.createModule(.{
        .root_source_file = b.path("src/data.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "gpuzi", .module = color }},
    });
    const exe = b.addExecutable(.{
        .name = "dvui-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "dvui", .module = dvui.module("dvui_sdl3") },
                .{ .name = "sdl-backend", .module = dvui.module("sdl3") },
                .{ .name = "data", .module = data },
            },
        }),
    });
    exe.root_module.linkSystemLibrary("fontconfig", .{});
    b.installArtifact(exe);
}
