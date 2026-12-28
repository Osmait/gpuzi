//! The script of every system, with what AppKit says to the views. Nothing is ever on the screen,
//! so no window hides or comes back.

const std = @import("std");
const stdx = @import("stdx");
const script = @import("../window_script.zig");
const EventQueue = @import("../event.zig").EventQueue;
const Geometry = @import("../event.zig").Geometry;
const Id = objc.Id;
const MacWindow = @import("window.zig").MacWindow;
const Size = @import("../event.zig").Size;
const Surface = @import("surface.zig").Surface;
const WindowIndex = stdx.WindowIndex;
const objc = stdx.objc;
const send = objc.send;

const Side = struct {
    pub const hidden_takes_none = false;
    pub const moves_focus = false;
    pub const can_hide = false;
    pub const has_fingers = false;

    window: *MacWindow,
    queue: *EventQueue,

    fn surface(side: *Side, which: WindowIndex) *Surface {
        return &side.window.surfaces[which.index()].?;
    }

    pub fn open(side: *Side, which: WindowIndex, size: Size) !void {
        try side.window.open(which, .{ .title = "another", .app_id = "test", .size = size });
    }

    /// What was on its way to its view is said too.
    pub fn close(side: *Side, which: WindowIndex) !void {
        const view = objc.retain(side.surface(which).view);
        defer objc.release(view);
        side.window.close_window(which);
        send(void, view, "windowDidResignKey:", .{@as(Id, null)});
        send(void, view, "windowDidBecomeKey:", .{@as(Id, null)});
    }

    pub fn takes_frames(side: *Side, which: WindowIndex) bool {
        return side.window.takes_frames(which);
    }

    /// A Mac is told its sizes in units, and the screen of this one may have two pixels in each.
    pub fn geometry_of(side: *Side, which: WindowIndex) Geometry {
        var geometry = side.window.geometry_of(which);
        geometry.size.width = geometry.size.width * 120 / geometry.scale_120;
        geometry.size.height = geometry.size.height * 120 / geometry.scale_120;
        return geometry;
    }

    /// The mouse over the middle of the window, at a point from its bottom left corner.
    fn point(side: *Side, which: WindowIndex, comptime name: [:0]const u8, kind: usize) void {
        const view = side.surface(which).view;
        const number = send(isize, side.surface(which).object, "windowNumber", .{});
        const event = send(
            Id,
            objc.class("NSEvent"),
            "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "eventNumber:clickCount:pressure:",
            .{
                kind,          objc.Point{ .x = 50, .y = 50 },
                @as(usize, 0), @as(f64, 0),
                number,        @as(Id, null),
                @as(isize, 0), @as(isize, 1),
                @as(f32, 1),
            },
        );
        send(void, view, name, .{event});
    }

    pub fn say(side: *Side, which: WindowIndex, said: script.Said) !void {
        const it = side.surface(which);
        const nobody: Id = null;
        switch (said) {
            .focus_gained => send(void, it.view, "windowDidBecomeKey:", .{nobody}),
            .focus_lost => send(void, it.view, "windowDidResignKey:", .{nobody}),
            .pointer_entered => side.point(which, "mouseMoved:", 5),
            // The pointer is over the window of nobody.
            .pointer_left => it.exited(.{ .x = -9000, .y = -9000 }, 0),
            .pressed => side.point(which, "mouseDown:", 1),
            .released => side.point(which, "mouseUp:", 2),
            .finger_pressed, .finger_released => unreachable,
            .close_asked => _ = send(objc.Bool, it.view, "windowShouldClose:", .{nobody}),
            .resized => |size| side.window.control(which, .{ .size = size }),
        }
    }
};

test "mac window: the script of every system" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const allocator = std.testing.allocator;
    for (0..20) |seed| {
        var queue: EventQueue = try .init(allocator, 64);
        defer queue.deinit(allocator);
        queue.want(.{ .windows = script.windows });
        var window: MacWindow = .{
            .application = send(Id, objc.class("NSApplication"), "sharedApplication", .{}),
            .queue = &queue,
            .input_method = .{ .queue = &queue },
        };
        defer for (&window.surfaces) |*slot| if (slot.*) |*some| some.deinit();
        try window.open(.main, .{
            .title = "first",
            .app_id = "test",
            .size = .{ .width = 300, .height = 200 },
        });
        var side: Side = .{ .window = &window, .queue = &queue };
        try script.run(&side, seed, 100);
    }
}
