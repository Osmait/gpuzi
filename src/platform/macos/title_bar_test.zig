//! A window whose title bar is of the app: where the buttons of the system are, who hears a press,
//! and what is asked of the system. No window is shown, and none moves.

const std = @import("std");
const stdx = @import("stdx");
const DoublePress = @import("title_bar.zig").DoublePress;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacWindow = @import("window.zig").MacWindow;
const Surface = @import("surface.zig").Surface;
const objc = stdx.objc;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// What the system was asked for. One test runs at a time.
const Asked = struct {
    var moved: Id = null;
    var event: Id = null;
    var chosen: DoublePress = .nothing;
    var chosen_count: u32 = 0;

    fn move(window: Id, with: Id) void {
        moved = window;
        event = with;
    }

    fn double_press() DoublePress {
        chosen_count += 1;
        return chosen;
    }
};

const Case = struct {
    pool: objc.Pool,
    queue: EventQueue,
    window: MacWindow,

    fn init(case: *Case, title_bar: stdx.TitleBarBy, dialog: bool) !void {
        const allocator = std.testing.allocator;
        case.pool = .start();
        errdefer case.pool.end();
        case.queue = try .init(allocator, 64);
        errdefer case.queue.deinit(allocator);
        case.window = .{
            .application = send(Id, objc.class("NSApplication"), "sharedApplication", .{}),
            .queue = &case.queue,
            .input_method = .{ .queue = &case.queue },
            .title_bar = .{ .move = &Asked.move, .double_press = &Asked.double_press },
        };
        Asked.moved = null;
        Asked.chosen_count = 0;
        try case.window.open(.main, .{
            .title = "test",
            .app_id = "test",
            .size = .{ .width = 300, .height = 200 },
            .title_bar = title_bar,
            .dialog = dialog,
        });
        while (case.queue.pop()) |_| {}
    }

    fn deinit(case: *Case) void {
        case.surface().deinit();
        case.queue.deinit(std.testing.allocator);
        case.pool.end();
    }

    fn surface(case: *Case) *Surface {
        return &case.window.surfaces[0].?;
    }

    fn mouse(case: *Case, comptime name: [:0]const u8, kind: usize, count: isize) void {
        const number = send(isize, case.surface().object, "windowNumber", .{});
        const event = send(
            Id,
            objc.class("NSEvent"),
            "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "eventNumber:clickCount:pressure:",
            .{
                kind,          @as(objc.Point, .{ .x = 150, .y = 190 }),
                @as(usize, 0), @as(f64, 0),
                number,        @as(Id, null),
                @as(isize, 0), count,
                @as(f32, 1),
            },
        );
        send(void, case.surface().view, name, .{event});
    }
};

test "mac title bar: of the app, the view fills the window and the buttons of the system stay" {
    for ([_]bool{ false, true }) |is_dialog| {
        var case: Case = undefined;
        try case.init(.app, is_dialog);
        defer case.deinit();
        const geometry = case.window.geometry();
        // As large as was asked for, with nothing of the system around it.
        const frame = send(objc.Rect, case.surface().object, "frame", .{});
        try expect_equal(objc.Size{ .width = 300, .height = 200 }, frame.size);
        try expect(!geometry.state.has_title_bar);
        try expect(!geometry.state.is_maximized);
        // The system pulls from them.
        try expect(!geometry.state.has_own_edges);
        const taken = geometry.state.system_buttons;
        for (0..3) |which| {
            const button = send(Id, case.surface().object, "standardWindowButton:", .{which});
            try expect(!objc.is_yes(send(objc.Bool, button, "isHidden", .{})));
            const place = send(objc.Rect, case.surface().view, "convertRect:fromView:", .{
                send(objc.Rect, button, "bounds", .{}), button,
            });
            try expect(place.origin.x > 0 and place.origin.y > 0);
            const right = place.origin.x + place.size.width;
            const bottom = place.origin.y + place.size.height;
            try expect(right < @as(f64, @floatFromInt(taken.width)));
            try expect(bottom < @as(f64, @floatFromInt(taken.height)));
        }
        try expect(taken.width < 150 and taken.height < 60);
        // Only the buttons are of the system, and not what is next to them.
        try expect(case.surface().is_of_system(.{ .x = 15, .y = 15 }));
        try expect(!case.surface().is_of_system(.{ .x = 200, .y = 15 }));
        try expect(!case.surface().is_of_system(.{ .x = 15, .y = 100 }));
        const name = "mouseDownCanMoveWindow";
        try expect(!objc.is_yes(send(objc.Bool, case.surface().view, name, .{})));
    }
}

