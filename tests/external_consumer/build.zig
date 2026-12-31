//! A project that is not ours and installs the package the way anybody would.

const std = @import("std");
const gpuzi_build = @import("gpuzi");

/// What the module needs made: the bindings of Wayland and the tool that writes them, the headers
/// of two layers, seven shaders and the version. A Mac needs less.
const module_steps_max = 12;

pub fn build(b: *std.Build) void {
    // Only for whoever has a certificate of Apple: `zig build bundle -Dnotary=NAME`, or with an
    // empty name to sign without sending it.
    const notary = b.option([]const u8, "notary", "Sign it for other Macs");
    const target = b.standardTargetOptions(.{});
    const dependency = b.dependency("gpuzi", .{
        .target = target,
        // Other Macs have neither FreeType nor HarfBuzz.
        .own_libraries = notary != null,
    });
    check_only_module(dependency.builder);
    const gpuzi = dependency.module("gpuzi");
    const consumer = b.addExecutable(.{
        .name = "counter",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
        }),
    });
    const run = b.addRunArtifact(consumer);
    run.setCwd(b.path("."));
    run.addArg("--check");
    run.expectExitCode(0);
    b.getInstallStep().dependOn(&run.step);
    add_package(b, dependency, consumer, notary);
}

/// Packs the program, and looks at what came out as a person who unpacks it would find it.
fn add_package(
    b: *std.Build,
    gpuzi: *std.Build.Dependency,
    consumer: *std.Build.Step.Compile,
    notary: ?[]const u8,
) void {
    const runtime = stand_in_runtime(b);
    const mac_signature: ?gpuzi_build.Bundle.MacSignature =
        if (notary) |profile|
            .{ .notary_profile = if (profile.len > 0) profile else null }
        else
            null;
    const step = b.step("bundle", "Make what a person installs");
    gpuzi_build.add_bundle(b, gpuzi, step, .{
        .program = consumer,
        .id = "org.example.counter",
        .name = "Counter",
        .version = "1.2.0",
        .icon = b.path("src/icon.png"),
        .links = &.{"counter"},
        .files = &.{.{
            .name = "Count",
            .extension = "count",
            .mime = "application/x-count",
            .is_own = true,
        }},
        .deb = .{ .maintainer = "Somebody <somebody@example.org>" },
        .app_image = .{ .runtime = runtime },
        .mac_signature = mac_signature,
    });
    b.getInstallStep().dependOn(step);
    if (b.graph.host.result.os.tag != .linux) return;
    // Whoever gets only the archive can run what is in it.
    const run = b.addSystemCommand(&.{
        "sh", "-ec",
        \\tar -xzf zig-out/counter-1.2.0.tar.gz -C "$1"
        \\(cd "$1/counter-1.2.0"
        \\test -f share/icons/hicolor/128x128/apps/org.example.counter.png
        \\grep -qx 'Exec=counter %U' share/applications/org.example.counter.desktop
        \\grep -q '<glob pattern="\*.count"/>' share/mime/packages/org.example.counter.xml
        \\grep -q '<comment>Count</comment>' share/mime/packages/org.example.counter.xml
        \\for what in gpuzi vulkan-zig zig-wayland Vulkan-Headers 'the tables of Unicode' \
        \\    'the protocols of Wayland'; do
        \\    grep -qx -- "---- $what" share/doc/counter/copyright
        \\done
        \\grep -q 'Apache License' share/doc/counter/copyright
        \\grep -q 'UNICODE LICENSE V3' share/doc/counter/copyright
        \\grep -q 'Drew DeVault' share/doc/counter/copyright
        \\bin/counter --check)
        \\"$2" ar p zig-out/counter_1.2.0_*.deb data.tar.gz | tar -xz -C "$1"
        \\"$1/usr/bin/counter" --check
        \\test -x zig-out/counter-1.2.0-*.AppImage
        ,
        "sh",
    });
    run.setCwd(b.path("."));
    _ = run.addOutputDirectoryArg("unpacked");
    run.addArg(b.graph.zig_exe);
    run.step.dependOn(step);
    run.has_side_effects = true;
    run.expectExitCode(0);
    b.getInstallStep().dependOn(&run.step);
}

/// An app takes the one of the project AppImage. This one has only the bytes that `bundle` looks
/// at, so that the check needs nothing of the network, and what comes out does not open.
fn stand_in_runtime(b: *std.Build) std.Build.LazyPath {
    var bytes: [64]u8 = @splat(0);
    @memcpy(bytes[0..11], "\x7fELF\x02\x01\x01\x00AI\x02");
    const processor: u16 = if (b.graph.host.result.cpu.arch == .aarch64) 183 else 62;
    std.mem.writeInt(u16, bytes[18..20], processor, .little);
    // Where it ends.
    std.mem.writeInt(u64, bytes[40..48], bytes.len, .little);
    return b.addWriteFiles().add("runtime", &bytes);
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
