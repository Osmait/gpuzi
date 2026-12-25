//! `zig build ci` runs every check and then asks `tools/plan.zig` whether PLAN.md is respected.
//!
//! Each check leaves a ledger: a file with the names of what ran and passed.

const std = @import("std");
const builtin = @import("builtin");
const manifest = @import("build.zig.zon");
const registry = @import("tools/registry.zig");
const text_libraries = @import("tools/text_libraries.zig");

const Scanner = @import("wayland").Scanner;

const LazyPath = std.Build.LazyPath;
const Module = std.Build.Module;
const Optimize = std.builtin.Optimize;
const Step = std.Build.Step;

const layers: []const registry.Layer = @import("plan/layers.zon");
const faults: []const registry.Fault = @import("tests/faults.zon");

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
    const gpuzi = create_public_module(b, .{
        .target = target,
        .optimize = optimize,
        .has_own_text = has_own_text,
    });
    // What follows is for whoever works on gpuzi. An app that depends on it can use none of that,
    // and would wait for it each time that one of its options changes.
    if (b.dep_prefix.len > 0) return;
    const examples = add_examples(b, gpuzi, target, optimize);
    if (is_macos(target)) add_mac_app(b, gpuzi, target, optimize);

    const help = "With `zig build test`, only this module, such as runtime";
    var harness: Harness = .{
        .b = b,
        .target = b.graph.host,
        .checks = .empty,
        .module = b.option([]const u8, "module", help),
        .fault = b.option([]const u8, "fault", "With `zig build faults`, only the ones named so"),
        .examples = examples,
        .has_own_text = has_own_text,
    };
    harness.add_format();
    harness.add_tidy();
    harness.add_tests();
    harness.add_mac_code();
    const windows_help = "Add windows-code and windows-test, which download FreeType and HarfBuzz";
    if (b.option(bool, "windows", windows_help) orelse false) harness.add_windows_code();
    harness.add_layers();
    harness.add_panics();
    harness.add_compile_errors();
    harness.add_simulation();
    harness.add_faults();
    harness.add_golden();
    if (is_macos(target)) harness.add_mac_checks();
    harness.add_images();
    harness.add_animation();
    harness.add_text_area();
    harness.add_used_examples();
    harness.add_portals();
    harness.add_clipboard();
    harness.add_dragging();
    harness.add_accessibility();
    harness.add_windows();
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
    harness.add_plan();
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
        /// For Linux, which knows files by it.
        mime: []const u8,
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
        run.addArg(b.fmt("file={s}:{s}:{s}", .{ kind.extension, kind.mime, kind.name }));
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

const Example = struct { name: []const u8, root: []const u8, help: []const u8 };

const examples_all = [_]Example{
    .{
        .name = "rectangles",
        .root = "examples/rectangles.zig",
        .help = "Open the example of phase 1",
    },
    .{
        .name = "lights",
        .root = "examples/lights.zig",
        .help = "Open the example of phase 2, a game of putting out lights",
    },
    .{
        .name = "counter",
        .root = "examples/counter.zig",
        .help = "Open the example of phase 3, a number and text in three directions",
    },
    .{
        .name = "bar",
        .root = "examples/bar.zig",
        .help = "Open the bar for Hyprland, the first example of phase 4",
    },
    .{
        .name = "search",
        .root = "examples/search.zig",
        .help = "Open the search tool of phase 4, over 3,000 records",
    },
    .{
        .name = "gallery",
        .root = "examples/gallery.zig",
        .help = "Open the controls of phase 6, with a select whose list is a popup",
    },
    .{
        .name = "windows",
        .root = "examples/windows.zig",
        .help = "Open the example of phase 7, two windows that share a count",
    },
    .{
        .name = "notes",
        .root = "examples/notes.zig",
        .help = "Open the editor of phase 8, notes with menus, styles and a title bar",
    },
    .{
        .name = "shelf",
        .root = "examples/shelf.zig",
        .help = "Open the example of phase 9, a place for files and a picture on their way",
    },
    .{
        .name = "basket",
        .root = "examples/basket.zig",
        .help = "Open a counter and a list, the example that also runs on a Mac",
    },
    .{
        .name = "chat",
        .root = "examples/chat.zig",
        .help = "Open the chat of phase 10, with long messages, photos and a chart",
    },
};

/// The programs that docs/guide shows parts of. Each one has its tests in it.
const guide_all = [_]struct { name: []const u8, file: []const u8, help: []const u8 }{
    .{
        .name = "hello",
        .file = "hello/src/main.zig",
        .help = "Open the first window of the guide",
    },
    .{
        .name = "model",
        .file = "model.zig",
        .help = "Open two counters and their sum, of the guide",
    },
    .{
        .name = "motion",
        .file = "motion.zig",
        .help = "Open a drawer, a star and a bar that move, of the guide",
    },
    .{
        .name = "leaving",
        .file = "leaving.zig",
        .help = "Open files whose rows close when they are deleted, of the guide",
    },
    .{
        .name = "video",
        .file = "video.zig",
        .help = "Open a picture that changes as a video does, of the guide",
    },
    .{
        .name = "dialog",
        .file = "dialog.zig",
        .help = "Open a question that has to be answered first, of the guide",
    },
    .{
        .name = "screen",
        .file = "screen.zig",
        .help = "Show a screen or a window of another program, of the guide",
    },
    .{
        .name = "wide",
        .file = "wide.zig",
        .help = "Show colors that only some screens have, of the guide",
    },
    .{
        .name = "glass",
        .file = "glass.zig",
        .help = "Open a window that lets the desktop through, of the guide",
    },
    .{
        .name = "mac",
        .file = "mac.zig",
        .help = "Open the notes with the menus of a Mac, of the guide",
    },
    .{
        .name = "once",
        .file = "once.zig",
        .help = "Open an app that runs only once, of the guide",
    },
    .{
        .name = "tray",
        .file = "tray.zig",
        .help = "Open a clock that goes on in the tray without a window, of the guide",
    },
    .{
        .name = "stage",
        .file = "stage.zig",
        .help = "Open the stage that hears the keys, the wheel and the pointer, of the guide",
    },
    .{
        .name = "heard",
        .file = "heard.zig",
        .help = "Open the stars that a screen reader can change, of the guide",
    },
    .{
        .name = "boxes",
        .file = "boxes.zig",
        .help = "Open the boxes of the guide",
    },
    .{
        .name = "texts",
        .file = "texts.zig",
        .help = "Open the texts of the guide",
    },
    .{
        .name = "selecting",
        .file = "selecting.zig",
        .help = "Open the messages to select of the guide",
    },
    .{
        .name = "colors",
        .file = "colors.zig",
        .help = "Open the field with the colors of the desktop, of the guide",
    },
    .{
        .name = "lists",
        .file = "lists.zig",
        .help = "Open the two long lists of the guide",
    },
    .{
        .name = "form",
        .file = "form.zig",
        .help = "Open the form of the guide",
    },
    .{
        .name = "keys",
        .file = "keys.zig",
        .help = "Open the counter of the guide, whose keys the person writes",
    },
    .{
        .name = "menus",
        .file = "menus.zig",
        .help = "Open the menus of the guide",
    },
    .{
        .name = "windows",
        .file = "windows.zig",
        .help = "Open a window of the guide that opens others",
    },
    .{
        .name = "pictures",
        .file = "pictures.zig",
        .help = "Open the pictures of the guide: -- PHOTO",
    },
    .{
        .name = "work",
        .file = "work.zig",
        .help = "Open the work in a thread of the guide",
    },
    .{
        .name = "files",
        .file = "files.zig",
        .help = "Open what the guide asks the desktop for",
    },
    .{
        .name = "limits",
        .file = "limits.zig",
        .help = "Open the notes of the guide, which are three at most",
    },
    .{
        .name = "reload",
        .file = "reload/src/main.zig",
        .help = "Open the window of the guide that loads its code again",
    },
};

/// It is also a check.
const measure_long = "measure-long";

const measurements_all = [_]struct { name: []const u8, root: []const u8, help: []const u8 }{
    .{
        .name = "measure-rows",
        .root = "tools/measure_rows.zig",
        .help = "Time the core with a list of 3,000 rows",
    },
    .{
        .name = "measure-layout",
        .root = "tools/measure_layout.zig",
        .help = "Time the layout alone when a window changes its width: -- ROWS STEPS",
    },
    .{
        .name = "measure-text",
        .root = "tools/measure_text.zig",
        .help = "Time a window full of text",
    },
    .{
        .name = "measure-typing",
        .root = "tools/measure_typing.zig",
        .help = "Time the answer to a key and to the wheel",
    },
    .{
        .name = "measure-frames",
        .root = "tools/measure_frames.zig",
        .help = "Time whole frames in a window: -- cursor, row or scroll",
    },
    .{
        .name = "measure-dashboard",
        .root = "tools/measure_dashboard.zig",
        .help = "Time the app of gui-bench without a screen: -- 3000 click_menu",
    },
    .{
        .name = "measure-chat",
        .root = "tools/measure_chat.zig",
        .help = "Time a chat with 100,000 messages, photos and a chart",
    },
    .{
        .name = measure_long,
        .root = "tools/measure_long.zig",
        .help = "Time a letter in a text of 2,000 lines, and a line of 4,096 points",
    },
    .{
        .name = "measure-unicode",
        .root = "tools/measure_unicode.zig",
        .help = "Time the rules of Unicode with a window full of text",
    },
    .{
        .name = "measure-glyphs",
        .root = "tools/measure_glyphs.zig",
        .help = "Time the atlas and the drawing of glyphs: -- fastest",
    },
};

