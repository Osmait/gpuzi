//! What can be opened and measured by hand: each example, each window of the guide and each tool
//! that tells times.

const std = @import("std");
const manifest = @import("../build.zig.zon");
const examples = @import("examples.zig");
const library = @import("library.zig");

const Module = std.Build.Module;
const Optimize = std.builtin.Optimize;

const Example = struct { name: []const u8, root: []const u8, help: []const u8 };

const examples_all = [_]Example{
    .{
        .name = "rectangles",
        .root = "examples/rectangles.zig",
        .help = "Open a thousand rectangles and ten shadows that move",
    },
    .{
        .name = "lights",
        .root = "examples/lights.zig",
        .help = "Open a game of putting out lights",
    },
    .{
        .name = "counter",
        .root = "examples/counter.zig",
        .help = "Open a counter, with text in three directions of writing",
    },
    .{
        .name = "bar",
        .root = "examples/bar.zig",
        .help = "Open a bar for Hyprland",
    },
    .{
        .name = "search",
        .root = "examples/search.zig",
        .help = "Open a search over 3,000 records, for the keyboard",
    },
    .{
        .name = "gallery",
        .root = "examples/gallery.zig",
        .help = "Open every control, with a select whose list is a popup",
    },
    .{
        .name = "windows",
        .root = "examples/windows.zig",
        .help = "Open two windows that share a count",
    },
    .{
        .name = "notes",
        .root = "examples/notes.zig",
        .help = "Open an editor of notes, with menus, styles and a title bar",
    },
    .{
        .name = "shelf",
        .root = "examples/shelf.zig",
        .help = "Open a place to drag files and a picture from and to",
    },
    .{
        .name = "basket",
        .root = "examples/basket.zig",
        .help = "Open a counter and a list, the example that also runs on a Mac",
    },
    .{
        .name = "chat",
        .root = "examples/chat.zig",
        .help = "Open a chat, with long messages, photos and a chart",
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
        .name = "first",
        .file = "first.zig",
        .help = "Open the counter of the README",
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
        .name = "inside",
        .file = "inside.zig",
        .help = "Open the notes whose side bar goes up to the top edge, of the guide",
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
pub const measure_long = "measure-long";

pub const measurements_all = [_]struct { name: []const u8, root: []const u8, help: []const u8 }{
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

pub const guide_examples = named: {
    var all: [guide_all.len]Example = undefined;
    for (guide_all, &all) |each, *example| example.* = .{
        .name = "guide-" ++ each.name,
        .root = "examples/guide/" ++ each.file,
        .help = each.help,
    };
    break :named all;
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

pub fn add_examples(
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
        const run = library.run_here(b, example);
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
pub fn add_mac_app(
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
    const tool = b.addExecutable(.{ .name = "mac_app", .root_module = module });
    const make = library.run_here(b, tool);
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

pub fn create_mac_app_tool(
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
