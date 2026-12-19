//! What does shaping and drawing text cost, with the libraries of the system?

const std = @import("std");

pub fn build(b: *std.Build) void {
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = b.graph.host,
        .optimize = .fast,
    });
    headers.linkSystemLibrary("harfbuzz", .{});
    headers.linkSystemLibrary("freetype2", .{});
    headers.linkSystemLibrary("fontconfig", .{});
    const measure = b.addExecutable(.{
        .name = "text-cost",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/measure.zig"),
            .target = b.graph.host,
            .optimize = .fast,
            .link_libc = true,
            .imports = &.{.{ .name = "c", .module = headers.createModule() }},
        }),
    });
    measure.root_module.linkSystemLibrary("harfbuzz", .{});
    measure.root_module.linkSystemLibrary("freetype2", .{});
    measure.root_module.linkSystemLibrary("fontconfig", .{});
    const run = b.addRunArtifact(measure);
    run.has_side_effects = true;
    b.step("run", "Measure and print the table").dependOn(&run.step);
}