const guide_examples = examples: {
    var examples: [guide_all.len]Example = undefined;
    for (guide_all, &examples) |each, *example| example.* = .{
        .name = "guide-" ++ each.name,
        .root = "examples/guide/" ++ each.file,
        .help = each.help,
    };
    break :examples examples;
};

/// The views of an example as a library, for its window to load them again.
const codes_all = [_]struct {
    name: []const u8,
    library: []const u8,
    root: []const u8,
    help: []const u8,
}{
    .{
        .name = "chat-code",
        .library = "chat",
        .root = "examples/chat_code.zig",
        .help = "Compile the views of the chat for a window that is open",
    },
    .{
        .name = "guide-reload-code",
        .library = "views",
        .root = "examples/guide/reload/src/code.zig",
        .help = "Compile the views of guide-reload for its window",
    },
};

fn add_examples(
    b: *std.Build,
    gpuzi: *Module,
    target: std.Build.ResolvedTarget,
    optimize: Optimize,
) *std.Build.Step {
    const all = b.step("examples", "Build the examples into zig-out/bin");
    // ci compiles every example, without installing it: one that no longer builds is found there.
    const compiled = b.step("compile-examples", "Compile every example, as ci does");
    for (examples_all ++ guide_examples) |each| {
        const example = b.addExecutable(.{
            .name = each.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(each.root),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
            }),
        });
        const run = run_here(b, example);
        run.addPassthruArgs();
        b.step(each.name, each.help).dependOn(&run.step);
        all.dependOn(&b.addInstallArtifact(example, .{}).step);
        compiled.dependOn(&example.step);
    }
    // Only a debug build loads its code again.
    if (optimize == .debug) for (codes_all) |each| {
        const code = b.addLibrary(.{
            .name = each.library,
            .linkage = .dynamic,
            .root_module = b.createModule(.{
                .root_source_file = b.path(each.root),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
            }),
        });
        b.step(each.name, each.help).dependOn(&b.addInstallArtifact(code, .{}).step);
        compiled.dependOn(&code.step);
    };
    return compiled;
}

/// Only on a Mac, whose system signs it.
fn add_mac_app(
    b: *std.Build,
    gpuzi: *Module,
    target: std.Build.ResolvedTarget,
    optimize: Optimize,
) void {
    const help = "With `zig build mac-app`, which example, such as guide-files";
    const name = b.option([]const u8, "app", help) orelse "basket";
    const step = b.step("mac-app", "Make a bundle of an example in zig-out, signed for this Mac");
    const each = for (examples_all ++ guide_examples) |each| {
        if (std.mem.eql(u8, each.name, name)) break each;
    } else return step.dependOn(&b.addFail(b.fmt("no example is called {s}", .{name})).step);
    const program = b.addExecutable(.{
        .name = each.name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(each.root),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
        }),
    });
    const module = create_mac_app_tool(b, b.graph.host, .safe);
    const make = run_here(b, b.addExecutable(.{ .name = "mac_app", .root_module = module }));
    make.addArtifactArg(program);
    make.addFileArg(b.path(each.root));
    make.addArg(manifest.version);
    const file_name = b.fmt("{s}.app", .{each.name});
    step.dependOn(&b.addInstallDirectory(.{
        .source_dir = make.addOutputDirectoryArg(file_name),
        .install_dir = .prefix,
        .install_subdir = file_name,
    }).step);
}

fn create_mac_app_tool(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: Optimize,
) *Module {
    const png = b.createModule(.{
        .root_source_file = b.path("tests/golden/png.zig"),
        .target = target,
        .optimize = optimize,
    });
    return b.createModule(.{
        .root_source_file = b.path("tools/mac_app.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "png", .module = png }},
    });
}

fn create_public_module(b: *std.Build, layer_options: LayerOptions) *Module {
    const options = b.addOptions();
    options.addOption([]const u8, "version", manifest.version);
    const module = b.addModule("gpuzi", .{
        .root_source_file = b.path("src/gpuzi.zig"),
        .target = layer_options.target,
        .optimize = layer_options.optimize,
        .imports = create_all_layers(b, layer_options),
    });
    module.addImport("options", options.createModule());
    return module;
}

fn vulkan_bindings(b: *std.Build) *Module {
    const registry_file = b.dependency("vulkan_headers", .{}).path("registry/vk.xml");
    return b.dependency("vulkan", .{ .registry = registry_file }).module("vulkan-zig");
}

/// Stands in for the real source of one layer.
const Replacement = struct { layer: []const u8, root: LazyPath };

const LayerOptions = struct {
    target: std.Build.ResolvedTarget,
    optimize: Optimize,
    replacement: ?Replacement = null,
    /// The package does not bring what only the tests read.
    with_tests: bool = false,
    /// Not when it is only compiled, for a system whose libraries are not on this computer.
    is_linked: bool = true,
    /// FreeType and HarfBuzz are compiled too, instead of asking the system for them.
    has_own_text: bool = false,
};

/// The modules of every layer that exists, each one seeing only what the table allows.
fn create_all_layers(b: *std.Build, options: LayerOptions) []const Module.Import {
    const target = options.target;
    const optimize = options.optimize;
    const replacement = options.replacement;
    var modules: std.ArrayList(Module.Import) = .empty;
    const fonts_root = b.path("tests/fonts/fonts.zig");
    const test_fonts = b.createModule(.{ .root_source_file = fonts_root });
    for (layers) |layer| {
        if (!layer.implemented) continue;
        const replaced = replacement != null and
            std.mem.eql(u8, replacement.?.layer, layer.name);
        const root = if (replaced)
            replacement.?.root
        else
            b.path(b.fmt("src/{s}/{s}.zig", .{ layer.name, layer.name }));
        const module = b.createModule(.{
            .root_source_file = root,
            .target = target,
            .optimize = optimize,
        });
        for (layer.imports) |name| {
            // The table goes from bottom to top, so what is below already exists.
            for (modules.items) |below| {
                if (std.mem.eql(u8, below.name, name)) module.addImport(name, below.module);
            }
        }
        if (std.mem.eql(u8, layer.name, "text") and options.with_tests) {
            module.addImport("test_fonts", test_fonts);
        }
        if (options.is_linked) add_libraries(b, module, layer.name, options);
        if (std.mem.eql(u8, layer.name, "text") and !options.is_linked) {
            // The same functions as here. Only their code would be of the other system.
            const headers = text_headers(b, b.graph.host);
            const root_of_headers = headers.getOutput();
            const bindings = b.createModule(.{ .root_source_file = root_of_headers });
            module.addImport("libraries", bindings);
        }
        if (!options.is_linked) module.link_libc = true;
        if (std.mem.eql(u8, layer.name, "runtime")) {
            if (options.with_tests) module.addImport("test_fonts", test_fonts);
        }
        modules.append(b.graph.arena, .{ .name = layer.name, .module = module }) catch
            @panic("OOM");
    }
    return modules.items;
}

/// What each layer needs of the system.
fn add_libraries(
    b: *std.Build,
    module: *Module,
    layer: []const u8,
    options: LayerOptions,
) void {
    const target = options.target;
    if (std.mem.eql(u8, layer, "stdx") and is_macos(target)) {
        add_frameworks(b, module, target, &.{"Foundation"});
    }
    if (std.mem.eql(u8, layer, "gpu")) add_gpu_imports(b, module, target);
    if (std.mem.eql(u8, layer, "platform")) add_platform_imports(b, module, target);
    if (std.mem.eql(u8, layer, "text")) add_text_imports(b, module, options);
    // On Windows it is looked for while the app runs.
    const has_system_vulkan = !is_macos(target) and !is_windows(target);
    if (std.mem.eql(u8, layer, "gpu") and has_system_vulkan) {
        module.linkSystemLibrary("vulkan", .{});
    }
}

/// The only question that this file asks about the system. The one of the sources is in
/// `src/platform/system.zig` and `src/gpu/system.zig`.
fn is_macos(target: std.Build.ResolvedTarget) bool {
    return target.result.os.tag == .macos;
}

fn is_windows(target: std.Build.ResolvedTarget) bool {
    return target.result.os.tag == .windows;
}

/// All that a Mac needs is part of it, so nothing is looked for. Foundation brings the runtime of
/// Objective-C with it.
fn add_frameworks(
    b: *std.Build,
    module: *Module,
    target: std.Build.ResolvedTarget,
    names: []const []const u8,
) void {
    module.link_libc = true;
    // Zig only looks for them when the program is for this same version of the system.
    if (!target.query.isNativeOs() and is_macos(b.graph.host)) {
        const kit = std.zig.system.darwin.getSdk(b.graph.arena, b.graph.io, &target.result) orelse
            std.process.fatal("the tools of Apple are not here: xcode-select --install", .{});
        const folder = b.pathJoin(&.{ kit, "System/Library/Frameworks" });
        module.addSystemFrameworkPath(.{ .cwd_relative = folder });
        module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ kit, "usr/lib" }) });
    }
    for (names) |name| module.linkFramework(name, .{});
}

