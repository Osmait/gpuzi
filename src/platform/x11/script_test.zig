//! The script of every system, said as a server of X11 says it.

const std = @import("std");
const stdx = @import("stdx");
const pretended = @import("pretended.zig");
const script = @import("../window_script.zig");
const EventQueue = @import("../event.zig").EventQueue;
const Fixture = @import("window_test.zig").Fixture;
const Geometry = @import("../event.zig").Geometry;
const Size = @import("../event.zig").Size;
const WindowIndex = stdx.WindowIndex;

const Side = struct {
    pub const hidden_takes_none = true;
    pub const can_hide = true;
    pub const has_fingers = true;
    pub const moves_focus = false;

    fixture: *Fixture,
    queue: *EventQueue,
    /// The server gives another number to each one.
    finger: u32 = 0,

    fn id(side: *const Side, which: WindowIndex) u32 {
        return side.fixture.window.surfaces[which.index()].?.id;
    }

    pub fn open(side: *Side, which: WindowIndex, size: Size) !void {
        pretended.forget();
        try side.fixture.window.open(which, .{
            .title = "another",
            .app_id = "gpuzi.test",
            .size = size,
        });
    }

    pub fn close(side: *Side, which: WindowIndex) !void {
        pretended.forget();
        const gone = side.id(which);
        side.fixture.window.close_window(which);
        try side.leave(gone);
    }

    pub fn hide(side: *Side, which: WindowIndex) !void {
        pretended.forget();
        side.fixture.window.hide_window(which);
        try side.leave(side.id(which));
    }

    pub fn raise(side: *Side, which: WindowIndex) !void {
        pretended.forget();
        side.fixture.window.raise(which, "");
        try side.fixture.hear();
    }

    pub fn takes_frames(side: *Side, which: WindowIndex) bool {
        return side.fixture.window.takes_frames(which);
    }

    pub fn geometry_of(side: *Side, which: WindowIndex) Geometry {
        return side.fixture.window.geometry_of(which);
    }

    /// What the server says of a window that is not on the screen any more, always a little late.
    fn leave(side: *Side, gone: u32) !void {
        const focus_out = 10;
        const shown = 19;
        pretended.say_numbers(shown, &.{ .{ 4, gone }, .{ 8, gone } });
        pretended.say_numbers(focus_out, &.{.{ 4, gone }});
        const left = 8;
        try side.fixture.point_in(gone, left, 0, 1, 1);
    }

    pub fn say(side: *Side, which: WindowIndex, said: script.Said) !void {
        pretended.forget();
        const fixture = side.fixture;
        const window = side.id(which);
        const button = 1;
        switch (said) {
            .focus_gained => {
                // It leaves the one that had it before.
                if (side.queue.state.focused) {
                    const before = side.id(side.queue.state.focus_window);
                    pretended.say_numbers(10, &.{.{ 4, before }});
                }
                pretended.say_numbers(9, &.{.{ 4, window }});
            },
            .focus_lost => pretended.say_numbers(10, &.{.{ 4, window }}),
            .pointer_entered => return fixture.point_in(window, 7, 0, 5, 5),
            .pointer_left => return fixture.point_in(window, 8, 0, 5, 5),
            .pressed => return fixture.point_in(window, 4, button, 5, 5),
            .released => return fixture.point_in(window, 5, button, 5, 5),
            .finger_pressed => {
                side.finger += 1;
                return fixture.point_in(window, 18, side.finger, 5, 5);
            },
            .finger_released => return fixture.point_in(window, 20, side.finger, 5, 5),
            .close_asked => pretended.say_numbers(33, &.{
                .{ 4, window },
                .{ 8, fixture.atom(.WM_PROTOCOLS) },
                .{ 12, fixture.atom(.WM_DELETE_WINDOW) },
            }),
            .resized => |size| pretended.say_numbers(22, &.{
                .{ 4, window }, .{ 8, window }, .{ 20, size.width | size.height << 16 },
            }),
        }
        try fixture.hear();
    }
};

test "x11: the script of every system" {
    for (0..40) |seed| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        var side: Side = .{ .fixture = &fixture, .queue = &fixture.queue };
        fixture.queue.want(.{ .windows = script.windows });
        try script.run(&side, seed, 200);
    }
}
