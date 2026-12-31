//! The modules of gpuzi, and what each one needs of the system.

const std = @import("std");
const manifest = @import("../build.zig.zon");
const registry = @import("../tools/registry.zig");
const text_libraries = @import("../tools/text_libraries.zig");
const Scanner = @import("wayland").Scanner;

const LazyPath = std.Build.LazyPath;
const Module = std.Build.Module;
const Optimize = std.builtin.Optimize;
const Step = std.Build.Step;

const layers: []const registry.Layer = @import("../plan/layers.zon");

pub fn create_public_module(b: *std.Build, layer_options: LayerOptions) *Module {
    const options = b.addOptions();
    options.addOption([]const u8, "version", manifest.version);
    const module = b.addModule("gpuzi", .{
        .root_source_file = b.path("src/gpuzi.zig"),
        .target = layer_options.target,
        .optimize = layer_options.optimize,
        .imports = create_all_layers(b, layer_options),
    });
    module.addImport("options", options.createModule());
    name_notices(b, layer_options);
    return module;
}

/// Before the name of each license that goes with an app, among the files that this package names.
pub const notice_mark = "license of ";

/// What an app that is given to others has inside, for `add_bundle`.
fn name_notices(b: *std.Build, options: LayerOptions) void {
    b.addNamedLazyPath(notice_mark ++ "gpuzi", b.path("LICENSE"));
    b.addNamedLazyPath(notice_mark ++ "vulkan-zig", bindings_of_vulkan(b).path("LICENSE"));
    const vulkan = b.dependency("vulkan_headers", .{});
    b.addNamedLazyPath(notice_mark ++ "Vulkan-Headers", vulkan.path("LICENSES/MIT.txt"));
    const unicode = b.path("src/text/UNICODE-LICENSE.txt");
    b.addNamedLazyPath(notice_mark ++ "the tables of Unicode", unicode);
    if (options.target.result.os.tag == .linux) {
        const wayland = b.dependency("wayland", .{});
        b.addNamedLazyPath(notice_mark ++ "zig-wayland", wayland.path("LICENSE"));
        const protocols = b.path("src/platform/protocols/LICENSES.txt");
        b.addNamedLazyPath(notice_mark ++ "the protocols of Wayland", protocols);
    }
    if (!has_text_inside(options)) return;
    const drawing = b.lazyDependency("freetype", .{}) orelse return;
    const shaping = b.lazyDependency("harfbuzz", .{}) orelse return;
    b.addNamedLazyPath(notice_mark ++ "FreeType", drawing.path("docs/FTL.TXT"));
    b.addNamedLazyPath(notice_mark ++ "HarfBuzz", shaping.path("COPYING"));
}

/// On Linux Fontconfig brings FreeType with it, and an app cannot have two.
fn has_text_inside(options: LayerOptions) bool {
    const target = options.target;
    return is_windows(target) or (options.has_own_text and is_macos(target));
}

pub fn vulkan_bindings(b: *std.Build) *Module {
    return bindings_of_vulkan(b).module("vulkan-zig");
}

fn bindings_of_vulkan(b: *std.Build) *std.Build.Dependency {
    const registry_file = b.dependency("vulkan_headers", .{}).path("registry/vk.xml");
    return b.dependency("vulkan", .{ .registry = registry_file });
}

/// Stands in for the real source of one layer.
pub const Replacement = struct { layer: []const u8, root: LazyPath };

pub const LayerOptions = struct {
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
pub fn create_all_layers(b: *std.Build, options: LayerOptions) []const Module.Import {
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
        const has_fonts_in_tests = std.mem.eql(u8, layer.name, "text") or
            std.mem.eql(u8, layer.name, "platform") or std.mem.eql(u8, layer.name, "runtime");
        if (has_fonts_in_tests and options.with_tests) {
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
        modules.append(b.graph.arena, .{ .name = layer.name, .module = module }) catch
            @panic("OOM");
    }
    return modules.items;
}

/// What each layer needs of the system.
pub fn add_libraries(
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
pub fn is_macos(target: std.Build.ResolvedTarget) bool {
    return target.result.os.tag == .macos;
}

pub fn is_windows(target: std.Build.ResolvedTarget) bool {
    return target.result.os.tag == .windows;
}

/// All that a Mac needs is part of it, so nothing is looked for. Foundation brings the runtime of
/// Objective-C with it.
pub fn add_frameworks(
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

pub fn add_platform_imports(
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

pub fn add_wayland_imports(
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
pub fn add_text_imports(b: *std.Build, module: *Module, options: LayerOptions) void {
    const target = options.target;
    if (has_text_inside(options)) {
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

pub const text_names = [_][]const u8{ "harfbuzz", "freetype2" };

pub fn text_headers(b: *std.Build, target: std.Build.ResolvedTarget) *Step.TranslateC {
    return translate_headers(b, target, "src/text/libraries.h", &text_names);
}

/// The same module that the tests of the layers read, because a file may be only in one.
pub fn share_test_fonts(module: *Module, layer_imports: []const Module.Import) void {
    for (layer_imports) |layer| {
        const fonts = layer.module.import_table.get("test_fonts") orelse continue;
        return module.addImport("test_fonts", fonts);
    }
}

/// Zig reads the headers of the system, so nobody has to copy them by hand.
pub fn add_headers(
    b: *std.Build,
    module: *Module,
    target: std.Build.ResolvedTarget,
    path: []const u8,
    libraries: []const []const u8,
) void {
    for (libraries) |name| module.linkSystemLibrary(name, .{});
    module.addImport("libraries", translate_headers(b, target, path, libraries).createModule());
}

pub fn translate_headers(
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
pub fn run_here(b: *std.Build, program: *std.Build.Step.Compile) *std.Build.Step.Run {
    const run = b.addRunArtifact(program);
    run.setCwd(b.path("."));
    return run;
}

/// The bindings and the compiled shaders that `src/gpu` embeds.
pub fn add_gpu_imports(b: *std.Build, module: *Module, target: std.Build.ResolvedTarget) void {
    // The shader for Metal is a source that the system compiles when the app starts.
    if (is_macos(target)) {
        const names = [_][]const u8{
            "CoreGraphics", "CoreVideo", "IOSurface", "Metal", "QuartzCore",
        };
        return add_frameworks(b, module, target, &names);
    }
    module.addImport("vulkan", vulkan_bindings(b));
    const shaders = [_][]const u8{
        "primitive.vert", "primitive.frag", "primitive_stripes.frag",
        "cut.vert",       "cut.frag",       "count.vert",
        "count.frag",
    };
    for (shaders) |name| {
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