fn add_platform_imports(
    b: *std.Build,
    module: *Module,
    target: std.Build.ResolvedTarget,
) void {
    if (is_macos(target)) {
        // Carbon is for the shortcuts that are heard in any app.
        const names = [_][]const u8{
            "AppKit", "Carbon", "CoreText", "QuartzCore", "Security", "UserNotifications",
        };
        return add_frameworks(b, module, target, &names);
    }
    // What is asked of Windows says by itself where it is.
    if (is_windows(target)) {
        module.link_libc = true;
        return;
    }
    add_wayland_imports(b, module, target);
}

fn add_wayland_imports(
    b: *std.Build,
    module: *Module,
    target: std.Build.ResolvedTarget,
) void {
    const scanner = Scanner.create(b, .{});
    scanner.addSystemProtocol("stable/xdg-shell/xdg-shell.xml");
    scanner.addSystemProtocol("stable/viewporter/viewporter.xml");
    scanner.addSystemProtocol("staging/fractional-scale/fractional-scale-v1.xml");
    // The shapes of the cursor mention the tablets. Newer packages also have them as stable, and
    // only this path is in all of them.
    scanner.addSystemProtocol("unstable/tablet/tablet-unstable-v2.xml");
    scanner.addSystemProtocol("staging/cursor-shape/cursor-shape-v1.xml");
    // Not every system brings these (src/platform/protocols/README.md).
    for ([_][]const u8{
        "wlr-layer-shell-unstable-v1",
        "xdg-system-bell-v1",
        "xdg-toplevel-icon-v1",
        "ext-background-effect-v1",
    }) |name| {
        scanner.addCustomProtocol(b.path(b.fmt("src/platform/protocols/{s}.xml", .{name})));
    }
    scanner.addSystemProtocol("unstable/primary-selection/primary-selection-unstable-v1.xml");
    scanner.addSystemProtocol("unstable/text-input/text-input-unstable-v3.xml");
    scanner.addSystemProtocol("unstable/xdg-decoration/xdg-decoration-unstable-v1.xml");
    scanner.addSystemProtocol("unstable/xdg-foreign/xdg-foreign-unstable-v2.xml");
    scanner.addSystemProtocol("staging/xdg-activation/xdg-activation-v1.xml");
    scanner.addSystemProtocol("unstable/idle-inhibit/idle-inhibit-unstable-v1.xml");
    const gestures = "unstable/pointer-gestures/pointer-gestures-unstable-v1.xml";
    scanner.addSystemProtocol(gestures);
    scanner.addSystemProtocol("unstable/xdg-output/xdg-output-unstable-v1.xml");
    scanner.generate("wl_compositor", 4);
    scanner.generate("wl_seat", 5);
    scanner.generate("xdg_wm_base", 6);
    scanner.generate("wp_viewporter", 1);
    scanner.generate("wp_fractional_scale_manager_v1", 1);
    scanner.generate("zwp_tablet_manager_v2", 1);
    scanner.generate("wp_cursor_shape_manager_v1", 1);
    scanner.generate("wl_output", 4);
    scanner.generate("zwlr_layer_shell_v1", 4);
    scanner.generate("wl_data_device_manager", 3);
    scanner.generate("zwp_primary_selection_device_manager_v1", 1);
    scanner.generate("zwp_text_input_manager_v3", 1);
    scanner.generate("zxdg_decoration_manager_v1", 1);
    scanner.generate("zxdg_exporter_v2", 1);
    scanner.generate("xdg_activation_v1", 1);
    scanner.generate("zwp_idle_inhibit_manager_v1", 1);
    scanner.generate("zwp_pointer_gestures_v1", 1);
    scanner.generate("zxdg_output_manager_v1", 3);
    scanner.generate("xdg_system_bell_v1", 1);
    scanner.generate("wl_shm", 1);
    scanner.generate("xdg_toplevel_icon_manager_v1", 1);
    scanner.generate("ext_background_effect_manager_v1", 1);
    const bindings = b.createModule(.{ .root_source_file = scanner.result });
    module.addImport("wayland", bindings);
    module.link_libc = true;
    module.linkSystemLibrary("wayland-client", .{});
    add_headers(b, module, target, "src/platform/libraries.h", &.{ "fontconfig", "xkbcommon" });
}

/// The libraries of ADR 0015, as Zig reads them in their own headers.
fn add_text_imports(b: *std.Build, module: *Module, options: LayerOptions) void {
    const target = options.target;
    // On Linux Fontconfig brings FreeType with it, and an app cannot have two.
    if (is_windows(target) or (options.has_own_text and is_macos(target))) {
        const own = text_libraries.create(b, target) orelse return;
        module.linkLibrary(own.library);
        const headers = b.addTranslateC(.{
            .root_source_file = b.path("src/text/libraries.h"),
            .target = target,
            .optimize = .fast,
        });
        for (own.headers) |folder| headers.addIncludePath(folder);
        module.addImport("libraries", headers.createModule());
        module.link_libc = true;
        return;
    }
    for (text_names) |name| module.linkSystemLibrary(name, .{});
    module.addImport("libraries", text_headers(b, target).createModule());
    module.link_libc = true;
}

const text_names = [_][]const u8{ "harfbuzz", "freetype2" };

fn text_headers(b: *std.Build, target: std.Build.ResolvedTarget) *Step.TranslateC {
    return translate_headers(b, target, "src/text/libraries.h", &text_names);
}

/// The same module that the tests of the layers read, because a file may be only in one.
fn share_test_fonts(module: *Module, layer_imports: []const Module.Import) void {
    for (layer_imports) |layer| {
        const fonts = layer.module.import_table.get("test_fonts") orelse continue;
        return module.addImport("test_fonts", fonts);
    }
}

/// Zig reads the headers of the system, so nobody has to copy them by hand.
fn add_headers(
    b: *std.Build,
    module: *Module,
    target: std.Build.ResolvedTarget,
    path: []const u8,
    libraries: []const []const u8,
) void {
    for (libraries) |name| module.linkSystemLibrary(name, .{});
    module.addImport("libraries", translate_headers(b, target, path, libraries).createModule());
}

fn translate_headers(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    path: []const u8,
    libraries: []const []const u8,
) *Step.TranslateC {
    const headers = b.addTranslateC(.{
        .root_source_file = b.path(path),
        .target = target,
        .optimize = .fast,
    });
    for (libraries) |name| headers.linkSystemLibrary(name, .{});
    return headers;
}

/// In this repository, also when `zig build --build-file` is called from another one.
fn run_here(b: *std.Build, program: *std.Build.Step.Compile) *std.Build.Step.Run {
    const run = b.addRunArtifact(program);
    run.setCwd(b.path("."));
    return run;
}

/// The bindings and the compiled shaders that `src/gpu` embeds.
fn add_gpu_imports(b: *std.Build, module: *Module, target: std.Build.ResolvedTarget) void {
    // The shader for Metal is a source that the system compiles when the app starts.
    if (is_macos(target)) {
        const names = [_][]const u8{ "CoreGraphics", "CoreVideo", "Metal", "QuartzCore" };
        return add_frameworks(b, module, target, &names);
    }
    module.addImport("vulkan", vulkan_bindings(b));
    for ([_][]const u8{ "primitive.vert", "primitive.frag", "primitive_stripes.frag" }) |name| {
        const compile = b.addSystemCommand(&.{"glslc"});
        compile.setCwd(b.path("."));
        compile.addArgs(&.{ "--target-env=vulkan1.3", "-Werror", "-O", "-o" });
        const output = compile.addOutputFileArg(b.fmt("{s}.spv", .{name}));
        // The same source, for letters that have a coverage for each color.
        const has_stripes = std.mem.eql(u8, name, "primitive_stripes.frag");
        if (has_stripes) compile.addArg("-DSTRIPES");
        const source = if (has_stripes) "primitive.frag" else name;
        compile.addFileArg(b.path(b.fmt("src/gpu/shaders/{s}", .{source})));
        module.addAnonymousImport(name, .{ .root_source_file = output });
    }
}

