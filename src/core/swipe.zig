//! Two fingers that slide to a side over a touchpad: whose they are, from when they come down until
//! nothing moves any more (ADR 0163).
//!
//! Nobody knows where they go before they moved a little, so those first points wait. Then they are
//! of what scrolls, as always, or of who hears `on_swipe`, and of nobody else until they go up.

const std = @import("std");
const stdx = @import("stdx");
const ElementId = @import("keys.zig").ElementId;
const Distance = @import("frame.zig").Distance;
const Frame = @import("frame.zig").Frame;
const Handler = @import("handler.zig").Handler;
const Heard = @import("handler.zig").Heard;
const Swiped = @import("keys.zig").Swiped;
const mouse = @import("frame_mouse.zig");
const scrolling = @import("frame_scrolling.zig");

pub const Swipe = struct {
    state: State = .none,
    id: ?ElementId = null,
    /// What that one was told last, to say that it is over when it is gone.
    heard: ?Heard(Swiped) = null,
    total: Distance = .{},
    /// In points each second, to the right.
    speed: f32 = 0,
    moved_ns: u64 = 0,

    const State = enum {
        /// They are of what scrolls, or there are none.
        none,
        /// They came down, and nobody knows yet where they go.
        open,
        taken,
        /// They went up, and what goes on moving by itself is of nobody.
        spent,
    };

    /// How far they go before it is known where to, in points.
    const slack = 4;
    /// Who stops for this long before the fingers go up throws nothing.
    const still_ns = 80 * std.time.ns_per_ms;

    fn step(swipe: *Swipe, distance: Distance, time_ns: u64) void {
        swipe.total.x += distance.x;
        swipe.total.y += distance.y;
        const passed_ns = @max(time_ns -| swipe.moved_ns, std.time.ns_per_ms);
        const passed: f32 = @floatFromInt(passed_ns);
        const now = -distance.x * std.time.ns_per_s / passed;
        // Half of it is of before, because one step may come late and the next one at once.
        swipe.speed = if (passed_ns > still_ns) now else (swipe.speed + now) / 2;
        swipe.moved_ns = time_ns;
    }
};

/// What has to be done after the fingers did something.
pub const Slid = struct {
    handler: ?Handler = null,
    /// What is of the wheel.
    rest: Distance = .{},
};

/// The fingers came down or went up at this point.
pub fn slide(
    frame: *Frame,
    x: f32,
    y: f32,
    what: stdx.Slide,
    held: stdx.Modifiers,
    time_ns: u64,
) Slid {
    const swipe = &frame.swipe;
    switch (what) {
        .begin => {
            const before = end(frame, .cancel, time_ns);
            const id = if (held == stdx.Modifiers{}) swiped_at(frame, x, y) else null;
            swipe.* = .{ .state = if (id == null) .none else .open, .id = id, .moved_ns = time_ns };
            return .{ .handler = before };
        },
        .lift, .rest => {
            const before = swipe.state;
            // So few points that nobody knew what they were.
            const rest: Distance = if (before == .open) swipe.total else .{};
            const handler = end(frame, .end, time_ns);
            if (what == .lift and before == .taken) swipe.state = .spent;
            return .{ .handler = handler, .rest = rest };
        },
        .cancel => return .{ .handler = end(frame, .cancel, time_ns) },
    }
}

/// They moved, or a wheel did.
pub fn slid(frame: *Frame, x: f32, y: f32, distance: Distance, time_ns: u64) Slid {
    const swipe = &frame.swipe;
    switch (swipe.state) {
        .none => return .{ .rest = distance },
        .spent => return .{},
        .taken => {
            swipe.step(distance, time_ns);
            return .{ .handler = tell(frame, .change) };
        },
        .open => {
            swipe.step(distance, time_ns);
            const total = swipe.total;
            const across = @abs(total.x);
            const down = @abs(total.y);
            if (@max(across, down) < Swipe.slack) return .{};
            if (across > down and !scrolling.scrolls_across(frame, x, y, swipe.id.?, total.x)) {
                swipe.state = .taken;
                return .{ .handler = tell(frame, .begin) };
            }
            swipe.* = .{};
            return .{ .rest = total };
        },
    }
}

/// Nobody will say how they went on.
pub fn cancel_swipe(frame: *Frame) ?Handler {
    return end(frame, .cancel, frame.swipe.moved_ns);
}

fn end(frame: *Frame, what: Swiped.What, time_ns: u64) ?Handler {
    const swipe = &frame.swipe;
    defer swipe.* = .{};
    if (swipe.state != .taken) return null;
    if (time_ns -| swipe.moved_ns > Swipe.still_ns) swipe.speed = 0;
    return tell(frame, what);
}

/// Who heard them begin and is gone hears that it is over, and nothing before.
fn tell(frame: *Frame, what: Swiped.What) ?Handler {
    const swipe = &frame.swipe;
    const given: Swiped = .of(-swipe.total.x, swipe.speed, what);
    const node = frame.node_of(swipe.id.?);
    const handler = if (node) |known| frame.tree.keyed_of(known).keys.on_swipe else null;
    if (handler) |known| {
        swipe.heard = .{ .handler = known, .given = given };
        return swipe.heard.?.ready();
    }
    if (what != .end and what != .cancel) return null;
    var heard = swipe.heard orelse return null;
    heard.given.what = .cancel;
    return heard.ready();
}

/// The closest element that asks, unless something closer takes all that the fingers do.
fn swiped_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
    var around = mouse.outwards(frame, x, y);
    while (around.next()) |found| {
        if (found.keys.on_swipe != null) return found.id;
        if (found.keys.on_wheel == null) continue;
        const wanted = found.keys.wheel_modifiers orelse stdx.Modifiers{};
        if (wanted == stdx.Modifiers{}) return null;
    }
    return null;
}
