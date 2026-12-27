//! What an app asks of gpuzi, its module and `add_bundle`, and the list of what guards the code,
//! which is in `build/harness.zig`.

const std = @import("std");
const builtin = @import("builtin");
const examples_zig = @import("build/examples.zig");
const Harness = @import("build/harness.zig").Harness;
const Shard = @import("build/harness.zig").Shard;
const library = @import("build/library.zig");

const LazyPath = std.Build.LazyPath;
const Step = std.Build.Step;

const zig_version = "0.17.1";
comptime {
    if (!std.mem.eql(u8, builtin.zig_version_string, zig_version)) {
        @compileError("gpuzi needs Zig " ++ zig_version ++ ", not " ++ builtin.zig_version_string);
    }
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // An app writes it as `b.dependency("gpuzi", .{ .own_libraries = true })`.
    const own_help = "On a Mac, compile FreeType and HarfBuzz into the app, for Macs without them";
    const has_own_text = b.option(bool, "own_libraries", own_help) orelse false;
    const gpuzi = library.create_public_module(b, .{
        .target = target,
        .optimize = optimize,
        .has_own_text = has_own_text,
    });
    // What follows is for whoever works on gpuzi. An app that depends on it can use none of that,
    // and would wait for it each time that one of its options changes.
    if (b.dep_prefix.len > 0) return;
    const examples = examples_zig.add_examples(b, gpuzi, target, optimize);
    if (library.is_macos(target)) examples_zig.add_mac_app(b, gpuzi, target, optimize);

    const help = "With `zig build test`, only this module, such as runtime";
    var harness: Harness = .{
        .b = b,
        .target = b.graph.host,
        .checks = .empty,
        .module = b.option([]const u8, "module", help),
        .only = b.option([]const u8, "only", "With -Dmodule, only the tests that have this text"),
        .fault = b.option([]const u8, "fault", "With `zig build faults`, only the ones named so"),
        .shard = Shard.from_options(b),
        .examples = examples,
        .has_own_text = has_own_text,
        .short = b.step("check", "What to run after each change, in about a minute"),
    };
    harness.add_format();
    harness.add_tidy();
    harness.add_tests();
    harness.add_mac_code();
    harness.add_windows_code();
    harness.add_own_checks();
    harness.add_layers();
    harness.add_panics();
    harness.add_compile_errors();
    harness.add_simulation();
    harness.add_faults();
    harness.add_golden();
    if (library.is_macos(target)) harness.add_mac_checks();
    harness.add_images();
    harness.add_animation();
    harness.add_text_area();
    harness.add_controls();
    harness.add_used_examples();
    harness.add_portals();
    harness.add_clipboard();
    harness.add_dragging();
    harness.add_accessibility();
    harness.add_windows();
    harness.add_whole_app();
    harness.add_misuse();
    harness.add_taffy();
    harness.add_api();
    harness.add_unicode();
    harness.add_example_checks();
    harness.add_guide();
    harness.add_reload();
    harness.add_search_check();
    harness.add_external_consumer();
    harness.add_measurements();
    harness.add_comparison();
    harness.add_limits();
    harness.add_growth();
    harness.add_plan();
    harness.check_module();
}

/// What a person sees of an app that they install, for `add_bundle`.
pub const Bundle = struct {
    /// Compiled for the system that the package is for.
    program: *Step.Compile,
    /// The `app_id` of its window, such as `org.example.notes`: letters, digits, `-` and `.`.
    id: []const u8,
    name: []const u8,
    version: []const u8,
    /// A square PNG of 128, 256 or 512 pixels on each side.
    icon: LazyPath,
    /// One line that says what it is for. Only Linux shows it.
    comment: []const u8 = "",
    /// Where the menu of Linux puts it: one of the main categories of freedesktop.org.
    category: []const u8 = "Utility",
    /// The links that it opens, only with what goes before the `:`.
    links: []const []const u8 = &.{},
    files: []const FileKind = &.{},
    /// Also a `.deb`, when the program is for Linux.
    deb: ?Deb = null,
    /// Also an AppImage, when the program is for Linux.
    app_image: ?AppImage = null,
    /// So that it opens in any Mac, when the program is for one. Without it, only in this one.
    mac_signature: ?MacSignature = null,

    /// What a package of Debian and Ubuntu says besides.
    pub const Deb = struct {
        /// Who keeps it, as `NAME <MAIL>`. Everybody who gets the package can read it.
        maintainer: []const u8,
        /// Other packages that the app needs, besides those of gpuzi.
        depends: []const []const u8 = &.{},
    };

    /// One file that opens without being installed.
    pub const AppImage = struct {
        /// What the file starts with, of the project AppImage and for the same processor:
        /// `runtime-x86_64` or `runtime-aarch64` of github.com/AppImage/type2-runtime.
        runtime: LazyPath,
    };

    /// It needs an account of a developer of Apple. Its certificate and its password stay in the
    /// keychain, where the tools of Apple look for them by these names.
    pub const MacSignature = struct {
        /// The name of the certificate, or how it starts when there is only one so.
        identity: []const u8 = "Developer ID Application",
        /// What the app asks to be allowed, such as the microphone.
        entitlements: ?LazyPath = null,
        /// Who `xcrun notarytool store-credentials NAME` kept. With it the app is sent to Apple,
        /// which looks at it, and without it a Mac says that nobody did.
        notary_profile: ?[]const u8 = null,
    };

    /// Files that it can open.
    pub const FileKind = struct {
        /// What a person calls them, such as `Markdown`.
        name: []const u8,
        /// Without the dot.
        extension: []const u8,
        /// For Linux, which knows files by it. Every desktop knows many, such as `text/x-python`.
        mime: []const u8,
        /// The kind is of this app and no desktop knows it, so on Linux `name` is what all call it.
        is_own: bool = false,
    };
};

