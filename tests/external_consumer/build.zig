//! A project that is not ours and installs the package the way anybody would.

const std = @import("std");

/// What the module needs made: the bindings of Wayland and the tool that writes them, the headers
/// of two layers, three shaders and the version. A Mac needs less.
const module_steps_max = 8;

pub fn build(b: *std.Build) void {
    const dependency = b.dependency("gpuzi", .{});
    check_only_module(dependency.builder);
    const gpuzi = dependency.module("gpuzi");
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

/// Not something that an app does. Whoever writes one waits for all that gpuzi prepares each time
/// that an option changes, so its own examples and checks must not be there.
fn check_only_module(gpuzi: *std.Build) void {
    for (gpuzi.top_level_steps.keys()) |name| {
        // Every package has these two.
        if (std.mem.eql(u8, name, "install") or std.mem.eql(u8, name, "uninstall")) continue;
        std.process.fatal("gpuzi makes its own step {s} inside the build of an app", .{name});
    }
    // Those without a name of their own are known by the files that they make.
    var count: u32 = 0;
    for (gpuzi.graph.generated_files.items) |step| count += @intFromBool(step.owner == gpuzi);
    if (count <= module_steps_max) return;
    std.process.fatal(
        "gpuzi makes {d} files inside the build of an app, and its module needs {d}",
        .{ count, module_steps_max },
    );
}
