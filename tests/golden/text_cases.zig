//! Windows with texts, from the description of a view to the pixels, with the fonts of the tests.

const std = @import("std");
const core = @import("core");
const files = @import("test_fonts");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const text = @import("text");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");
const Color = scene.Color;

pub const all = [_]Case{
    .{ .name = "text_scripts", .build = scripts },
    .{ .name = "text_larger_screen", .build = larger_screen },
    .{ .name = "text_lines", .build = lines },
    .{ .name = "styles", .build = styles },
};

const white: Color = .{ .red = 240, .green = 240, .blue = 250 };
const black: Color = .{ .red = 20, .green = 20, .blue = 30 };
const green: Color = .{ .red = 120, .green = 210, .blue = 140 };
const gray: Color = .{ .red = 70, .green = 70, .blue = 90 };

const yellow: Color = .{ .red = 230, .green = 200, .blue = 90 };

const Contents = enum { scripts, lines, styles };

const Window = struct {
    state: struct { contents: Contents },

    pub fn describe(
        window: *const Window,
        _: *const core.Context(Window),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .padding = .all(4), .gap = 2 } });
        switch (window.state.contents) {
            .scripts => {
                try builder.leaf(write("tiếng Việt", .{ .size = 18, .color = white }));
                try builder.leaf(write("مرحبا", .{ .size = 18, .color = green }));
                try builder.leaf(write("a مرحبا b Việt 😀", .{ .size = 14, .color = white }));
                var dark = write("AVATAR fi 1.0", .{ .size = 11, .color = black });
                dark.fill = white;
                dark.radius = 4;
                dark.style.padding = .all(3);
                try builder.leaf(dark);
            },
            .lines => {
                const phrase = "words go to the next line";
                for (std.enums.values(core.TextAlignment)) |alignment| {
                    var box = write(phrase, .{
                        .size = 10,
                        .color = white,
                        .alignment = alignment,
                    });
                    box.fill = gray;
                    box.style.width = .{ .points = 70 };
                    try builder.leaf(box);
                }
            },
            .styles => try write_styles(builder),
        }
        builder.close();
    }

    fn write(bytes: []const u8, style: core.Text.Style) core.Element {
        return .{ .text = .{ .bytes = bytes, .style = style }, .style = .{ .shrink = 0 } };
    }
};

/// A paragraph with everything that a part may say, and two lines that are cut.
fn write_styles(builder: *core.Builder) !void {
    const phrase = "Small, large and a link, marked or struck out";
    var parts = [_]core.Text.Part{
        part_of(phrase, "large"),
        part_of(phrase, "a link"),
        part_of(phrase, "marked"),
        part_of(phrase, "struck out"),
    };
    parts[0].scale = 1.8;
    parts[1].color = green;
    parts[1].is_underlined = true;
    parts[2].color = black;
    parts[2].fill = yellow;
    parts[3].is_struck = true;
    parts[3].scale = 0.8;
    var paragraph = Window.write(phrase, .{ .size = 11, .color = white, .line_height = 1.2 });
    paragraph.text.?.parts = &parts;
    paragraph.style.width = .{ .points = 120 };
    try builder.leaf(paragraph);
    for ([_][]const u8{ "A name that does not fit", "مرحبا العالم مرحبا" }) |name| {
        var line = Window.write(name, .{
            .size = 11,
            .color = white,
            .wraps = false,
            .has_ellipsis = true,
        });
        line.fill = gray;
        line.style.width = .{ .points = 70 };
        try builder.leaf(line);
    }
}

fn part_of(phrase: []const u8, words: []const u8) core.Text.Part {
    const start: u32 = @intCast(std.mem.find(u8, phrase, words).?);
    return .{ .start = start, .end = start + @as(u32, @intCast(words.len)) };
}

fn scripts(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    try draw(.scripts, 120, target, glyphs);
}

fn styles(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    try draw(.styles, 120, target, glyphs);
}

/// The same on a screen where everything is a quarter larger.
fn larger_screen(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    try draw(.scripts, 150, target, glyphs);
}

fn lines(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    try draw(.lines, 120, target, glyphs);
}

fn draw(
    contents: Contents,
    scale_120: u32,
    target: *scene.Scene,
    glyphs: *gpu.Glyphs,
) !void {
    const gpa = std.heap.page_allocator;
    var nothing: u8 = 0;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{.of(Window, 1)},
        .limits = .{ .nodes = 64, .glyphs = 1_024 },
        .fonts = .{ .source = .{ .context = &nothing, .find = &find, .load = &load } },
    });
    defer ui.deinit(gpa);
    ui.show(try ui.store.create(Window, .{ .state = .{ .contents = contents } }));
    const view = ui.view();
    const wish = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = cases.width, .height = cases.height },
            .scale_120 = scale_120,
        },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.LettersMissing;
}

fn find(_: *anyopaque, wanted: text.FontSource.Wanted, previous: ?u32) ?u32 {
    return files.find(wanted.code, wanted.is_emoji, previous);
}

fn load(_: *anyopaque, candidate: u32) ?text.FontFile {
    return .{ .bytes = files.all[candidate] };
}
