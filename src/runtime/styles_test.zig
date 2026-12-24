//! A text of several styles in a window, as a person uses it. Each letter is 5 wide and 10 tall,
//! and twice that in the part that is twice as large.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const files = @import("test_fonts");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const red: scene.Color = .{ .red = 200, .green = 0, .blue = 0 };
const gray: scene.Color = .{ .red = 90, .green = 90, .blue = 90 };
const link = "two";
const phrase = "one " ++ link ++ " three";

const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        links: u32 = 0,
        others: u32 = 0,
        selection: [2]u32 = .{ 0, 0 },
        width: f32 = 200,
        is_cut: bool = false,
    } = .{},

    pub fn follow(page: *Page, _: *Context) void {
        page.state.links += 1;
    }

    pub fn miss(page: *Page, _: *Context) void {
        page.state.others += 1;
    }

    pub fn point(page: *Page, context: *Context, pointed: core.Pointed) void {
        const selection = &page.state.selection;
        selection[1] = pointed.offset;
        if (pointed.what != .drag) selection[0] = pointed.offset;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        const state = page.state;
        // Everything is in the memory of this function, and it is copied.
        const parts = [_]core.Text.Part{.{
            .start = 4,
            .end = 4 + link.len,
            .scale = 2,
            .color = red,
            .is_underlined = true,
            .on_click = context.on(.follow),
        }};
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = state.width } },
            .on_click = context.on(.miss),
            .keys = &.{ .on_point = context.on(.point) },
            .text = .{
                .bytes = phrase,
                .style = .{
                    .size = 10,
                    .line_height = 1,
                    .wraps = !state.is_cut,
                    .has_ellipsis = state.is_cut,
                },
                .marks = &.{ .selection = .{
                    .start = @min(state.selection[0], state.selection[1]),
                    .end = @max(state.selection[0], state.selection[1]),
                    .color = gray,
                } },
                .parts = &parts,
            },
        });
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    letters: *core.PlainText,

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Page, 1)},
            .limits = .{ .nodes = 8, .text_size = 64, .glyphs = 64, .text_parts = 1, .keys = 1 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        ui.frame_of(.main).text_maker = letters.maker();
        const page = try ui.store.create(Page, .{});
        ui.show(page);
        const size: platform.Size = .{ .width = 200, .height = 60 };
        const app: HeadlessApp = try .init(allocator, .{ .size = size });
        return .{ .ui = ui, .app = app, .page = page, .letters = letters };
    }

    fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    /// Presses at one point and releases at the other. Gives the shape of the pointer there.
    fn drag(case: *Case, from: [2]f32, to: [2]f32) !stdx.PointerShape {
        const inputs = [_]platform.Input{
            .{ .pointer_entered = .{ .x = from[0], .y = from[1] } },
            .{ .button_pressed = .left },
            .{ .pointer_moved = .{ .x = to[0], .y = to[1] } },
            .{ .button_released = .left },
        };
        var script: [inputs.len + 1]platform.Moment = undefined;
        // Far from the press before, which would make this one a double one.
        var time_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        for (inputs, script[0..inputs.len]) |input, *moment| {
            moment.* = .{ .time_ns = time_ns, .event = .{ .input = input } };
            time_ns += 20 * std.time.ns_per_ms;
        }
        script[inputs.len] = .{ .time_ns = time_ns };
        try case.app.run(case.ui.view(), &script);
        return case.ui.frame_of(.main).pointer_shape();
    }

    fn state_of(case: *Case) @FieldType(Page, "state") {
        return case.ui.store.read(case.page).?.state;
    }

    fn resize(case: *Case, width: f32, is_cut: bool) void {
        var lease = case.ui.store.lease(case.page).?;
        defer lease.release();
        lease.value.state.width = width;
        lease.value.state.is_cut = is_cut;
        lease.context.notify();
    }

    /// The boxes and the letters of this color, from the first one to the last one.
    fn bounds_of(
        case: *Case,
        color: scene.Color,
        kind: @FieldType(scene.Primitive, "kind"),
    ) ![4]f32 {
        var found: ?[4]f32 = null;
        for (case.ui.frame_of(.main).scene.items()) |primitive| {
            if (primitive.kind != kind or !std.meta.eql(primitive.color, color)) continue;
            const bounds = primitive.bounds;
            if (found == null) found = bounds;
            found.?[2] = bounds[0] + bounds[2] - found.?[0];
        }
        return found orelse error.NothingOfThatColor;
    }
};

test "styles: a part of a text is styled, clicked and selected" {
    var case: Case = try .init();
    defer case.deinit();
    // Beside the large letters, and then on them.
    try expect_equal(.default, try case.drag(.{ 10, 12 }, .{ 10, 12 }));
    try expect_equal(1, case.state_of().others);
    try expect_equal(.pointer, try case.drag(.{ 35, 12 }, .{ 35, 12 }));
    try expect_equal(1, case.state_of().links);
    try expect_equal(1, case.state_of().others);
    // They are twice as large, and start after the four small ones. The line is under them.
    const letters = try case.bounds_of(red, .named_glyph);
    try expect_equal(20, letters[0]);
    try expect_equal(20, case.ui.frame_of(.main).scene.items()[letter_first(&case, red)].bounds[2]);
    const under = try case.bounds_of(red, .rectangle);
    try expect_equal(20, under[0]);
    try expect_equal(30, under[2]);
    // From the second small letter to the middle of the large ones: all as tall as the line.
    _ = try case.drag(.{ 5, 12 }, .{ 41, 12 });
    try expect_equal([2]u32{ 1, 6 }, case.state_of().selection);
    try expect_equal([4]f32{ 5, 0, 35, 20 }, try case.bounds_of(gray, .rectangle));
}

fn letter_first(case: *Case, color: scene.Color) usize {
    return for (case.ui.frame_of(.main).scene.items(), 0..) |primitive, index| {
        if (primitive.kind == .named_glyph and std.meta.eql(primitive.color, color)) break index;
    } else unreachable;
}

test "styles: what does not fit ends in an ellipsis, and is not clicked" {
    var case: Case = try .init();
    defer case.deinit();
    // Four small letters, one large one and the "…", which takes 5.
    case.resize(36, true);
    try expect_equal(.pointer, try case.drag(.{ 25, 12 }, .{ 25, 12 }));
    try expect_equal(1, case.state_of().links);
    try expect_equal(10, (try case.bounds_of(red, .rectangle))[2]);
    const items = case.ui.frame_of(.main).scene.items();
    const last = for (0..items.len) |index| {
        const item = items[items.len - 1 - index];
        if (item.kind == .named_glyph) break item;
    } else unreachable;
    try expect_equal(30, last.bounds[0]);
    try expect_equal('~', last.name & 0xff);
    try expect_equal(.default, try case.drag(.{ 32, 12 }, .{ 32, 12 }));
    try expect_equal(1, case.state_of().links);
    // With room for all of it there is none.
    case.resize(200, true);
    _ = try case.drag(.{ 100, 50 }, .{ 100, 50 });
    try expect_equal(30, (try case.bounds_of(red, .rectangle))[2]);
}
