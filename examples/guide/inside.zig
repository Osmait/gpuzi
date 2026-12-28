//! Notes without a strip for the title: the side bar goes up to the top edge of the window, and on
//! a Mac the three buttons are inside of it. Elsewhere the app has a title bar of its own.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const folders = [_][]const u8{ "Today", "Ideas", "Recipes" };

/// The first pixel of the first of the three. With this they are in the middle of the line.
const buttons_at = [2]i32{ 18, 15 };
const line_height = 44;
/// A window with less than this has no room for the side bar.
const narrow = 480;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { bar: gpuzi.Entity(gpuzi.TitleBar), hides_side: bool = false },

    pub fn turn_side(page: *Page, context: *Context) void {
        page.state.hides_side = !page.state.hides_side;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const window = context.window_state();
        const has_side = !page.state.hides_side and window.size[0] >= narrow;
        try builder.open(.{ .style = .{ .grow = 1 } });
        // The buttons of the app, where the system draws none. In full screen it is empty.
        if (window.system_buttons.width == 0) try builder.leaf(.{ .view = page.state.bar.view() });
        try builder.open(.{ .style = .{ .direction = .row, .grow = 1 } });
        if (has_side) try add_side(context, builder);
        try add_note(context, builder, has_side);
        builder.close();
        builder.close();
    }

    fn add_side(context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .style = .{ .width = .{ .points = 200 }, .shrink = 0 },
            .fill = theme.surface,
        });
        try open_line(context, builder, 1, true);
        try add_button(context, builder, "Hide");
        builder.close();
        for (folders) |folder| try builder.leaf(.{
            .style = .{ .padding = .{ .left = 18, .top = 6, .bottom = 6 } },
            .text = .{ .bytes = folder, .style = theme.text },
        });
        builder.close();
    }

    fn add_note(context: *const Context, builder: *gpuzi.Builder, has_side: bool) !void {
        try builder.open(.{ .style = .{ .grow = 1, .basis = .{ .points = 0 } } });
        // Without the side bar this line is the one in the corner.
        try open_line(context, builder, 2, !has_side);
        if (!has_side) try add_button(context, builder, "Folders");
        try builder.leaf(.{ .text = .{ .bytes = "Bread", .style = theme.text_of(true) } });
        builder.close();
        try builder.leaf(.{
            .style = .{ .padding = .all(18) },
            .text = .{ .bytes = "Flour, water, salt and time.", .style = theme.text },
        });
        builder.close();
    }

    /// A line at the top edge of the window. It moves the window when it is pulled, and what is
    /// pressed inside of it goes first. The one in the corner starts after the three buttons.
    fn open_line(
        context: *const Context,
        builder: *gpuzi.Builder,
        key: u64,
        is_in_corner: bool,
    ) !void {
        // Nothing where there are none: in full screen, and out of a Mac.
        const taken = context.window_state().system_buttons;
        const width: f32 = if (is_in_corner) @floatFromInt(taken.width) else 0;
        try builder.open(.{
            .key = key,
            .style = .{
                .direction = .row,
                .align_items = .center,
                .gap = 12,
                .shrink = 0,
                .height = .{ .points = @max(line_height, @as(f32, @floatFromInt(taken.height))) },
                .padding = .{ .left = @max(width, 18), .right = 18 },
            },
            .keys = &.{ .moves_window = true },
        });
    }

    fn add_button(context: *const Context, builder: *gpuzi.Builder, name: []const u8) !void {
        try builder.leaf(.{
            .key = 3,
            .style = .{ .padding = theme.padding, .shrink = 0 },
            .radius = theme.radius,
            .hovered_fill = theme.hovered,
            .on_click = context.on(.turn_side),
            .text = .{ .bytes = name, .style = theme.text_of(true) },
        });
    }
};

const options: gpuzi.Ui.Options = .{ .entities = &.{ .of(Page, 1), .of(gpuzi.TitleBar, 1) } };

fn start(ui: *gpuzi.Ui) !void {
    const bar = try ui.create(gpuzi.TitleBar, .{ .data = .{ .title = "Notes" } });
    const page = try ui.create(Page, .{ .state = .{ .bar = bar } });
    ui.show(page);
    var lease = ui.lease(page).?;
    defer lease.release();
    // Only a Mac has them. Then `system_buttons` says how much room they take there.
    lease.context.ask_window(.{ .system_buttons = buttons_at });
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try start(&ui);
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "Notes",
        .app_id = "org.example.inside",
        .size = .{ .width = 720, .height = 480 },
        // Without this the system puts its strip over the window.
        .title_bar = .app,
    }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = gpuzi.testing.Person;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// What a Mac says of a window with the three buttons at `buttons_at`.
