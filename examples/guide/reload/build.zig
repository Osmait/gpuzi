const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const options = .{ .target = target, .optimize = optimize };
    const gpuzi = b.dependency("gpuzi", options).module("gpuzi");
    const app = b.addExecutable(.{
        .name = "reload",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
        }),
    });
    b.installArtifact(app);
    const run = b.addRunArtifact(app);
    // The path of the library in `main` starts here.
    run.setCwd(b.path("."));
    b.step("run", "Open the window").dependOn(&run.step);

    // Only a debug build loads its code again.
    if (optimize == .debug) {
        const code = b.addLibrary(.{
            .name = "views",
            .linkage = .dynamic,
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/code.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
            }),
        });
        const install = b.addInstallArtifact(code, .{});
        b.step("code", "Compile the views for a window that is open").dependOn(&install.step);
        // Its folder has to be there before the app starts.
        run.step.dependOn(&install.step);
    }
}
