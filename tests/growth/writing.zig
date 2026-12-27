//! Moving, choosing and writing in a long text, at both of its ends.

const std = @import("std");
const gpuzi = @import("gpuzi");
const files = @import("test_fonts");
const growth = @import("growth.zig");
const Input = gpuzi.testing.Input;
const Person = gpuzi.testing.Person;
const Report = growth.Report;

pub const name = "growth.writing";

const Shape = struct {
    name: []const u8,
    piece: []const u8,
    /// A letter in a paragraph shapes all of it again (ADR 0067).
    has_paragraphs: bool = false,
    /// Where nothing says that a word starts, or half of a flag, without reading all before it.
    has_words: bool = true,
    has_characters: bool = true,
    /// Larger than the part of a paragraph that is shaped again. The font of the test does not have
    /// some letters, and those cost more, so below it both sizes would differ by that.
    size_small: u32 = 2_000,
};

const shapes = [_]Shape{
    .{ .name = "letters", .piece = "a", .has_words = false },
    .{ .name = "words", .piece = "some words " },
    .{ .name = "accents", .piece = "ñandú " },
    .{ .name = "signs", .piece = "a,b.(c) " },
    .{ .name = "commas", .piece = "a," },
    .{ .name = "russian commas", .piece = "я,", .size_small = 8_000 },
    .{ .name = "names", .piece = "_a,1.a\"" },
    .{ .name = "lines", .piece = "a line of words\n", .has_paragraphs = true },
    .{ .name = "breaks", .piece = "\n", .has_paragraphs = true, .has_words = false },
    .{ .name = "windows breaks", .piece = "ab\r\n", .has_paragraphs = true },
    .{ .name = "chinese", .piece = "漢字" },
    .{ .name = "russian", .piece = "слово ", .size_small = 8_000 },
    .{ .name = "korean", .piece = "한국어 단어 " },
    .{ .name = "syllables", .piece = "한국", .has_words = false },
    .{ .name = "arabic", .piece = "سلام " },
    .{ .name = "thai", .piece = "ภาษา", .has_words = false },
    .{ .name = "flags", .piece = "🇪🇸", .has_words = false, .has_characters = false },
    .{ .name = "marks", .piece = "e\u{301}", .has_words = false },
};

const Act = struct {
    stroke: []const u8,
    /// All of the paragraph is shaped again.
    writes: bool = false,
    finds_words: bool = false,
};
const strokes = [_]Act{
    .{ .stroke = "left" },
    .{ .stroke = "right" },
    .{ .stroke = "primary+left", .finds_words = true },
    .{ .stroke = "primary+right", .finds_words = true },
    .{ .stroke = "shift+left" },
    .{ .stroke = "up" },
    .{ .stroke = "down" },
    .{ .stroke = "shift+up" },
    .{ .stroke = "home" },
    .{ .stroke = "end" },
    .{ .stroke = "page_up" },
    .{ .stroke = "page_down" },
    .{ .stroke = "backspace", .writes = true },
    .{ .stroke = "delete", .writes = true },
    .{ .stroke = "primary+backspace", .writes = true, .finds_words = true },
    .{ .stroke = "enter", .writes = true },
    .{ .stroke = "primary+z", .writes = true },
};
const Hand = enum { letter, press, double_press, drag };
const hands = std.enums.values(Hand);
const acts_count = strokes.len + hands.len;
const Costs = [2][acts_count]u64;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { area: gpuzi.Entity(gpuzi.TextArea) },

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = page.state.area.view() });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{ .of(gpuzi.TextArea, 1), .of(Page, 1) },
    .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
};

pub fn check(gpa: std.mem.Allocator, report: *Report) !void {
    for (shapes) |shape| {
        if (!report.wants(shape.name)) continue;
        var costs: [2]Costs = undefined;
        const size_large = shape.size_small * growth.times;
        for (&costs, [_]u32{ shape.size_small, size_large }) |*each, size| {
            try measure(gpa, report, shape, size, each);
        }
        for ([_][]const u8{ "start", "end" }, 0..) |place, index| {
            for (0..acts_count) |act| {
                const does = if (act < strokes.len)
                    strokes[act].stroke
                else
                    @tagName(hands[act - strokes.len]);
                const grows: growth.Grows = if (reads_all(shape, act)) .as_content else .not;
                const both = [2]u64{ costs[0][index][act], costs[1][index][act] };
                const more = size_large - shape.size_small;
                if (act == strokes.len and !shape.has_paragraphs) {
                    try Report.expect_growth(both, more);
                }
                const said = .{ does, place, shape.name };
                report.compare("{s} at the {s} of {s}", said, grows, both, more);
            }
        }
    }
}

fn reads_all(shape: Shape, act: usize) bool {
    if (!shape.has_characters) return true;
    if (act >= strokes.len) return switch (hands[act - strokes.len]) {
        .letter => !shape.has_paragraphs,
        .double_press => !shape.has_words,
        .press, .drag => false,
    };
    return (strokes[act].writes and !shape.has_paragraphs) or
        (strokes[act].finds_words and !shape.has_words);
}

fn measure(
    gpa: std.mem.Allocator,
    report: *const Report,
    shape: Shape,
    size: u32,
    costs: *Costs,
) !void {
    const text = try gpa.alloc(u8, size / shape.piece.len * shape.piece.len);
    defer gpa.free(text);
    for (text, 0..) |*byte, index| byte.* = shape.piece[index % shape.piece.len];
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    const area = try ui.create(gpuzi.TextArea, try .init(gpa, .{ .box = .{ .style = .{
        .width = .{ .points = 300 },
        .height = .{ .points = 180 },
    } } }));
    ui.show(try ui.create(Page, .{ .state = .{ .area = area } }));
    ui.ask_focus(area, gpuzi.TextArea.key);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    for (costs, 0..) |*cost, place| {
        inline for (strokes, 0..) |act, index| {
            try prepare(&ui, area, &person, text, place);
            const before = report.read();
            try person.presses(act.stroke);
            cost[index] = report.read() - before;
        }
        for (hands, strokes.len..) |hand, index| {
            try prepare(&ui, area, &person, text, place);
            const before = report.read();
            try use(&person, hand);
            cost[index] = report.read() - before;
        }
    }
}

/// The same text, with a letter more at one of its ends, where the cursor is.
fn prepare(
    ui: *gpuzi.Ui,
    area: gpuzi.Entity(gpuzi.TextArea),
    person: *Person,
    text: []const u8,
    place: usize,
) !void {
    {
        var lease = ui.lease(area).?;
        defer lease.release();
        try lease.value.set_text(&lease.context, text);
    }
    // As far as it goes, in the way of every system.
    try person.presses("primary+a");
    if (place == 0) try person.presses("left") else try person.presses("right");
    try person.does(&.{.{ .pointer_entered = .{ .x = 100, .y = 60 } }});
    try person.writes("x");
}

fn use(person: *Person, hand: Hand) !void {
    const press: Input = .{ .button_pressed = .left };
    const release: Input = .{ .button_released = .left };
    switch (hand) {
        .letter => try person.writes("y"),
        .press => try person.does(&.{ press, release }),
        .double_press => try person.does(&.{ press, release, press, release }),
        .drag => {
            const there: Input = .{ .pointer_moved = .{ .x = 90, .y = 80 } };
            try person.does(&.{ press, there, release });
        },
    }
}
