//! The script of every system, with the messages that Windows sends.

const std = @import("std");
const stdx = @import("stdx");
const script = @import("../window_script.zig");
const win32 = @import("win32.zig");
const EventQueue = @import("../event.zig").EventQueue;
const Fixture = @import("window_test.zig").Fixture;
const Geometry = @import("../event.zig").Geometry;
const Size = @import("../event.zig").Size;
const WindowIndex = stdx.WindowIndex;
const message = win32.message;

const Side = struct {
    pub const hidden_takes_none = true;
    pub const can_hide = true;
    pub const has_fingers = false;
    /// The system gives it to another window when one goes, and to one that opens.
    pub const moves_focus = true;

    fixture: *Fixture,
    queue: *EventQueue,

    fn tell(side: *Side, which: WindowIndex, kind: u32, wide: usize, long: isize) void {
        const handle = side.fixture.window.surfaces[which.index()].?.handle;
        _ = win32.SendMessageW(handle, kind, wide, long);
    }

    pub fn open(side: *Side, which: WindowIndex, size: Size) !void {
        try side.fixture.window.open(which, .{
            .title = "another",
            .app_id = "gpuzi.test",
            .size = size,
        });
        try side.fixture.hear();
    }

    pub fn close(side: *Side, which: WindowIndex) !void {
        side.fixture.window.close_window(which);
        try side.fixture.hear();
    }

    pub fn hide(side: *Side, which: WindowIndex) !void {
        side.fixture.window.hide_window(which);
        try side.fixture.hear();
    }

    pub fn raise(side: *Side, which: WindowIndex) !void {
        side.fixture.window.raise(which, "");
        try side.fixture.hear();
    }

    pub fn takes_frames(side: *Side, which: WindowIndex) bool {
        return side.fixture.window.takes_frames(which);
    }

    pub fn geometry_of(side: *Side, which: WindowIndex) Geometry {
        return side.fixture.window.geometry_of(which);
    }

    pub fn say(side: *Side, which: WindowIndex, said: script.Said) !void {
        const at = 5 << 16 | 5;
        const left_button = 1;
        switch (said) {
            .focus_gained => side.tell(which, message.set_focus, 0, 0),
            .focus_lost => side.tell(which, message.kill_focus, 0, 0),
            .pointer_entered => side.tell(which, message.mouse_move, 0, at),
            .pointer_left => side.tell(which, message.mouse_leave, 0, 0),
            .pressed => side.tell(which, message.left_down, left_button, at),
            .released => side.tell(which, message.left_up, 0, at),
            .finger_pressed, .finger_released => unreachable,
            .close_asked => side.tell(which, message.close, 0, 0),
            .resized => |size| side.fixture.window.control(which, .{ .size = size }),
        }
        try side.fixture.hear();
    }
};

test "windows window: the script of every system" {
    for (0..10) |seed| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        fixture.queue.want(.{ .windows = script.windows });
        var side: Side = .{ .fixture = &fixture, .queue = &fixture.queue };
        try script.run(&side, seed, 100);
    }
}
