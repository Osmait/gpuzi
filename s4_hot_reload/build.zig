//! S4: do stored handlers survive reloading the code?

const std = @import("std");

pub fn build(b: *std.Build) void {
    const contract = b.createModule(.{
        .root_source_file = b.path("src/contract.zig"),
        .target = b.graph.host,
        .optimize = .fast,
    });
    const host = b.addExecutable(.{
        .name = "host",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/host.zig"),
            .target = b.graph.host,
            .optimize = .fast,
            // The loader of libc is the one that frees libraries.
            .link_libc = true,
            .imports = &.{.{ .name = "contract", .module = contract }},
        }),
    });
    const run = b.addRunArtifact(host);
    run.setCwd(b.path("."));
    run.addArgs(&.{ b.graph.zig_exe, "src", ".zig-cache/s4" });
    run.has_side_effects = true;
    b.step("run", "Change, compile and load the view, and print the verdict").dependOn(&run.step);
}