const Mistake = struct { name: []const u8, message: ?[]const u8 };
/// Programs that must not compile, and what the compiler has to say.
const mistakes = [_]Mistake{
    // Proves that the others fail because of their mistake.
    .{ .name = "none", .message = null },
    .{
        .name = "state_pointer",
        .message = "compile_errors.Form.state.texts[].?.bytes is a pointer, " ++
            "and the state of an entity cannot have any: it is copied, saved and " ++
            "restored. Keep an Entity, or move the field to `data`",
    },
    .{
        .name = "outside_state",
        .message = "compile_errors.Loose.count is outside `state` and `data`. " ++
            "What is saved and restored goes in `state`, and what has its own memory " ++
            "goes in `data`",
    },
    .{
        .name = "data_without_deinit",
        .message = "compile_errors.Leak has data and no public `deinit` that frees it",
    },
    .{
        .name = "unknown_handler",
        .message = "compile_errors.Counter.incremet is not a public function",
    },
    .{
        .name = "handler_shape",
        .message = "compile_errors.Counter.reset cannot be a handler. It has to be " ++
            "`fn (*compile_errors.Counter, *Context(compile_errors.Counter)) void`, " ++
            "or have one argument more",
    },
    .{
        .name = "handler_argument",
        .message = "compile_errors.Counter.rename takes a []const u8. The argument of " ++
            "a handler is an integer of up to 64 bits, a float, a packed struct, a bool, an " ++
            "enum or an Entity",
    },
    .{
        .name = "handler_in_another_field",
        .message = "error: expected type '?handler.HandlerOf(keys.Typed)', " ++
            "found 'handler.HandlerOf(void)'",
    },
    .{
        .name = "handler_not_given",
        .message = "error: expected type '?handler.HandlerOf(void)', " ++
            "found 'handler.HandlerOf(u32)'",
    },
    .{
        .name = "not_a_view",
        .message = "compile_errors.Counter is not a view: it has no public `describe`",
    },
    .{
        .name = "change_while_describing",
        .message = "error: expected type '*T', found '*const T'",
    },
    .{
        .name = "unknown_action",
        .message = "the shortcut \"ctrl+q\" is for compile_errors.Action.quitt, " ++
            "which does not exist",
    },
    .{
        .name = "unknown_key",
        .message = "\"ctrl+entr\" is not a shortcut: there is no key called " ++
            "\"entr\"",
    },
    .{
        .name = "repeated_shortcut",
        .message = "the shortcut \"shift+ctrl+Q\" is there twice",
    },
    .{
        .name = "channel_for_window",
        .message = "error: expected type 'window.WindowIndex', found 'message.ChannelIndex'",
    },
};

