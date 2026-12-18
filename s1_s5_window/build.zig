//! S5: do the binding generators work with Zig 0.17.1? S1: does a resizing window stay clean?

const std = @import("std");
const Scanner = @import("wayland").Scanner;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const scanner = Scanner.create(b, .{});
    scanner.addSystemProtocol("stable/xdg-shell/xdg-shell.xml");
    scanner.addSystemProtocol("stable/viewporter/viewporter.xml");
    scanner.addSystemProtocol("stable/presentation-time/presentation-time.xml");
    scanner.addSystemProtocol("staging/fractional-scale/fractional-scale-v1.xml");
    scanner.generate("wl_compositor", 5);
    scanner.generate("wl_output", 1);
    scanner.generate("xdg_wm_base", 3);
    scanner.generate("wp_viewporter", 1);
    scanner.generate("wp_presentation", 1);
    scanner.generate("wp_fractional_scale_manager_v1", 1);
    const wayland = b.createModule(.{
        .root_source_file = scanner.result,
        .target = target,
        .optimize = optimize,
    });

    const globals = b.addExecutable(.{
        .name = "globals",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/globals.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "wayland", .module = wayland }},
        }),
    });
    globals.root_module.linkSystemLibrary("wayland-client", .{});
    b.installArtifact(globals);

    const registry = b.dependency("vulkan_headers", .{}).path("registry/vk.xml");
    const vulkan = b.dependency("vulkan", .{ .registry = registry }).module("vulkan-zig");
    const window = b.addExecutable(.{
        .name = "window",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "wayland", .module = wayland },
                .{ .name = "vulkan", .module = vulkan },
            },
        }),
    });
    window.root_module.linkSystemLibrary("wayland-client", .{});
    window.root_module.linkSystemLibrary("vulkan", .{});
    for ([_][]const u8{ "quad.vert", "quad.frag" }) |name| {
        const compile = b.addSystemCommand(&.{ "glslc", "--target-env=vulkan1.3", "-O", "-o" });
        const output = compile.addOutputFileArg(b.fmt("{s}.spv", .{name}));
        compile.addFileArg(b.path(b.fmt("shaders/{s}", .{name})));
        window.root_module.addAnonymousImport(name, .{ .root_source_file = output });
    }
    b.installArtifact(window);
}
