//! What a person writes in is as tall with nothing in it as with a letter, so that nothing below
//! it jumps when the first one is written.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;

const Look = struct { text: core.Text.Style, box: core.Element };

/// A box whose height comes from the control, and then one more, which shows where it ends.
const Page = struct {
    state: struct { view: stdx.Handle },
    const below = 1;

    pub fn describe(page: *const Page, _: *const core.Context(Page), b: *core.Builder) !void {
        try b.open(.{ .style = .{ .align_items = .start } });
        try b.leaf(.{ .view = page.state.view, .style = .{ .width = .{ .points = 80 } } });
        try b.leaf(.{ .key = below, .style = .{ .height = .{ .points = 8 } } });
        b.close();
    }
};

/// Where a box that is under it starts.
fn end_of(comptime Control: type, control: Control) !f32 {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Page, 1), .of(Control, 1) },
        .limits = .{ .nodes = 16, .text_size = 256, .glyphs = 256, .keys = 8 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    const made = try ui.store.create(Control, control);
    const page = try ui.store.create(Page, .{ .state = .{ .view = made.handle } });
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 400 } });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 20_000_000 } });
    const id: core.ElementId = .{ .view = page.handle, .key = Page.below };
    return ui.frame_of(.main).bounds(id).?.y;
}

fn end_of_field(comptime Field: type, look: Look, written: []const u8, said: []const u8) !f32 {
    var field: Field = try .init(std.testing.allocator, .{
        .bytes_max = 32,
        .placeholder = said,
        .text = look.text,
        .box = look.box,
    });
    errdefer field.deinit();
    if (written.len > 0) try field.data.editor.insert(written);
    return end_of(Field, field);
}

test "fields: an empty field is as tall as one with a letter" {
    const look: Look = .{
        .text = .{ .size = 20, .line_height = 1 },
        .box = .{ .style = .{ .padding = .all(4) } },
    };
    inline for (.{ elements.TextField, elements.TextArea }) |Field| {
        try std.testing.expectEqual(28, try end_of_field(Field, look, "a", ""));
        try std.testing.expectEqual(28, try end_of_field(Field, look, "", "Name"));
        try std.testing.expectEqual(28, try end_of_field(Field, look, "", ""));
    }
}

test "fields: a select with nothing chosen is as tall as one that shows an option" {
    for ([_]u32{ 0, elements.Select.none }) |chosen| {
        try std.testing.expectEqual(20 + 6 + 6, try end_of(elements.Select, .{
            .state = .{ .chosen = chosen },
            .data = .{
                .options = &.{"Red"},
                .theme = .{ .text = .{ .size = 20, .line_height = 1 } },
            },
        }));
    }
}

test "fields: nothing below moves with the first letter, whatever the box is like" {
    for (0..100) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        var look: Look = .{
            .text = .{
                .size = @floatFromInt(prng.between(6, 30)),
                .line_height = @as(f32, @floatFromInt(prng.between(8, 20))) / 10,
            },
            .box = .{ .style = .{
                .padding = .{
                    .left = @floatFromInt(prng.below(9)),
                    .top = @floatFromInt(prng.below(9)),
                    .right = @floatFromInt(prng.below(9)),
                    .bottom = @floatFromInt(prng.below(9)),
                },
            } },
        };
        const side: f32 = @floatFromInt(prng.between(1, 60));
        switch (prng.below(4)) {
            0 => look.box.style.height = .{ .points = side },
            1 => look.box.style.min_height = .{ .points = side },
            2 => look.box.style.max_height = .{ .points = side },
            else => {},
        }
        inline for (.{ elements.TextField, elements.TextArea }) |Field| {
            const wanted = try end_of_field(Field, look, "a", "");
            try std.testing.expectEqual(wanted, try end_of_field(Field, look, "", ""));
        }
    }
}
