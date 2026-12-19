//! When a held key has to be told again, with the speed of the desktop. It knows nothing about
//! Wayland and never reads the clock, so the simulator can drive it.
//!
//! Whether the key is still held is asked each time to the same state that the app will see. So a
//! release, a focus that left and a `reset` all end it, and none of them can be forgotten.

const std = @import("std");
const stdx = @import("stdx");
const InputState = @import("input.zig").InputState;
const Key = @import("input.zig").Key;
const assert = stdx.assert;

pub const KeyRepeat = struct {
    /// Until the first repetition, and from one to the next. Null when keys do not repeat.
    speed: ?Speed = null,
    waiting: ?Waiting = null,

    const Speed = struct { delay_ns: u64, interval_ns: u64 };
    const Waiting = struct { key: Key, due_ns: u64 };

    /// More often than this only wakes the app up. A desktop says some 25.
    pub const per_second_max = 1_000;

    /// As `wl_keyboard.repeat_info` says it. Zero times per second means never, and what is below
    /// zero makes no sense, so it means the same.
    pub fn configure(repeat: *KeyRepeat, per_second: i32, delay_ms: i32) void {
        if (per_second <= 0 or delay_ms < 0) {
            repeat.* = .{};
            return;
        }
        const count: u64 = @intCast(@min(per_second, per_second_max));
        repeat.speed = .{
            .delay_ns = @as(u64, @intCast(delay_ms)) * std.time.ns_per_ms,
            .interval_ns = std.time.ns_per_s / count,
        };
    }

    /// After each key that goes down, also the ones that do not repeat: they end the one before.
    pub fn pressed(repeat: *KeyRepeat, key: Key, repeats: bool, now_ns: u64) void {
        repeat.waiting = null;
        if (!repeats) return;
        const speed = repeat.speed orelse return;
        repeat.waiting = .{ .key = key, .due_ns = now_ns +| speed.delay_ns };
    }

    /// Null when nothing is held, and then there is no reason to wake up.
    pub fn due_ns(repeat: *const KeyRepeat, state: *const InputState) ?u64 {
        const waiting = repeat.waiting orelse return null;
        return if (state.holds_key(waiting.key)) waiting.due_ns else null;
    }

    /// The key to tell again, at most one for each call. After a long stall the ones that were
    /// missed are gone: nobody wants twenty letters at once.
    pub fn take(repeat: *KeyRepeat, state: *const InputState, now_ns: u64) ?Key {
        const due = repeat.due_ns(state) orelse {
            repeat.waiting = null;
            return null;
        };
        if (now_ns < due) return null;
        const interval_ns = repeat.speed.?.interval_ns;
        assert(interval_ns > 0);
        const next_ns = due +| interval_ns;
        const waiting = &repeat.waiting.?;
        waiting.due_ns = if (next_ns > now_ns) next_ns else now_ns +| interval_ns;
        return waiting.key;
    }
};

const ms = std.time.ns_per_ms;
const letter: Key = @fromBackingInt(30);
const shift: Key = @fromBackingInt(42);

fn holding(key: Key) InputState {
    var state: InputState = .{};
    state.apply(.focus_gained);
    state.apply(.{ .key_pressed = .{ .key = key } });
    return state;
}

test "key repeat: the delay, then the interval, and never a burst" {
    var state = holding(letter);
    var repeat: KeyRepeat = .{};
    repeat.configure(50, 300);
    try std.testing.expectEqual(null, repeat.due_ns(&state));
    repeat.pressed(letter, true, 1_000 * ms);
    try std.testing.expectEqual(1_300 * ms, repeat.due_ns(&state));
    try std.testing.expectEqual(null, repeat.take(&state, 1_300 * ms - 1));
    try std.testing.expectEqual(letter, repeat.take(&state, 1_300 * ms));
    // A little late, so the next one keeps the rhythm.
    try std.testing.expectEqual(letter, repeat.take(&state, 1_325 * ms));
    try std.testing.expectEqual(1_340 * ms, repeat.due_ns(&state));
    // Much later: one, and the next one after a whole interval.
    try std.testing.expectEqual(letter, repeat.take(&state, 9_000 * ms));
    try std.testing.expectEqual(null, repeat.take(&state, 9_000 * ms));
    try std.testing.expectEqual(9_020 * ms, repeat.due_ns(&state));
}

test "key repeat: a release, a lost focus, a reset and another key end it" {
    for ([_]@import("input.zig").Input{
        .{ .key_released = letter },
        .focus_lost,
        .{ .reset = .{ .focused = true } },
    }) |input| {
        var state = holding(letter);
        var repeat: KeyRepeat = .{};
        repeat.configure(50, 0);
        repeat.pressed(letter, true, 0);
        state.apply(input);
        try std.testing.expectEqual(null, repeat.due_ns(&state));
        try std.testing.expectEqual(null, repeat.take(&state, 1_000 * ms));
        // Held again later, it starts again only with a press of its own.
        var again = holding(letter);
        try std.testing.expectEqual(null, repeat.take(&again, 1_000 * ms));
    }
    var state = holding(letter);
    state.apply(.{ .key_pressed = .{ .key = shift } });
    var repeat: KeyRepeat = .{};
    repeat.configure(50, 0);
    repeat.pressed(letter, true, 0);
    repeat.pressed(shift, false, 0);
    try std.testing.expectEqual(null, repeat.take(&state, 1_000 * ms));
}

test "key repeat: no speed can break it" {
    const most = std.math.maxInt(i32);
    const state = holding(letter);
    var repeat: KeyRepeat = .{};
    for ([_][2]i32{ .{ 0, 300 }, .{ -1, 300 }, .{ 25, -1 }, .{ std.math.minInt(i32), 0 } }) |bad| {
        repeat.configure(bad[0], bad[1]);
        repeat.pressed(letter, true, 0);
        try std.testing.expectEqual(null, repeat.due_ns(&state));
    }
    repeat.configure(most, most);
    repeat.pressed(letter, true, std.math.maxInt(u64) - 1);
    try std.testing.expectEqual(std.math.maxInt(u64), repeat.due_ns(&state));
    repeat.configure(most, 0);
    repeat.pressed(letter, true, 0);
    try std.testing.expectEqual(letter, repeat.take(&state, 0));
    try std.testing.expectEqual(1 * ms, repeat.due_ns(&state));
    // Turned off in the desktop while the key is held.
    repeat.configure(0, 0);
    try std.testing.expectEqual(null, repeat.take(&state, 1_000 * ms));
}
