//! S2: one pipeline for every primitive, or one for each?

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const registry = b.dependency("vulkan_headers", .{}).path("registry/vk.xml");
    const vulkan = b.dependency("vulkan", .{ .registry = registry }).module("vulkan-zig");
    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "vulkan", .module = vulkan }},
    });
    module.linkSystemLibrary("vulkan", .{});
    const variants = [_]struct { name: []const u8, define: ?[]const u8 }{
        .{ .name = "single", .define = null },
        .{ .name = "compact", .define = "-DCOMPACT" },
        .{ .name = "rectangle", .define = "-DKIND=0" },
        .{ .name = "glyph", .define = "-DKIND=1" },
    };
    for (variants) |variant| for ([_][]const u8{ "vert", "frag" }) |stage| {
        const compile = b.addSystemCommand(&.{ "glslc", "--target-env=vulkan1.3", "-O" });
        if (variant.define) |define| compile.addArg(define);
        compile.addArg("-o");
        const name = b.fmt("{s}.{s}", .{ variant.name, stage });
        const output = compile.addOutputFileArg(b.fmt("{s}.spv", .{name}));
        compile.addFileArg(b.path(b.fmt("shaders/primitive.{s}", .{stage})));
        compile.addFileInput(b.path("shaders/primitive.glsl"));
        module.addAnonymousImport(name, .{ .root_source_file = output });
    };
    b.installArtifact(b.addExecutable(.{ .name = "pipeline", .root_module = module }));
}