test "mac title bar: of the system, it is outside of the view and takes nothing of it" {
    var case: Case = undefined;
    try case.init(.desktop, false);
    defer case.deinit();
    const state = case.window.geometry().state;
    try expect(state.has_title_bar);
    try expect_equal(stdx.Size{ .width = 0, .height = 0 }, state.system_buttons);
    const frame = send(objc.Rect, case.surface().object, "frame", .{});
    try expect(frame.size.height > 200);
    try expect(!case.surface().is_of_system(.{ .x = 15, .y = 15 }));
}

test "mac title bar: the system moves the window with the press, and then nothing is held" {
    var case: Case = undefined;
    try case.init(.app, false);
    defer case.deinit();
    case.window.control(.main, .move);
    try expect_equal(null, Asked.moved);
    case.mouse("mouseDown:", 1, 1);
    try expect(case.queue.state.holds_button(.left));
    case.window.control(.main, .move);
    try expect_equal(case.surface().object, Asked.moved);
    try expect_equal(1, send(usize, Asked.event, "type", .{}));
    try expect(!case.queue.state.holds_button(.left));
    Asked.moved = null;
    case.window.control(.main, .move);
    try expect_equal(null, Asked.moved);
}

test "mac title bar: a double press in it does what the person chose, each time" {
    var case: Case = undefined;
    try case.init(.app, false);
    defer case.deinit();
    const object = case.surface().object;
    const before = send(objc.Rect, object, "frame", .{});
    defer Asked.chosen = .nothing;
    Asked.chosen = .nothing;
    case.window.press_title_bar_twice(.main);
    try expect_equal(1, Asked.chosen_count);
    try expect_equal(before, send(objc.Rect, object, "frame", .{}));
    Asked.chosen = .zoom;
    case.window.press_title_bar_twice(.main);
    try expect_equal(2, Asked.chosen_count);
    const large = send(objc.Rect, object, "frame", .{});
    try expect(!std.meta.eql(before, large));
    // A window that is not open is not asked for.
    case.window.press_title_bar_twice(.of(1));
    try expect_equal(2, Asked.chosen_count);
}

test "mac title bar: maximize only does what it says, whatever was pressed before" {
    defer Asked.chosen = .nothing;
    for ([_]DoublePress{ .zoom, .minimize, .nothing }) |chosen| {
        var case: Case = undefined;
        try case.init(.app, false);
        defer case.deinit();
        Asked.chosen = chosen;
        const object = case.surface().object;
        const before = send(objc.Rect, object, "frame", .{});
        // On a word, which selects it.
        for ([_]isize{ 1, 2 }) |count| {
            case.mouse("mouseDown:", 1, count);
            case.mouse("mouseUp:", 2, count);
        }
        case.window.control(.main, .{ .maximize = true });
        try expect_equal(0, Asked.chosen_count);
        const large = send(objc.Rect, object, "frame", .{});
        try expect(!std.meta.eql(before, large));
        try expect(case.window.geometry().state.is_maximized);
        // It is already so.
        case.mouse("mouseDown:", 1, 2);
        case.window.control(.main, .{ .maximize = true });
        try expect_equal(large, send(objc.Rect, object, "frame", .{}));
        case.window.control(.main, .{ .maximize = false });
        try expect(!std.meta.eql(large, send(objc.Rect, object, "frame", .{})));
        try expect_equal(0, Asked.chosen_count);
    }
}
