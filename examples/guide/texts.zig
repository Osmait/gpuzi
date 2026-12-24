//! Texts: sizes, colors, words that look different, links, and what happens without room.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// In the order of `options.fonts`.
const Family = enum(u8) { plain, bold, mono };

const title: gpuzi.Text.Style = .{
    .family = @backingInt(Family.bold),
    .size = 24,
    .color = theme.text.color,
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { is_open: bool = false } = .{},

    pub fn open(page: *Page, context: *Context) void {
        page.state.is_open = true;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 12 } });
        try builder.leaf(.{ .text = .{ .bytes = "Release notes", .style = title } });
        try builder.say(.{ .role = .heading });
        try add_paragraph(builder, context.on(.open));
        try add_file_name(builder);
        try add_spelling(builder);
        if (page.state.is_open) {
            try builder.leaf(.{ .text = .{ .bytes = "It is open", .style = theme.text } });
        }
        builder.close();
    }
};

/// The places are in bytes, so they are written next to the words that they are about.
fn add_paragraph(builder: *gpuzi.Builder, on_click: gpuzi.Handler) !void {
    const words = [_][]const u8{ "This version is ", "much faster", ". See ", "the list", "." };
    const bytes = words[0] ++ words[1] ++ words[2] ++ words[3] ++ words[4];
    const bold_start = words[0].len;
    const link_start = bold_start + words[1].len + words[2].len;
    try builder.leaf(.{ .text = .{ .bytes = bytes, .style = theme.text, .parts = &.{
        .{
            .start = bold_start,
            .end = bold_start + words[1].len,
            .family = @backingInt(Family.bold),
        },
        .{
            .start = link_start,
            .end = link_start + words[3].len,
            .color = theme.accent,
            .is_underlined = true,
            .on_click = on_click,
        },
    } } });
}

/// One line, which ends in "…" when it does not fit.
fn add_file_name(builder: *gpuzi.Builder) !void {
    var style = theme.text;
    style.family = @backingInt(Family.mono);
    style.wraps = false;
    style.has_ellipsis = true;
    try builder.leaf(.{
        .style = .{ .width = .{ .points = 160 } },
        .text = .{ .bytes = "a-file-with-a-long-name.tar.gz", .style = style },
    });
}

/// What somebody wrote, with a wave under the word that is wrong and the note after it paler.
fn add_spelling(builder: *gpuzi.Builder) !void {
    const words = [_][]const u8{ "It ", "recieves", " a file", "  suggested by you" };
    const wrong_start = words[0].len;
    const note_start = wrong_start + words[1].len + words[2].len;
    try builder.leaf(.{ .text = .{
        .bytes = words[0] ++ words[1] ++ words[2] ++ words[3],
        .style = theme.text,
        .parts = &.{
            .{
                .start = wrong_start,
                .end = wrong_start + words[1].len,
                .is_underlined = true,
                .under = .{ .color = theme.accent, .is_wavy = true },
            },
            .{ .start = note_start, .end = note_start + words[3].len, .opacity = 0.5 },
        },
    } });
}

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    .fonts = .{ .families = &.{
        .{ .name = "sans-serif" },
        .{ .name = "sans-serif", .weight = 700 },
        .{ .name = "monospace" },
    } },
};

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Texts", .app_id = "org.example.texts" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "texts: a link inside of a text is clicked by itself" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Page, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    const paragraph = person.find("This version is much faster. See the list.").?;
    // At its start there is no link.
    try person.clicks_at(paragraph.x + 4, paragraph.y + paragraph.height / 2);
    try expect(!person.sees("It is open"));
    // Its letters are not all as wide, so somewhere to the right of the middle it is there.
    for (0..100) |step| {
        const x = paragraph.x + @as(f32, @floatFromInt(step * 4));
        try person.clicks_at(x, paragraph.y + paragraph.height / 2);
        if (person.sees("It is open")) break;
    }
    try expect(person.sees("It is open"));
}