const Harness = struct {
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    /// The ledgers of every check.
    checks: std.ArrayList(LazyPath),
    /// To finish sooner while working. The plan then misses the other ones, and says so.
    module: ?[]const u8,
    fault: ?[]const u8,
    /// Every example, compiled, and every tool to measure. ci depends on it.
    examples: *std.Build.Step,
    /// The tests of a Mac also run with what an app takes to other ones.
    has_own_text: bool,

    fn record(harness: *Harness, ledger: LazyPath) void {
        harness.checks.append(harness.b.graph.arena, ledger) catch @panic("OOM");
    }

    /// For checks that the build itself performs: the ledger exists only if `step` succeeded.
    fn record_step(harness: *Harness, step: *Step, name: []const u8) void {
        const files = harness.b.addWriteFiles();
        files.step.dependOn(step);
        harness.record(files.add("ledger", harness.b.fmt("{s}\n", .{name})));
    }

    fn create_module(
        harness: *Harness,
        root: LazyPath,
        optimize: Optimize,
        imports: []const Module.Import,
    ) *Module {
        return harness.b.createModule(.{
            .root_source_file = root,
            .target = harness.target,
            .optimize = optimize,
            .imports = imports,
        });
    }

    fn create_tool(harness: *Harness, comptime name: []const u8) *Step.Compile {
        return harness.b.addExecutable(.{
            .name = name,
            .root_module = harness.create_module(
                harness.b.path("tools/" ++ name ++ ".zig"),
                .safe,
                &.{},
            ),
        });
    }

    fn create_layers(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?Replacement,
    ) []const Module.Import {
        return create_all_layers(harness.b, .{
            .target = harness.target,
            .optimize = optimize,
            .replacement = replacement,
            .with_tests = true,
            .has_own_text = harness.has_own_text,
        });
    }

    fn create_simulator(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?Replacement,
        /// Only this one, or all of them when it is empty.
        system: []const u8,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, replacement);
        const module = harness.create_module(
            b.path("src/simulator/simulator.zig"),
            optimize,
            imports,
        );
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        module.addImport("ledger", ledger);
        share_test_fonts(module, imports);
        const options = b.addOptions();
        options.addOption([]const u8, "system", system);
        module.addImport("options", options.createModule());
        return module;
    }

    fn add_format(harness: *Harness) void {
        const b = harness.b;
        const files = [_][]const u8{ "build.zig", "build.zig.zon" };
        const folders = [_][]const u8{ "bench", "examples", "plan", "src", "tests", "tools" };
        const paths = files ++ folders;
        var list: [paths.len]LazyPath = undefined;
        for (&list, paths) |*item, path| item.* = b.path(path);
        const format = b.addFmt(.{ .paths = &list, .check = true });
        harness.record_step(&format.step, "fmt");
        harness.record_step(&format.step, "zig_version");
    }

    fn add_tidy(harness: *Harness) void {
        const b = harness.b;
        const run = run_here(b, harness.create_tool("tidy"));
        // It reads the whole repository, which the build cannot see.
        run.has_side_effects = true;
        run.addArg("--layers");
        run.addFileArg(b.path("plan/layers.zon"));
        run.addArg("--ledger");
        harness.record(run.addOutputFileArg("tidy"));
        const step = b.step("tidy", "Check the style rules");
        step.dependOn(&run.step);
        const comments = harness.create_tool("comments");
        for ([_][]const u8{ "tidy", "comments" }) |name| {
            const compare = run_here(b, comments);
            compare.has_side_effects = true;
            if (std.mem.eql(u8, name, "tidy")) {
                step.dependOn(&compare.step);
            } else {
                compare.addPassthruArgs();
                b.step(name, "Look for comments that lost their place since a commit")
                    .dependOn(&compare.step);
            }
        }
    }

    fn add_tests(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("test", "Run the unit tests in debug and safe modes");
        for ([_]Optimize{ .debug, .safe }) |optimize| {
            for (harness.create_layers(optimize, null)) |layer| {
                harness.add_test(step, layer.name, layer.module);
            }
            harness.add_test(step, "simulator", harness.create_simulator(optimize, null, ""));
            for ([_][]const u8{
                "tidy", "comments", "plan", "mutate", "guide", "taffy_cases", "bundle",
            }) |name| {
                const root = b.path(b.fmt("tools/{s}.zig", .{name}));
                harness.add_test(step, name, harness.create_module(root, optimize, &.{}));
            }
            if (is_macos(harness.target)) {
                harness.add_test(step, "mac_app", create_mac_app_tool(b, harness.target, optimize));
            }
            harness.add_test(step, "golden", harness.create_golden(optimize));
            harness.add_test(step, "taffy", harness.create_taffy(optimize));
            const layer_modules = harness.create_layers(optimize, null);
            const faults_root = b.path("tests/faults/faults.zig");
            const faults_module = harness.create_module(faults_root, optimize, layer_modules);
            faults_module.addImport("vulkan", vulkan_bindings(b));
            const public = harness.create_public(optimize, layer_modules);
            faults_module.addImport("gpuzi", public);
            // They take the place of the libraries of Linux, which a Mac does not have.
            if (!is_macos(harness.target)) harness.add_test(step, "faults", faults_module);
            harness.add_test(step, "gpuzi", public);
        }
        // Without this, a name with a mistake would run nothing and end well.
        if (step.dependencies.items.len > 0) return;
        const wanted = harness.module orelse unreachable;
        step.dependOn(&b.addFail(b.fmt("there is no module called {s}", .{wanted})).step);
    }

    /// The code of a Mac, its tests and the programs that use its windows, compiled for a Mac on
    /// any computer. Nobody asks for the programs, so nothing is linked and nothing of Apple is
    /// needed. A wrong selector, or a wrong type in `send`, is only found on a Mac.
    fn add_mac_code(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("mac-code", "Compile the code of the Mac and its tests, anywhere");
        const target = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .macos });
        const imports = create_all_layers(b, .{
            .target = target,
            .optimize = .debug,
            .with_tests = true,
            .is_linked = false,
        });
        for (imports) |layer| {
            const tests = b.addTest(.{
                .name = b.fmt("mac-{s}", .{layer.name}),
                .root_module = layer.module,
                .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
            });
            step.dependOn(&tests.step);
        }
        const version = b.addOptions();
        version.addOption([]const u8, "version", manifest.version);
        const gpuzi = b.createModule(.{
            .root_source_file = b.path("src/gpuzi.zig"),
            .target = target,
            .optimize = .debug,
            .imports = imports,
        });
        gpuzi.addImport("options", version.createModule());
        const basket = b.createModule(.{
            .root_source_file = b.path("examples/basket_view.zig"),
            .target = target,
            .optimize = .debug,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
        });
        for ([_][]const u8{ "dialog", "popup", "text", "title_bar", "tray", "window" }) |name| {
            const program = b.addExecutable(.{
                .name = b.fmt("mac-{s}-check", .{name}),
                .root_module = b.createModule(.{
                    .root_source_file = b.path(b.fmt("tests/macos/{s}_check.zig", .{name})),
                    .target = target,
                    .optimize = .debug,
                    .imports = imports,
                }),
            });
            program.root_module.addImport("gpuzi", gpuzi);
            program.root_module.addImport("basket_view", basket);
            step.dependOn(&program.step);
        }
        harness.record_step(step, "mac_code");
    }

    /// The ones that open windows, so they need a Mac with somebody in it.
    fn add_mac_checks(harness: *Harness) void {
        const b = harness.b;
        harness.add_window_check();
        harness.add_text_check();
        const popup = b.path("tests/macos/popup_check.zig");
        harness.add_mac_check("popup", popup, "a menu that leaves its window");
        const dialog = b.path("tests/macos/dialog_check.zig");
        harness.add_mac_check("dialog", dialog, "two dialogs that close by themselves");
        const title_bar = b.path("tests/macos/title_bar_check.zig");
        harness.add_mac_check("title-bar", title_bar, "a title bar of the app");
        const tray = b.path("tests/macos/tray_check.zig");
        harness.add_mac_check("tray", tray, "an icon in the bar and a shortcut of any app");
    }

    /// The tests of the layers for Windows. With `-fwine` they run on Linux too.
    fn add_windows_code(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("windows-code", "Compile the code of Windows and its tests, anywhere");
        const run_step = b.step("windows-test", "Run the tests of Windows, there or with -fwine");
        const target = b.resolveTargetQuery(.{
            .cpu_arch = .x86_64,
            .os_tag = .windows,
            .abi = .gnu,
        });
        const imports = create_all_layers(b, .{
            .target = target,
            .optimize = .debug,
            .with_tests = true,
        });
        for (imports) |layer| {
            if (harness.module) |only| if (!std.mem.eql(u8, only, layer.name)) continue;
            const tests = b.addTest(.{
                .name = b.fmt("windows-{s}", .{layer.name}),
                .root_module = layer.module,
                .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
            });
            step.dependOn(&tests.step);
            const run = run_here(b, tests);
            run.addArgs(&.{ "--module", layer.name, "--ledger" });
            _ = run.addOutputFileArg("tests");
            run_step.dependOn(&run.step);
        }
    }

    fn create_public(
        harness: *Harness,
        optimize: Optimize,
        imports: []const Module.Import,
    ) *Module {
        const options = harness.b.addOptions();
        options.addOption([]const u8, "version", manifest.version);
        const root = harness.b.path("src/gpuzi.zig");
        const module = harness.create_module(root, optimize, imports);
        module.addImport("options", options.createModule());
        return module;
    }

    fn add_test(harness: *Harness, step: *Step, name: []const u8, module: *Module) void {
        const b = harness.b;
        if (harness.module) |only| if (!std.mem.eql(u8, only, name)) return;
        const tests = b.addTest(.{
            .name = name,
            .root_module = module,
            .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
        });
        const run = run_here(b, tests);
        run.addArgs(&.{ "--module", name, "--ledger" });
        harness.record(run.addOutputFileArg("tests"));
        step.dependOn(&run.step);
    }

    /// Builds tiny stand-ins for all layers, so the diagram is checked before the layers exist.
    fn add_layers(harness: *Harness) void {
        const stubs = harness.b.addWriteFiles();
        for (layers) |layer| {
            const allowed = harness.create_stub(stubs, layer, layer.imports);
            harness.record_step(&allowed.step, harness.b.fmt("layers.{s}", .{layer.name}));
        }
        const below = [_][]const u8{ "layout", "text", "scene", "core", "elements" };
        for (below) |name| {
            harness.add_forbidden(stubs, name, "platform");
            harness.add_forbidden(stubs, name, "gpu");
        }
        harness.add_forbidden(stubs, "stdx", "core");
        harness.add_forbidden(stubs, "layout", "core");
        harness.add_forbidden(stubs, "scene", "core");
        harness.add_forbidden(stubs, "core", "elements");
        harness.add_forbidden(stubs, "elements", "runtime");
    }

    fn add_forbidden(
        harness: *Harness,
        stubs: *Step.WriteFile,
        name: []const u8,
        import: []const u8,
    ) void {
        const b = harness.b;
        const layer = for (layers) |layer| {
            if (std.mem.eql(u8, layer.name, name)) break layer;
        } else @panic("unknown layer");
        const compile = harness.create_stub(stubs, layer, &.{import});
        compile.expect_errors = .{
            .contains = b.fmt(
                ":2:17: error: no module named '{s}' available within module 'root'",
                .{import},
            ),
        };
        harness.record_step(&compile.step, b.fmt("layers.{s}_{s}", .{ name, import }));
    }

    /// A module with the imports of `layer` whose code uses `wanted`.
    fn create_stub(
        harness: *Harness,
        stubs: *Step.WriteFile,
        layer: registry.Layer,
        wanted: []const []const u8,
    ) *Step.Compile {
        const b = harness.b;
        var text: []const u8 = "";
        var label: []const u8 = layer.name;
        for (wanted) |name| {
            text = b.fmt("{s}comptime {{\n    _ = @import(\"{s}\");\n}}\n", .{ text, name });
            label = b.fmt("{s}_{s}", .{ label, name });
        }
        const root = stubs.add(b.fmt("{s}.zig", .{label}), text);
        const module = harness.create_module(root, .debug, &.{});
        for (layer.imports) |name| {
            const empty = stubs.add(b.fmt("empty/{s}.zig", .{name}), "");
            module.addImport(name, harness.create_module(empty, .debug, &.{}));
        }
        return b.addObject(.{ .name = label, .root_module = module });
    }

    fn add_panics(harness: *Harness) void {
        const b = harness.b;
        const Case = struct { name: []const u8, message: []const u8 };
        const cases = [_]Case{
            .{ .name = "assert", .message = "assertion failed" },
            .{ .name = "allocation_after_init", .message = "allocation after init" },
            .{ .name = "double_lease", .message = "panics.Counter 0 is already leased" },
            .{ .name = "double_release", .message = "panics.Counter 0 was released twice" },
            .{ .name = "repeated_kind", .message = "panics.Counter is twice in the list" },
            .{ .name = "unlisted_kind", .message = "panics.Unfinished is not in the list" },
            .{ .name = "unfinished_view", .message = "panics.Unfinished did not close" },
            .{ .name = "drag_without_key", .message = "what hears something has no key" },
            .{ .name = "reversed_list", .message = "`.stays = .at_its_end` is for a chat" },
            .{
                .name = "change_while_describing",
                .message = "nothing can change while a view describes itself",
            },
            .{ .name = "endless_telling", .message = "handlers tell each other without end" },
            .{ .name = "telling_from_outside", .message = "was told to panics.Echo while" },
            .{ .name = "window_without_size", .message = "a window cannot open as 0 by 32" },
        };
        for (std.enums.values(Optimize)) |optimize| {
            const imports = harness.create_layers(optimize, null);
            const root = b.path("tests/panics.zig");
            const program = b.addExecutable(.{
                .name = b.fmt("panics-{t}", .{optimize}),
                .root_module = harness.create_module(root, optimize, imports),
            });
            for (cases) |case| {
                const run = run_here(b, program);
                run.addArg(case.name);
                run.expectStdErrMatch(case.message);
                run.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
                harness.record_step(&run.step, b.fmt("panics.{s}@{t}", .{ case.name, optimize }));
            }
        }
    }

    /// Wrong uses that must not compile, each with an error that says what to change.
    fn add_compile_errors(harness: *Harness) void {
        const b = harness.b;
        for (mistakes) |case| {
            const imports = harness.create_layers(.debug, null);
            const root = b.path("tests/compile_errors.zig");
            const module = harness.create_module(root, .debug, imports);
            const options = b.addOptions();
            options.addOption([]const u8, "mistake", case.name);
            module.addImport("options", options.createModule());
            const compile = b.addObject(.{ .name = case.name, .root_module = module });
            if (case.message) |message| compile.expect_errors = .{ .contains = message };
            harness.record_step(&compile.step, b.fmt("compile_errors.{s}", .{case.name}));
        }
    }

    fn add_simulation(harness: *Harness) void {
        const b = harness.b;
        var digests: [2]LazyPath = undefined;
        for (&digests, [_]Optimize{ .debug, .safe }) |*digest, optimize| {
            const simulator = b.addExecutable(.{
                .name = "simulator",
                .root_module = harness.create_simulator(optimize, null, ""),
            });
            const run = run_here(b, simulator);
            run.addArgs(&.{ "run", "--seeds", "200", "--digest" });
            digest.* = run.addOutputFileArg("digest");
            if (optimize == .debug) continue;

            const long = run_here(b, simulator);
            // Ten million events of each system, because G2.1 asks for that many.
            long.addArgs(&.{ "run", "--seed", "1000", "--seeds", "10000" });
            long.addArgs(&.{ "--processes", "4", "--ledger" });
            harness.record(long.addOutputFileArg("simulation"));

            const replay = run_here(b, simulator);
            replay.has_side_effects = true;
            replay.addArgs(&.{ "replay", "tests/regressions", "--ledger" });
            harness.record(replay.addOutputFileArg("regressions"));

            const manual = run_here(b, simulator);
            manual.addPassthruArgs();
            const help = "Run the simulator: -- run --seed 1 --seeds 1000 --events 1000";
            b.step("simulate", help).dependOn(&manual.step);
        }
        const same = run_here(b, harness.create_tool("same"));
        for (digests) |digest| same.addFileArg(digest);
        same.addArgs(&.{ "--check", "simulation.same_in_both_modes", "--ledger" });
        harness.record(same.addOutputFileArg("same"));
    }

    /// For each fault, a simulator built on a broken copy of one layer, which must notice.
    fn add_faults(harness: *Harness) void {
        const b = harness.b;
        const mutate = harness.create_tool("mutate");
        const step = b.step("faults", "Try the faults, or with -Dfault only those with that name");
        for (faults) |fault| {
            const directory = b.fmt("src/{s}", .{fault.layer});
            const change = run_here(b, mutate);
            change.addFileArg(b.path(b.fmt("{s}/{s}", .{ directory, fault.file })));
            const changed = change.addOutputFileArg(fault.file);
            change.addArgs(&.{ fault.find, fault.replace });

            const copy = b.addWriteFiles();
            // It leaves out every file whose name ends like this one, so no other may.
            const excluded = [_][]const u8{fault.file};
            _ = copy.addCopyDirectory(b.path(directory), "", .{ .exclude_extensions = &excluded });
            _ = copy.addCopyFile(changed, fault.file);
            const root = copy.getDirectory().path(b, b.fmt("{s}.zig", .{fault.layer}));

            const simulator = b.addExecutable(.{
                .name = b.fmt("fault-{s}", .{fault.name}),
                .root_module = harness.create_simulator(.debug, .{
                    .layer = fault.layer,
                    .root = root,
                }, fault.system),
            });
            const run = run_here(b, simulator);
            run.addArgs(&.{ "expect-failure", "--system", fault.system });
            run.addArgs(&.{ "--failure", fault.failure });
            run.addArgs(&.{ "--check", b.fmt("fault.{s}", .{fault.name}), "--ledger" });
            harness.record(run.addOutputFileArg("fault"));
            const wanted = harness.fault orelse "";
            if (std.mem.indexOf(u8, fault.name, wanted) != null) step.dependOn(&run.step);
        }
        if (step.dependencies.items.len > 0) return;
        const wanted = harness.fault orelse unreachable;
        step.dependOn(&b.addFail(b.fmt("no fault has {s} in its name", .{wanted})).step);
    }

    /// The example of a Mac, used in a real window that closes by itself.
    fn add_window_check(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(.safe, imports),
        };
        const view = b.path("examples/basket_view.zig");
        const stdx = for (imports) |import| {
            if (std.mem.eql(u8, import.name, "stdx")) break import;
        } else unreachable;
        const program = b.addExecutable(.{
            .name = "window-check",
            .root_module = harness.create_module(b.path("tests/macos/window_check.zig"), .safe, &.{
                gpuzi,
                stdx,
                .{ .name = "basket_view", .module = harness.create_module(view, .safe, &.{gpuzi}) },
            }),
        });
        const run = run_here(b, program);
        run.has_side_effects = true;
        run.addPassthruArgs();
        const help = "Use the basket in a window of this Mac: -- DIRECTORY for its pictures";
        b.step("window-check", help).dependOn(&run.step);
    }

    /// A field of a Mac, written in with real keys of AppKit.
    fn add_text_check(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const stdx = for (imports) |import| {
            if (std.mem.eql(u8, import.name, "stdx")) break import;
        } else unreachable;
        const program = b.addExecutable(.{
            .name = "text-check",
            .root_module = harness.create_module(b.path("tests/macos/text_check.zig"), .safe, &.{
                .{ .name = "gpuzi", .module = harness.create_public(.safe, imports) },
                stdx,
            }),
        });
        const run = run_here(b, program);
        run.has_side_effects = true;
        const help = "Write in a field in a window of this Mac";
        b.step("text-check", help).dependOn(&run.step);
    }

    /// Something that only a window of a Mac can show. It closes by itself.
    fn add_mac_check(
        harness: *Harness,
        comptime name: []const u8,
        file: std.Build.LazyPath,
        comptime what: []const u8,
    ) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const stdx = for (imports) |import| {
            if (std.mem.eql(u8, import.name, "stdx")) break import;
        } else unreachable;
        const program = b.addExecutable(.{
            .name = name ++ "-check",
            .root_module = harness.create_module(file, .safe, &.{
                .{ .name = "gpuzi", .module = harness.create_public(.safe, imports) },
                stdx,
            }),
        });
        const run = run_here(b, program);
        run.has_side_effects = true;
        run.addPassthruArgs();
        const help = "Use " ++ what ++ " on this Mac: -- DIRECTORY of its own";
        b.step(name ++ "-check", help).dependOn(&run.step);
    }

    /// A driver in software, so that every machine gives the same picture.
    fn add_golden(harness: *Harness) void {
        const b = harness.b;
        const golden = b.addExecutable(.{
            .name = "golden",
            .root_module = harness.create_golden(.safe),
        });
        golden.root_module.link_libc = true;
        if (!is_macos(harness.target)) golden.root_module.linkSystemLibrary("vulkan", .{});
        const check = run_here(b, golden);
        // It depends on the installed driver and layer, which the build cannot see.
        check.has_side_effects = true;
        check.addArgs(&.{ "check", "tests/golden", "--device", "software", "--ledger" });
        harness.record(check.addOutputFileArg("golden"));

        const run = run_here(b, golden);
        run.has_side_effects = true;
        run.addPassthruArgs();
        const help = "Compare with the reference images: -- check tests/golden --device software";
        b.step("golden", help).dependOn(&run.step);
    }

    /// The decoder of PNG against files of every kind, and damaged copies of them.
    fn add_images(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const module = harness.create_module(b.path("tests/images/images.zig"), .safe, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        module.addImport("ledger", ledger);
        module.addAnonymousImport("png_suite_expected", .{
            .root_source_file = b.path("tests/png_suite/expected.zon"),
        });
        const samples = harness.create_module(b.path("tests/svg_samples.zig"), .safe, &.{});
        module.addImport("svg_samples", samples);
        const images = b.addExecutable(.{ .name = "images", .root_module = module });
        const check = run_here(b, images);
        // PngSuite and others (ADR 0040). The build does not see what is in a directory.
        check.has_side_effects = true;
        check.addDirectoryArg(b.path("tests/png_suite"));
        check.addDirectoryArg(b.path("tests/photos"));
        check.addDirectoryArg(b.path("tests/profiles"));
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("images"));
        b.step("images", "Read image files of every kind, damaged ones and PngSuite")
            .dependOn(&check.step);
    }

    /// Animation in an app without a screen: replayed, and asleep when nothing moves (U5).
    fn add_animation(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const root = b.path("tests/animation/animation.zig");
        const module = harness.create_module(root, .safe, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        module.addImport("ledger", ledger);
        const animation = b.addExecutable(.{ .name = "animation", .root_module = module });
        const check = run_here(b, animation);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("animation"));
        b.step("animation", "Check that animation replays and sleeps").dependOn(&check.step);
    }

    fn add_text_area(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const root = b.path("tests/text_area/text_area.zig");
        const module = harness.create_module(root, .safe, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        module.addImport("ledger", ledger);
        const program = b.addExecutable(.{ .name = "text_area", .root_module = module });
        const check = run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("text_area"));
        b.step("text_area", "Check the text area with random keys against a model")
            .dependOn(&check.step);
    }

    /// Two windows of one app, which share a counter (U9, ADR 0041).
    fn add_windows(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const module = harness.create_module(b.path("tests/windows/windows.zig"), .safe, imports);
        share_test_fonts(module, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        module.addImport("ledger", ledger);
        const program = b.addExecutable(.{ .name = "windows", .root_module = module });
        const check = run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("windows"));
        b.step("windows-check", "Check that each window of an app hears its own input and rests")
            .dependOn(&check.step);
    }

    /// The gallery of phase 6 and the notes of phase 8, each one used with the keyboard alone and
    /// with the mouse alone.
    fn add_used_examples(harness: *Harness) void {
        harness.add_used("gallery", "Use the gallery with the keyboard alone and the mouse alone");
        harness.add_used("notes", "Use the notes with the keyboard alone and the mouse alone");
        harness.add_used("chat", "Use the chat with the keyboard alone and the mouse alone");
        const inspector = "tests/inspector/inspector.zig";
        harness.add_used_as("inspector", inspector, "chat", "Look at every element of the chat");
    }

    /// Other code for an app that is open: each library has another version of the same view (X3).
    fn add_reload(harness: *Harness) void {
        const b = harness.b;
        const Version = enum { first, second, third, other_state, other_behind, new_type };
        var libraries: [5]std.Build.LazyPath = undefined;
        const loaded = [_]Version{ .second, .third, .other_state, .other_behind, .new_type };
        for (loaded, &libraries) |each, *library| {
            const code = b.addLibrary(.{
                .name = b.fmt("reload-{t}", .{each}),
                .linkage = .dynamic,
                .root_module = harness.create_counted("tests/reload/code.zig", Version, each),
            });
            library.* = code.getEmittedBin();
        }
        const module = harness.create_counted("tests/reload/reload.zig", Version, .first);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .debug, &.{});
        module.addImport("ledger", ledger);
        const program = b.addExecutable(.{ .name = "reload-check", .root_module = module });
        const check = run_here(b, program);
        for (libraries) |library| check.addFileArg(library);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("reload"));
        b.step("reload-check", "Load other code in an app that is open").dependOn(&check.step);
    }

    /// Each one is compiled as if it were alone, and only in debug mode.
    fn create_counted(
        harness: *Harness,
        root: []const u8,
        comptime Version: type,
        version: Version,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(.debug, null);
        const gpuzi = harness.create_public(.debug, imports);
        const options = b.addOptions();
        options.addOption(Version, "version", version);
        const counted = harness.create_module(b.path("tests/reload/counted.zig"), .debug, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "version", .module = options.createModule() },
        });
        const module = harness.create_module(b.path(root), .debug, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "counted", .module = counted },
        });
        share_test_fonts(module, imports);
        return module;
    }

    fn add_used(harness: *Harness, comptime name: []const u8, help: []const u8) void {
        harness.add_used_as(name, "tests/" ++ name ++ "/" ++ name ++ ".zig", name, help);
    }

    /// `example` is the one that is used.
    fn add_used_as(
        harness: *Harness,
        comptime name: []const u8,
        check_path: []const u8,
        comptime example: []const u8,
        help: []const u8,
    ) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const with_gpuzi: []const Module.Import = &.{.{ .name = "gpuzi", .module = gpuzi }};
        const view = b.path("examples/" ++ example ++ "_view.zig");
        const check_file = b.path(check_path);
        const module = harness.create_module(check_file, .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{
                .name = example ++ "_view",
                .module = harness.create_module(view, .safe, with_gpuzi),
            },
            .{
                .name = "stage",
                .module = harness.create_module(b.path("tests/stage.zig"), .safe, with_gpuzi),
            },
            .{
                .name = "ledger",
                .module = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{}),
            },
        });
        share_test_fonts(module, imports);
        const program = b.addExecutable(.{ .name = name ++ "-check", .root_module = module });
        const check = run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg(name));
        b.step(name ++ "-check", help).dependOn(&check.step);
    }

    fn add_portals(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const module = harness.create_module(b.path("tests/portals/portals.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{
                .name = "stage",
                .module = harness.create_module(b.path("tests/stage.zig"), .safe, &.{
                    .{ .name = "gpuzi", .module = gpuzi },
                }),
            },
            .{
                .name = "ledger",
                .module = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{}),
            },
        });
        harness.add_far_end(module, imports);
        const program = b.addExecutable(.{ .name = "portals-check", .root_module = module });
        const check = run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("portals"));
        const help = "Ask a desktop of our own for files, links and notices";
        b.step("portals-check", help).dependOn(&check.step);
    }

    /// Pictures from one app to another (U21).
    fn add_clipboard(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const stage = harness.create_module(b.path("tests/stage.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        const module = harness.create_module(b.path("tests/clipboard/clipboard.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "stage", .module = stage },
            .{ .name = "ledger", .module = ledger },
        });
        const program = b.addExecutable(.{ .name = "clipboard-check", .root_module = module });
        const check = run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("clipboard"));
        const help = "Copy and paste pictures between two apps";
        b.step("clipboard-check", help).dependOn(&check.step);
    }

    /// Two apps, and a desktop of our own between them (U8).
    fn add_dragging(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const stage = harness.create_module(b.path("tests/stage.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        const module = harness.create_module(b.path("tests/dragging/dragging.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "stage", .module = stage },
            .{ .name = "ledger", .module = ledger },
        });
        for (imports) |layer| {
            if (std.mem.eql(u8, layer.name, "platform")) module.addImport("platform", layer.module);
        }
        const program = b.addExecutable(.{ .name = "dragging-check", .root_module = module });
        const check = run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("dragging"));
        const help = "Drag files and texts between two apps";
        b.step("dragging-check", help).dependOn(&check.step);
    }

    /// For a check that is the other end of a bus of the app.
    fn add_far_end(harness: *Harness, module: *Module, imports: []const Module.Import) void {
        const platform = for (imports) |layer| {
            if (std.mem.eql(u8, layer.name, "platform")) break layer.module;
        } else unreachable;
        module.addImport("platform", platform);
        const far_end = harness.b.path("tests/far_end.zig");
        module.addImport("far_end", harness.create_module(far_end, .safe, &.{
            .{ .name = "platform", .module = platform },
        }));
    }

    /// All that an app can name, against what was written down (R7).
    fn add_api(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const ledger = b.path("tools/ledger.zig");
        const module = harness.create_module(b.path("tests/api/api.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = harness.create_public(.safe, imports) },
            .{ .name = "ledger", .module = harness.create_module(ledger, .safe, &.{}) },
        });
        const program = b.addExecutable(.{ .name = "api", .root_module = module });
        const check = run_here(b, program);
        check.addFileArg(b.path("docs/api.txt"));
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("api"));
        const by_hand = run_here(b, program);
        by_hand.addArg("docs/api.txt");
        by_hand.has_side_effects = true;
        by_hand.addPassthruArgs();
        const help = "Compare the interface with docs/api.txt: -- --write keeps the new one";
        b.step("api", help).dependOn(&by_hand.step);
    }

    /// The gallery, read and used by a screen reader of our own (U18).
    fn add_accessibility(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const with_gpuzi: []const Module.Import = &.{.{ .name = "gpuzi", .module = gpuzi }};
        const view = b.path("examples/gallery_view.zig");
        const stage = b.path("tests/stage.zig");
        const ledger = b.path("tools/ledger.zig");
        const check_file = b.path("tests/accessibility/accessibility.zig");
        const module = harness.create_module(check_file, .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "gallery_view", .module = harness.create_module(view, .safe, with_gpuzi) },
            .{ .name = "stage", .module = harness.create_module(stage, .safe, with_gpuzi) },
            .{ .name = "ledger", .module = harness.create_module(ledger, .safe, &.{}) },
        });
        share_test_fonts(module, imports);
        harness.add_far_end(module, imports);
        const program = b.addExecutable(.{ .name = "accessibility-check", .root_module = module });
        const check = run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("accessibility"));
        const help = "Read and use the gallery as a screen reader does";
        b.step("accessibility-check", help).dependOn(&check.step);
    }

    fn create_golden(harness: *Harness, optimize: Optimize) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, null);
        const on_mac = is_macos(harness.target);
        const root = if (on_mac) "tests/golden/golden_macos.zig" else "tests/golden/golden.zig";
        const module = harness.create_module(b.path(root), optimize, imports);
        if (!on_mac) module.addImport("vulkan", vulkan_bindings(b));
        share_test_fonts(module, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        module.addImport("ledger", ledger);
        // The gallery of phase 6, which is written with the public module.
        const gpuzi = harness.create_public(optimize, imports);
        module.addImport("gpuzi", gpuzi);
        const view = harness.create_module(b.path("examples/gallery_view.zig"), optimize, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        module.addImport("gallery_view", view);
        // And the notes of phase 8.
        const notes = harness.create_module(b.path("examples/notes_view.zig"), optimize, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        module.addImport("notes_view", notes);
        // And the chat of phase 10.
        const chat = harness.create_module(b.path("examples/chat_view.zig"), optimize, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        module.addImport("chat_view", chat);
        const samples = harness.create_module(b.path("tests/svg_samples.zig"), optimize, &.{});
        module.addImport("svg_samples", samples);
        const photos = harness.create_module(b.path("tests/photo_samples.zig"), optimize, &.{});
        module.addImport("photo_samples", photos);
        return module;
    }

    /// Compares the layout with the one of a browser, in the cases of somebody else.
    fn add_taffy(harness: *Harness) void {
        const b = harness.b;
        const taffy = b.addExecutable(.{
            .name = "taffy",
            .root_module = harness.create_taffy(.safe),
        });
        const check = run_here(b, taffy);
        for ([_][]const u8{ "cases", "left_out", "exact" }) |name| {
            check.addFileArg(b.path(b.fmt("tests/taffy/{s}.zon", .{name})));
        }
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("taffy"));
        b.step("taffy", "Compare the layout with the cases of Taffy").dependOn(&check.step);

        const update = run_here(b, harness.create_tool("taffy_cases"));
        update.has_side_effects = true;
        update.addPassthruArgs();
        const help = "Write the cases of Taffy again: -- DIRECTORY, with its repository";
        b.step("taffy-cases", help).dependOn(&update.step);
    }

    fn create_taffy(harness: *Harness, optimize: Optimize) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, null);
        const module = harness.create_module(b.path("tests/taffy/taffy.zig"), optimize, imports);
        const tools = [_][]const u8{ "ledger", "taffy_format" };
        for (tools) |name| {
            const root = b.path(b.fmt("tools/{s}.zig", .{name}));
            module.addImport(name, harness.create_module(root, optimize, &.{}));
        }
        return module;
    }

    /// Everything that Unicode publishes to test its rules, and the tables made from its files.
    fn add_unicode(harness: *Harness) void {
        const b = harness.b;
        const data = b.path("tests/unicode/data");
        const root = b.path("tests/unicode/conformance.zig");
        const imports = harness.create_layers(.safe, null);
        const conformance = b.addExecutable(.{
            .name = "conformance",
            .root_module = harness.create_module(root, .safe, imports),
        });
        share_test_fonts(conformance.root_module, imports);
        for ([_][]const u8{ "gzip", "ledger" }) |name| {
            const path = b.path(b.fmt("tools/{s}.zig", .{name}));
            conformance.root_module.addImport(name, harness.create_module(path, .safe, &.{}));
        }
        const check = run_here(b, conformance);
        // The build sees the name of the directory, not what is in it.
        check.has_side_effects = true;
        check.addDirectoryArg(data);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("unicode"));
        const step = b.step("unicode", "Run the official tests of Unicode and check its tables");
        step.dependOn(&check.step);

        const tool = harness.create_tool("unicode_tables");
        const properties = b.path("src/text/properties.zig");
        const imported = harness.create_module(properties, .safe, &.{});
        tool.root_module.addImport("properties", imported);
        const make = run_here(b, tool);
        make.has_side_effects = true;
        make.addDirectoryArg(data);
        const name = "src/text/unicode_tables.zig";
        const made = make.addOutputFileArg("unicode_tables.zig");
        const same = run_here(b, harness.create_tool("same"));
        same.addFileArg(made);
        same.addFileArg(b.path(name));
        same.addArgs(&.{ "--check", "text.unicode_tables", "--ledger" });
        harness.record(same.addOutputFileArg("same"));
        step.dependOn(&same.step);
        const update = b.addUpdateSourceFiles();
        update.addCopyFileToSource(made, name);
        b.step("unicode-tables", "Make the tables of Unicode again").dependOn(&update.step);
    }

    /// The examples that test themselves, without a desktop.
    fn add_example_checks(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(.safe, imports),
        };
        const program = b.addExecutable(.{
            .name = "bar-check",
            .root_module = harness.create_module(b.path("examples/bar.zig"), .safe, &.{gpuzi}),
        });
        const run = run_here(b, program);
        run.addArg("--check");
        run.addFileArg(b.path("tests/fonts/latin.ttf"));
        run.expectExitCode(0);
        harness.record_step(&run.step, "examples.bar");
        const step = b.step("check-examples", "Run the examples that test themselves");
        step.dependOn(&run.step);
        const view = b.path("examples/bar_view.zig");
        harness.add_test(step, "bar", harness.create_module(view, .safe, &.{gpuzi}));
        const basket = b.path("examples/basket_view.zig");
        harness.add_test(step, "basket", harness.create_module(basket, .safe, &.{gpuzi}));
    }

    /// Uses each program of the guide without a desktop, and looks for the code that the documents
    /// show in the files that it comes from.
    fn add_guide(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("check-guide", "Use the programs of docs/guide and check its code");
        const documents = run_here(b, harness.create_tool("guide"));
        documents.addArg("docs/guide");
        documents.has_side_effects = true;
        documents.expectExitCode(0);
        step.dependOn(&documents.step);
        harness.examples.dependOn(&documents.step);
        // As an app is while somebody writes it, with what only a debug build looks at.
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(.debug, harness.create_layers(.debug, null)),
        };
        for (guide_examples) |each| {
            const module = harness.create_module(b.path(each.root), .debug, &.{gpuzi});
            harness.add_test(step, each.name, module);
        }
    }

    /// The search tool of G4.1, used only with keys.
    fn add_search_check(harness: *Harness) void {
        const b = harness.b;
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(.safe, harness.create_layers(.safe, null)),
        };
        const program = b.addExecutable(.{
            .name = "search-check",
            .root_module = harness.create_module(b.path("examples/search.zig"), .safe, &.{gpuzi}),
        });
        const run = run_here(b, program);
        run.addArg("--check");
        run.addFileArg(b.path("tests/fonts/latin.ttf"));
        run.expectExitCode(0);
        harness.record_step(&run.step, "examples.search.keyboard_only");
    }

    /// Copies only the published files next to a small project, and builds that project.
    fn add_external_consumer(harness: *Harness) void {
        const b = harness.b;
        const files = b.addWriteFiles();
        inline for (manifest.paths) |path| {
            const is_file = std.mem.eql(u8, path, "LICENSE") or
                std.mem.indexOfScalar(u8, path, '.') != null;
            if (is_file) {
                _ = files.addCopyFile(b.path(path), "package/" ++ path);
            } else {
                _ = files.addCopyDirectory(b.path(path), "package/" ++ path, .{});
            }
        }
        _ = files.addCopyDirectory(b.path("tests/external_consumer"), "consumer", .{});
        _ = files.addCopyFile(b.path("tests/fonts/latin.ttf"), "consumer/src/font.ttf");
        const run = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "--cache-dir" });
        run.setCwd(files.getDirectory().path(b, "consumer"));
        _ = run.addOutputDirectoryArg("cache");
        run.has_side_effects = true;
        run.expectExitCode(0);
        harness.record_step(&run.step, "external_consumer");
        harness.record_step(&run.step, "external_consumer.counter");
    }

    /// Not a check: how long things take depends on the computer and on what else it does.
    fn add_measurements(harness: *Harness) void {
        const b = harness.b;
        for (measurements_all) |tool| {
            const imports = harness.create_layers(.fast, null);
            const module = harness.create_module(b.path(tool.root), .fast, imports);
            share_test_fonts(module, imports);
            // It uses the search tool, which only sees what any app sees.
            const search = harness.create_module(b.path("examples/search.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("search", search);
            const dashboard = harness.create_module(b.path("bench/dashboard.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("dashboard", dashboard);
            const chat = harness.create_module(b.path("examples/chat_view.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("chat", chat);
            const notes = harness.create_module(b.path("examples/notes_view.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("notes", notes);
            const ledger = harness.create_module(b.path("tools/ledger.zig"), .fast, &.{});
            module.addImport("ledger", ledger);
            const measure = b.addExecutable(.{ .name = tool.name, .root_module = module });
            // Only looked at, not written: nobody runs these for months.
            const looked_at = b.addExecutable(.{ .name = tool.name, .root_module = module });
            harness.examples.dependOn(&looked_at.step);
            const run = run_here(b, measure);
            run.has_side_effects = true;
            run.addPassthruArgs();
            b.step(tool.name, tool.help).dependOn(&run.step);
            if (!std.mem.eql(u8, tool.name, measure_long)) continue;
            // The only one with limits that a computer can tell by itself.
            const check = run_here(b, measure);
            check.addArg("--ledger");
            harness.record(check.addOutputFileArg("measure-long"));
        }
    }

    /// The app of gui-bench, which compares frameworks. Always as fast as it can be.
    fn add_comparison(harness: *Harness) void {
        const b = harness.b;
        const program = b.addExecutable(.{
            .name = "gpuzi-bench",
            .root_module = harness.create_dashboard(.fast),
        });
        const run = run_here(b, program);
        run.addPassthruArgs();
        b.step("dashboard", "Open the app of gui-bench: -- --scenario list --rows 1000")
            .dependOn(&run.step);
        b.step("dashboard-app", "Build the app of gui-bench into zig-out/bin")
            .dependOn(&b.addInstallArtifact(program, .{}).step);
        const step = b.step("check-dashboard", "Test the app of gui-bench");
        harness.add_test(step, "dashboard", harness.create_dashboard(.safe));
    }

    fn create_dashboard(harness: *Harness, optimize: Optimize) *Module {
        const imports = harness.create_layers(optimize, null);
        return harness.create_module(harness.b.path("bench/dashboard.zig"), optimize, &.{.{
            .name = "gpuzi",
            .module = harness.create_public(optimize, imports),
        }});
    }

    fn add_plan(harness: *Harness) void {
        const b = harness.b;
        const plan = harness.create_tool("plan");
        const digest = run_here(b, plan);
        digest.addArg("digest");
        digest.has_side_effects = true;
        digest.stdio = .inherit;
        b.step("source-digest", "Identify the current source").dependOn(&digest.step);

        const Command = struct { name: []const u8, step: []const u8, help: []const u8 };
        const commands = [_]Command{
            .{ .name = "verify", .step = "ci", .help = "Run every check and verify the plan" },
            .{ .name = "gate", .step = "gate", .help = "List what is missing to close the phase" },
        };
        for (commands) |command| {
            const run = run_here(b, plan);
            run.addArg(command.name);
            for (harness.checks.items) |ledger| {
                run.addArg("--ledger");
                run.addFileArg(ledger);
            }
            run.has_side_effects = true;
            run.stdio = .inherit;
            const step = b.step(command.step, command.help);
            step.dependOn(&run.step);
            if (std.mem.eql(u8, command.step, "ci")) {
                step.dependOn(harness.examples);
                b.default_step = step;
            }
        }
    }
};