/// Called from the `build.zig` of an app, with the dependency of gpuzi. `step` then makes in
/// `zig-out` what a person installs: on a Mac `NAME.app`, and for Linux the folder `NAME-VERSION`,
/// with what goes in `~/.local` or `/usr`, and its `.tar.gz`. `NAME` is the one of the program. The
/// rest of what `Bundle` asks for goes beside them.
pub fn add_bundle(
    b: *std.Build,
    gpuzi: *std.Build.Dependency,
    step: *Step,
    bundle: Bundle,
) void {
    const system = bundle.program.rootModuleTarget().os.tag;
    if (system != .linux and system != .macos) {
        return step.dependOn(&b.addFail("only programs for Linux and a Mac are packed").step);
    }
    if (system == .macos and b.graph.host.result.os.tag != .macos) {
        return step.dependOn(&b.addFail("only a Mac can sign a program for a Mac").step);
    }
    const tool = b.addExecutable(.{
        .name = "bundle",
        .root_module = b.createModule(.{
            .root_source_file = gpuzi.path("tools/bundle.zig"),
            .target = b.graph.host,
            .optimize = .safe,
        }),
    });
    const run = b.addRunArtifact(tool);
    run.setCwd(gpuzi.path("."));
    run.addArg(@tagName(system));
    run.addArtifactArg(bundle.program);
    const name = if (system == .macos)
        b.fmt("{s}.app", .{bundle.program.name})
    else
        b.fmt("{s}-{s}", .{ bundle.program.name, bundle.version });
    const folder = run.addOutputDirectoryArg(name);
    run.addPrefixedFileArg("icon=", bundle.icon);
    run.addArgs(&.{
        b.fmt("id={s}", .{bundle.id}),
        b.fmt("name={s}", .{bundle.name}),
        b.fmt("version={s}", .{bundle.version}),
        b.fmt("comment={s}", .{bundle.comment}),
        b.fmt("category={s}", .{bundle.category}),
    });
    for (bundle.links) |link| run.addArg(b.fmt("link={s}", .{link}));
    for (bundle.files) |kind| {
        const key = if (kind.is_own) "own_file" else "file";
        run.addArg(b.fmt("{s}={s}:{s}:{s}", .{ key, kind.extension, kind.mime, kind.name }));
    }
    var named = gpuzi.builder.named_lazy_paths.iterator();
    while (named.next()) |entry| {
        const what = std.mem.cutPrefix(u8, entry.key_ptr.*, library.notice_mark) orelse continue;
        run.addPrefixedFileArg(b.fmt("notice={s}:", .{what}), entry.value_ptr.*);
    }
    step.dependOn(&b.addInstallDirectory(.{
        .source_dir = folder,
        .install_dir = .prefix,
        .install_subdir = name,
    }).step);
    if (system == .linux) return add_linux_files(b, step, run, bundle);
    const oldest = bundle.program.rootModuleTarget().os.version_range.semver.min;
    run.addArg(b.fmt("system={d}.{d}", .{ oldest.major, oldest.minor }));
    const signature = bundle.mac_signature orelse return;
    run.addArg(b.fmt("identity={s}", .{signature.identity}));
    if (signature.entitlements) |file| run.addPrefixedFileArg("entitlements=", file);
    if (signature.notary_profile) |profile| run.addArg(b.fmt("profile={s}", .{profile}));
    add_bundle_file(b, step, run, "zip=", b.fmt("{s}-{s}.zip", .{
        bundle.program.name,
        bundle.version,
    }));
}

fn add_linux_files(b: *std.Build, step: *Step, run: *Step.Run, bundle: Bundle) void {
    const target = bundle.program.rootModuleTarget();
    const processor = @tagName(target.cpu.arch);
    const name = bundle.program.name;
    const version = bundle.version;
    add_bundle_file(b, step, run, "archive=", b.fmt("{s}-{s}.tar.gz", .{ name, version }));
    if (bundle.deb) |deb| {
        run.addArg(b.fmt("maintainer={s}", .{deb.maintainer}));
        run.addArg(b.fmt("processor={s}", .{processor}));
        if (target.isGnuLibC()) {
            const libc = target.os.version_range.linux.glibc;
            run.addArg(b.fmt("libc={d}.{d}", .{ libc.major, libc.minor }));
        }
        for (deb.depends) |package| run.addArg(b.fmt("depend={s}", .{package}));
        const debian = switch (target.cpu.arch) {
            .x86_64 => "amd64",
            .aarch64 => "arm64",
            else => processor,
        };
        const file_name = b.fmt("{s}_{s}_{s}.deb", .{ name, version, debian });
        add_bundle_file(b, step, run, "deb=", file_name);
    }
    if (bundle.app_image) |image| {
        run.addPrefixedFileArg("runtime=", image.runtime);
        const file_name = b.fmt("{s}-{s}-{s}.AppImage", .{ name, version, processor });
        add_bundle_file(b, step, run, "app_image=", file_name);
    }
}

/// One more file that `bundle` writes where `key` says.
fn add_bundle_file(
    b: *std.Build,
    step: *Step,
    run: *Step.Run,
    key: []const u8,
    name: []const u8,
) void {
    const file = run.addPrefixedOutputFileArg(key, name);
    step.dependOn(&b.addInstallFile(file, name).step);
}
