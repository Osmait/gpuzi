//! The script of every system, said as a compositor of Wayland says it.

const std = @import("std");
const platform = @import("platform");
const stdx = @import("stdx");
const fake_typist = @import("fake_typist.zig");
const fake_wayland = @import("fake_wayland.zig");
const faults = @import("faults.zig");
const script = platform.window_script;
const Argument = fake_wayland.Argument;
const Proxy = fake_wayland.Proxy;
const WindowIndex = stdx.WindowIndex;

const Side = struct {
    pub const hidden_takes_none = true;
    pub const can_hide = true;
    pub const has_fingers = true;
    pub const moves_focus = false;

    window: *platform.Window,
    queue: *platform.EventQueue,
    /// Whether the compositor gives another number to each finger, or the first one that is free.
    counts_fingers: bool,
    finger: u32 = 0,

    const no_list: [3]u64 = @splat(0);
    const zero: Argument = .{ .number = 0 };
    const list: Argument = .{ .pointer = &no_list };
    const place: Argument = .{ .number = 5 * 256 };

    /// Nobody closes or resizes anything but the script.
    fn rest(_: *Side) void {
        fake_wayland.compositor.rounds = 0;
        fake_wayland.compositor.commits_before_close = std.math.maxInt(u32);
        fake_wayland.compositor.width_later = 0;
        // The next commit is the first one, which is answered. The scale changes much later.
        fake_wayland.compositor.commit_count = 0;
    }

    fn surface(side: *Side, which: WindowIndex) *Proxy {
        return @ptrCast(@alignCast(side.window.handles_of(which).surface));
    }

    /// The object of this kind that is of that window.
    fn part(side: *Side, which: WindowIndex, comptime name: []const u8) *Proxy {
        const slot = &side.window.wayland.surfaces[which.index()].?;
        return @ptrCast(@alignCast(@field(slot, name).?));
    }

    fn tell_size(side: *Side, which: WindowIndex, size: [2]u32) void {
        fake_wayland.send(side.part(which, "toplevel"), 0, &.{
            .{ .number = size[0] }, .{ .number = size[1] }, list,
        });
        const xdg_surface = side.part(which, "xdg_surface");
        xdg_surface.is_configured = true;
        fake_wayland.send(xdg_surface, 0, &.{.{ .number = 9 }});
    }

    pub fn open(side: *Side, which: WindowIndex, size: platform.Size) !void {
        side.rest();
        try side.window.open(which, .{
            .title = "another",
            .app_id = "dev.gpuzi.script",
            .size = size,
        });
    }

    /// The object of the surface is gone, so what was on its way to it is about none.
    pub fn close(side: *Side, which: WindowIndex) !void {
        side.window.close_window(which);
        const nobody: Argument = .{ .pointer = null };
        fake_wayland.send(fake_wayland.find("wl_pointer").?, 0, &.{ zero, nobody, place, place });
        fake_wayland.send(fake_wayland.find("wl_keyboard").?, 1, &.{ zero, nobody, list });
    }

    /// The compositor says nothing to a surface without an image, or that both of them left it.
    pub fn hide(side: *Side, which: WindowIndex) !void {
        side.window.hide_window(which);
    }

    pub fn raise(side: *Side, which: WindowIndex) !void {
        side.rest();
        const was_hidden = !side.window.takes_frames(which);
        side.window.raise(which, "");
        if (was_hidden) side.tell_size(which, .{ 0, 0 });
    }

    pub fn takes_frames(side: *Side, which: WindowIndex) bool {
        return side.window.takes_frames(which);
    }

    pub fn geometry_of(side: *Side, which: WindowIndex) platform.Geometry {
        return side.window.geometry_of(which);
    }

    pub fn say(side: *Side, which: WindowIndex, said: script.Said) !void {
        side.rest();
        const pointer = fake_wayland.find("wl_pointer").?;
        const keyboard = fake_wayland.find("wl_keyboard").?;
        const about: Argument = .{ .pointer = side.surface(which) };
        const state = &side.queue.state;
        const left_button: Argument = .{ .number = 0x110 };
        switch (said) {
            .focus_gained => {
                if (state.focused) {
                    const before: Argument = .{ .pointer = side.surface(state.focus_window) };
                    fake_wayland.send(keyboard, 2, &.{ zero, before });
                }
                fake_wayland.send(keyboard, 1, &.{ zero, about, list });
            },
            .focus_lost => fake_wayland.send(keyboard, 2, &.{ zero, about }),
            .pointer_entered => {
                if (state.pointer != null) {
                    const before: Argument = .{ .pointer = side.surface(state.pointer_window) };
                    fake_wayland.send(pointer, 1, &.{ zero, before });
                }
                fake_wayland.send(pointer, 0, &.{ zero, about, place, place });
            },
            .pointer_left => fake_wayland.send(pointer, 1, &.{ zero, about }),
            .pressed, .released => fake_wayland.send(pointer, 3, &.{
                zero, zero, left_button, .{ .number = @intFromBool(said == .pressed) },
            }),
            .finger_pressed => {
                side.finger += @intFromBool(side.counts_fingers);
                fake_wayland.send(fake_wayland.find("wl_touch").?, 0, &.{
                    zero, zero, about, .{ .number = side.finger }, place, place,
                });
            },
            .finger_released => fake_wayland.send(fake_wayland.find("wl_touch").?, 1, &.{
                zero, zero, .{ .number = side.finger },
            }),
            .close_asked => fake_wayland.send(side.part(which, "toplevel"), 1, &.{}),
            .resized => |size| side.tell_size(which, .{ size.width, size.height }),
        }
    }
};

test "faults: the script of every system" {
    for (0..60) |seed| {
        faults.start_again();
        // Nobody else touches anything.
        fake_typist.typist = .{ .writes = true, .turn = fake_typist.turns };
        const allocator = std.testing.allocator;
        var queue: platform.EventQueue = try .init(allocator, 64);
        defer queue.deinit(allocator);
        queue.want(.{ .windows = script.windows });
        var window: platform.Window = undefined;
        try window.init(&queue, .{
            .title = "first",
            .app_id = "dev.gpuzi.script",
            .size = .{ .width = 300, .height = 200 },
        });
        defer window.deinit();
        const all_hands = 7;
        fake_wayland.send(fake_wayland.find("wl_seat").?, 0, &.{.{ .number = all_hands }});
        var side: Side = .{ .window = &window, .queue = &queue, .counts_fingers = seed % 2 == 0 };
        try script.run(&side, seed, 60);
    }
}
