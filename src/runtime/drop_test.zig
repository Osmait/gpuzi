//! What is dragged from another program over a window with two places for it, one inside the other,
//! and what is dragged out of a third one.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

/// A box of 100 that takes files, with one of 50 inside that takes a text, and below them one of
/// 100 x 20 that is clicked and dragged out.
const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        files_over: bool = false,
        text_over: bool = false,
        /// Grows with each time that it is told.
        told: u32 = 0,
        paths: u32 = 0,
        last: [16]u8 = undefined,
        last_size: u32 = 0,
        clicks: u32 = 0,
        drags: u32 = 0,
    } = .{},

    pub fn over(page: *Page, _: *Context, hovered: core.Hovered) void {
        page.state.told += 1;
        if (hovered.what == 1) page.state.files_over = hovered.is_over;
        if (hovered.what == 2) page.state.text_over = hovered.is_over;
    }

    fn keep(page: *Page, bytes: []const u8) void {
        @memcpy(page.state.last[0..bytes.len], bytes);
        page.state.last_size = @intCast(bytes.len);
    }

    pub fn files_dropped(page: *Page, context: *Context) void {
        var paths = context.dropped_paths();
        while (paths.next()) |path| {
            page.keep(path);
            page.state.paths += 1;
        }
    }

    pub fn text_dropped(page: *Page, context: *Context) void {
        page.keep(context.told());
    }

    pub fn click(page: *Page, _: *Context) void {
        page.state.clicks += 1;
    }

    pub fn drag_out(page: *Page, context: *Context) void {
        page.state.drags += @intFromBool(context.start_drag(.{ .files = &.{"/a b"} }));
    }

    pub fn describe(_: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column, .align_items = .start } });
        try builder.open(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 100 } },
            .keys = &.{
                .on_drop = context.on(.files_dropped),
                .on_drop_over = context.on_hover(.over, 1),
            },
        });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .width = .{ .points = 50 }, .height = .{ .points = 50 } },
            .keys = &.{
                .on_drop = context.on(.text_dropped),
                .drops = .text,
                .on_drop_over = context.on_hover(.over, 2),
            },
        });
        builder.close();
        try builder.leaf(.{
            .key = 3,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 20 } },
            .on_click = context.on(.click),
            .keys = &.{ .on_drag_out = context.on(.drag_out) },
        });
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Page, 1)},
            .limits = .{ .nodes = 8, .keys = 4 },
            .fonts = null,
        });
        errdefer ui.deinit(allocator);
        const page = try ui.store.create(Page, .{});
        ui.show(page);
        const size: platform.Size = .{ .width = 100, .height = 120 };
        return .{ .ui = ui, .app = try .init(allocator, .{ .size = size }), .page = page };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn run(case: *Case, events: []const platform.Event) !void {
        var script: [16]platform.Moment = undefined;
        var time_ns = case.app.queue.time_last_ns + std.time.ns_per_ms;
        // It has to be seen before anything is over it.
        script[0] = .{ .time_ns = time_ns };
        for (events, script[1..][0..events.len]) |event, *moment| {
            time_ns += 20 * std.time.ns_per_ms;
            moment.* = .{ .time_ns = time_ns, .event = event };
        }
        script[events.len + 1] = .{ .time_ns = time_ns + 20 * std.time.ns_per_ms };
        try case.app.run(case.ui.view(), script[0 .. events.len + 2]);
    }

    fn state(case: *const Case) @FieldType(Page, "state") {
        return case.ui.store.read(case.page).?.state;
    }
};

const both: stdx.DropKinds = .{ .files = true, .text = true };

fn over(x: f32, y: f32, kinds: stdx.DropKinds) platform.Event {
    return .{ .drop = .{ .over = .{ .at = .{ .x = x, .y = y }, .kinds = kinds } } };
}

fn dropped(x: f32, y: f32, kind: stdx.DropKind, bytes: []const u8) platform.Event {
    const at: platform.Point = .{ .x = x, .y = y };
    return .{ .drop = .{ .dropped = .{ .at = at, .kind = kind, .bytes = bytes } } };
}

test "drop: the closest one that takes it hears it, and each change once" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ over(10, 10, both), over(20, 20, both) });
    try std.testing.expect(case.state().text_over and !case.state().files_over);
    try expect_equal(1, case.state().told);
    // The one inside takes no files, so they are for the one around it.
    try case.run(&.{over(10, 10, .{ .files = true })});
    try std.testing.expect(!case.state().text_over and case.state().files_over);
    try expect_equal(3, case.state().told);
    try case.run(&.{ over(80, 110, both), over(90, 90, .{ .text = true }) });
    try std.testing.expect(!case.state().text_over and !case.state().files_over);
    try case.run(&.{ over(90, 90, both), .{ .drop = .left }, .{ .drop = .left } });
    try std.testing.expect(!case.state().files_over);
    try expect_equal(6, case.state().told);
}

test "drop: what is let go arrives whole, where it was let go" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ over(10, 10, both), dropped(10, 10, .text, "words") });
    try std.testing.expectEqualStrings("words", case.state().last[0..case.state().last_size]);
    try std.testing.expect(!case.state().text_over);
    try case.run(&.{ over(90, 90, both), dropped(90, 90, .files, "/a\x00/b c\x00") });
    try expect_equal(2, case.state().paths);
    try std.testing.expectEqualStrings("/b c", case.state().last[0..case.state().last_size]);
    // Where nobody takes it, nothing happens.
    try case.run(&.{ dropped(50, 110, .text, "x"), dropped(90, 90, .text, "x") });
    try std.testing.expectEqualStrings("/b c", case.state().last[0..case.state().last_size]);
}

test "drop: a button that is pulled away drags, and one that trembles clicks" {
    var case: Case = try .init();
    defer case.deinit();
    const enter: platform.Event = .{ .input = .{ .pointer_entered = .{ .x = 50, .y = 110 } } };
    const press: platform.Event = .{ .input = .{ .button_pressed = .left } };
    const release: platform.Event = .{ .input = .{ .button_released = .left } };
    const near: platform.Event = .{ .input = .{ .pointer_moved = .{ .x = 51, .y = 111 } } };
    const far: platform.Event = .{ .input = .{ .pointer_moved = .{ .x = 70, .y = 105 } } };
    const farther: platform.Event = .{ .input = .{ .pointer_moved = .{ .x = 90, .y = 105 } } };
    try case.run(&.{ enter, press, near, release });
    try expect_equal(1, case.state().clicks);
    try expect_equal(0, case.state().drags);
    try case.run(&.{ enter, press, near, far, farther, release });
    try expect_equal(1, case.state().clicks);
    try expect_equal(1, case.state().drags);
    const dragged = case.app.kept.dragged.?;
    try expect_equal(.files, dragged.kind);
    try std.testing.expectEqualStrings("file:///a%20b\r\n", dragged.bytes);
}
