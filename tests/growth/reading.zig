//! A long text that is only read: the pointer over it, and choosing a part of it.

const std = @import("std");
const gpuzi = @import("gpuzi");
const files = @import("test_fonts");
const growth = @import("growth.zig");
const Input = gpuzi.testing.Input;
const Person = gpuzi.testing.Person;
const Report = growth.Report;

pub const name = "growth.reading";

/// It fills the window already, so eight times more is not more that is seen.
const size_small = 6_000;
const size_large = size_small * growth.times;
const box_key = 1;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { selection: gpuzi.TextSelection = .{} } = .{},
    data: struct { text: []const u8 },

    /// The text is of whoever measures.
    pub fn deinit(page: *Page) void {
        page.* = undefined;
    }

    pub fn point(page: *Page, context: *Context, pointed: gpuzi.Pointed) void {
        page.state.selection.point(pointed, page.data.text);
        context.notify();
    }

    pub fn show(page: *Page, context: *Context, part: f32) void {
        const height: f32 = @floatFromInt(page.data.text.len);
        context.scroll_to(box_key, .{ 0, height * part });
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const text = page.data.text;
        const marks = page.state.selection.marks(0, text, (gpuzi.Theme{}).accent);
        try builder.open(.{
            .key = box_key,
            .scroll = &.{},
        });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .shrink = 0 },
            .pointer = .text,
            .keys = &.{ .on_point = context.on_point(.point, 0) },
            .text = .{ .bytes = text, .marks = &marks },
        });
        builder.close();
    }
};

const Act = enum { hover, press, double_press, drag, wheel };
const acts = std.enums.values(Act);

pub fn check(gpa: std.mem.Allocator, report: *Report) !void {
    for ([_][]const u8{ "some words ", "a line of words\n", "ñandú ", "漢字" }) |piece| {
        if (!report.wants("reading")) continue;
        for ([_]f32{ 0, 1 }) |part| {
            var costs: [2][acts.len]u64 = undefined;
            for (&costs, [_]u32{ size_small, size_large }) |*each, size| {
                try measure(gpa, report, piece, size, part, each);
            }
            for (acts, 0..) |act, index| {
                const both = [2]u64{ costs[0][index], costs[1][index] };
                const place = if (part == 0) "start" else "end";
                // Nothing says where a word starts in the last one.
                const is_all = act == .double_press and piece[0] >= 0x80 and piece.len == 6;
                report.compare("reading: {t} at the {s} of \"{f}\"", .{
                    act, place, std.zig.fmtString(piece),
                }, if (is_all) .as_content else .not, both, size_large - size_small);
            }
        }
    }
}

fn measure(
    gpa: std.mem.Allocator,
    report: *const Report,
    piece: []const u8,
    size: u32,
    part: f32,
    costs: *[acts.len]u64,
) !void {
    const text = try gpa.alloc(u8, size / piece.len * piece.len);
    defer gpa.free(text);
    for (text, 0..) |*byte, index| byte.* = piece[index % piece.len];
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = &.{.of(Page, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .limits = .{ .text_size = 64 << 10, .glyphs = 32 << 10 },
    });
    defer ui.deinit(gpa);
    const page = try ui.create(Page, .{ .data = .{ .text = text } });
    ui.show(page);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    _ = ui.inner.store.dispatch(page.on_with(.show, part));
    try person.does(&.{.{ .pointer_entered = .{ .x = 60, .y = 90 } }});
    for (acts, costs) |act, *cost| {
        // What is new the first time is not what grows.
        for (0..2) |time| {
            const x: f32 = @floatFromInt(100 + time * 30);
            const press: Input = .{ .button_pressed = .left };
            const release: Input = .{ .button_released = .left };
            const before = report.read();
            switch (act) {
                .hover => try person.does(&.{.{ .pointer_moved = .{ .x = x, .y = 100 } }}),
                .press => try person.does(&.{ press, release }),
                .double_press => try person.does(&.{ press, release, press, release }),
                .drag => try person.does(&.{
                    press, .{ .pointer_moved = .{ .x = x + 40, .y = 60 } }, release,
                }),
                .wheel => try person.does(&.{.{ .scrolled = .{ .x = 0, .y = -10 } }}),
            }
            cost.* = report.read() - before;
            // The next one is not one press more of these.
            try person.waits(1_000);
        }
    }
}
