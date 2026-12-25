//! A project that is not ours and installs the package the way anybody would.

const std = @import("std");
const gpuzi_build = @import("gpuzi");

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
    add_package(b, dependency, consumer);
}

/// Packs the program, and looks at what came out as a person who unpacks it would find it.
fn add_package(
    b: *std.Build,
    gpuzi: *std.Build.Dependency,
    consumer: *std.Build.Step.Compile,
) void {
    const step = b.step("bundle", "Make what a person installs");
    gpuzi_build.add_bundle(b, gpuzi, step, .{
        .program = consumer,
        .id = "org.example.counter",
        .name = "Counter",
        .version = "1.2.0",
        .icon = b.path("src/icon.png"),
        .links = &.{"counter"},
        .files = &.{.{ .name = "Count", .extension = "count", .mime = "text/plain" }},
    });
    b.getInstallStep().dependOn(step);
    if (b.graph.host.result.os.tag != .linux) return;
    // Whoever gets only the archive can run what is in it.
    const run = b.addSystemCommand(&.{
        "sh", "-ec",
        \\tar -xzf zig-out/counter-1.2.0.tar.gz -C "$1"
        \\cd "$1/counter-1.2.0"
        \\test -f share/icons/hicolor/128x128/apps/org.example.counter.png
        \\grep -qx 'Exec=counter %U' share/applications/org.example.counter.desktop
        \\exec bin/counter --check
        ,
        "sh",
    });
    run.setCwd(b.path("."));
    _ = run.addOutputDirectoryArg("unpacked");
    run.step.dependOn(step);
    run.has_side_effects = true;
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
