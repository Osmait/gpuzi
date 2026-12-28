//! A window that a finger moves, or whose edge it pulls. A desktop of X11 does it with a button of
//! the mouse, and few of them with a finger. So the app asks for each place itself, as GTK does.

const std = @import("std");
const stdx = @import("stdx");
const Geometry = @import("../event.zig").Geometry;
const Size = @import("../event.zig").Size;
const WindowIndex = stdx.WindowIndex;

/// In pixels of the whole screen.
pub const Place = struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    /// Which of the four change, from the first bit on.
    changes: u4,
};

pub const Carry = struct {
    /// As the server numbers it.
    finger: u32,
    window: WindowIndex,
    /// Null to move all of it.
    edge: ?stdx.WindowEdge,
    /// Where the finger and the window were when it began.
    from: [2]f32,
    origin: [2]i32,
    size: Size,
    /// The least that the window may measure.
    size_min: Size,

    /// Where the window goes when the finger is there.
    pub fn place_at(carry: *const Carry, at: [2]f32) Place {
        const sizes = [2]u32{ carry.size.width, carry.size.height };
        const least = [2]u32{ carry.size_min.width, carry.size_min.height };
        var starts = carry.origin;
        var lengths: [2]i32 = undefined;
        var changes: u4 = 0;
        for (0..2) |axis| {
            const side = carry.side_of(axis);
            const step = whole(at[axis] - carry.from[axis]);
            const before: i32 = @intCast(sizes[axis]);
            const wanted = switch (side) {
                .all => before,
                .first => before - step,
                .last => before + step,
                .none => before,
            };
            const length_min: i32 = @intCast(@max(1, least[axis]));
            const length = if (side == .first or side == .last)
                std.math.clamp(wanted, @min(length_min, Geometry.side_max), Geometry.side_max)
            else
                before;
            lengths[axis] = length;
            starts[axis] += if (side == .all) step else if (side == .first) before - length else 0;
            const of_start = @as(u4, 0b0001) << @intCast(axis);
            const of_length = @as(u4, 0b0100) << @intCast(axis);
            if (side == .all or side == .first) changes |= of_start;
            if (side == .first or side == .last) changes |= of_length;
        }
        return .{
            .x = starts[0],
            .y = starts[1],
            .width = lengths[0],
            .height = lengths[1],
            .changes = changes,
        };
    }

    /// What goes with the finger, across or down.
    fn side_of(carry: *const Carry, axis: usize) enum { none, all, first, last } {
        const edge = carry.edge orelse return .all;
        if (axis == 0) return switch (edge) {
            .left, .top_left, .bottom_left => .first,
            .right, .top_right, .bottom_right => .last,
            .top, .bottom => .none,
        };
        return switch (edge) {
            .top, .top_left, .top_right => .first,
            .bottom, .bottom_left, .bottom_right => .last,
            .left, .right => .none,
        };
    }

    fn whole(length: f32) i32 {
        const far = std.math.maxInt(i16);
        return @intFromFloat(std.math.clamp(length, -far, far));
    }
};