const room: gpuzi.Size = .{ .width = 90, .height = 44 };

const Case = struct {
    ui: gpuzi.Ui,
    person: Person,

    fn init(case: *Case, width: u32, state: gpuzi.WindowState) !void {
        const gpa = std.testing.allocator;
        case.ui = try .init(gpa, options);
        errdefer case.ui.deinit(gpa);
        try start(&case.ui);
        const size: gpuzi.Size = .{ .width = width, .height = 300 };
        case.person = try .init_with(gpa, &case.ui, .{ .size = size });
        errdefer case.person.deinit();
        // From here on every run is in such a window.
        case.person.app.geometry.state = state;
        try case.person.does(&.{});
    }

    fn deinit(case: *Case) void {
        case.person.deinit();
        case.ui.deinit(std.testing.allocator);
    }

    /// Nothing that is pressed or read is under the three buttons.
    fn expect_free(case: *Case) !void {
        const reading = case.ui.reading(.main).?;
        var things = reading.things();
        var count: u32 = 0;
        while (things.next()) |thing| {
            const role = reading.access(thing).role;
            if (role != .button and role != .label) continue;
            count += 1;
            const box = reading.bounds(thing);
            try expect(box.x >= room.width or box.y >= room.height);
        }
        try expect(count >= 3);
    }

    /// Pulls the window from this point, and says whether it moves.
    fn moves(case: *Case, x: f32, y: f32) !bool {
        try case.person.does(&.{
            .{ .pointer_entered = .{ .x = x, .y = y } },
            .{ .button_pressed = .left },
            .{ .pointer_moved = .{ .x = x + 30, .y = y + 30 } },
        });
        const app = &case.person.app;
        for (app.commands[0..app.command_count]) |asked| if (asked.what == .move) return true;
        return false;
    }
};

const on_mac: gpuzi.WindowState = .{ .has_title_bar = false, .system_buttons = room };

test "inside: nothing is under the buttons, with the side bar and without it" {
    for ([_]u32{ 720, 300 }) |width| {
        var case: Case = undefined;
        try case.init(width, on_mac);
        defer case.deinit();
        const person = &case.person;
        const right: f32 = @floatFromInt(width - 10);
        const has_room = width >= narrow;
        try expect_equal(has_room, person.sees("Today"));
        try case.expect_free();
        // The line is of the window, and its button is still pressed.
        try expect(try case.moves(right, 10));
        try expect(try case.moves(10, 5));
        if (!has_room) continue;
        try person.clicks("Hide");
        try expect(!person.sees("Today"));
        try case.expect_free();
        try expect(try case.moves(right, 10));
        const button = person.find("Folders").?;
        try expect_equal(room.width, @as(u32, @intFromFloat(button.x)));
        try expect(!try case.moves(button.x + 5, button.y + 5));
        try person.clicks("Folders");
        try expect(person.sees("Today"));
    }
}

test "inside: nothing is left free in full screen, nor where the app draws the buttons" {
    const full: gpuzi.WindowState = .{ .has_title_bar = false, .is_full_screen = true };
    const own: gpuzi.WindowState = .{ .has_title_bar = false };
    for ([_]gpuzi.WindowState{ full, own, .{} }) |state| for ([_]u32{ 720, 300 }) |width| {
        var case: Case = undefined;
        try case.init(width, state);
        defer case.deinit();
        const name = if (width < narrow) "Folders" else "Hide";
        const button = case.person.find(name).?;
        try expect_equal(18, button.x);
        // Only there somebody has to draw them.
        const has_bar = !state.has_title_bar and !state.is_full_screen;
        try expect_equal(has_bar, case.person.sees("Close"));
        const top: f32 = if (has_bar) gpuzi.TitleBar.height else 0;
        try expect(button.y >= top and button.y < top + line_height);
    };
}

test "inside: the app says where the three buttons go before its first frame" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try start(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try expect_equal(1, person.app.command_count);
    try expect_equal(buttons_at, person.app.commands[0].what.system_buttons);
}
