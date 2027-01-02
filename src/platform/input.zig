//! What a person does with the pointer, a finger and the keyboard, and what is held at each moment.
//! Nothing here waits or stores, so the simulator can drive it alone.
//!
//! The outside may say anything: a release without a press, a place that is not a number. `accept`
//! turns it into something that follows the rules below, or into nothing.
//!
//! - The pointer enters before it moves, scrolls or presses. The focus comes before the keys.
//! - A finger comes down before it moves or goes up, and there is one at most.
//! - What is held is not pressed again, and only what is held is released.
//! - `pointer_left` ends every button, `focus_lost` every key, and `reset` both. No release
//!   follows, because letting go somewhere else is not a click.

const std = @import("std");
const stdx = @import("stdx");
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

/// In units of the app, from the corner of the window. It may be outside while a button is held.
pub const Point = struct { x: f32, y: f32 };

/// The numbers of the Linux kernel, which Wayland uses too.
pub const Button = enum(u32) {
    left = button_first,
    right,
    middle,
    side,
    extra,
    forward,
    back,
    task,
    _,
};

/// The place of a key on the keyboard, as the Linux kernel numbers it.
pub const Key = enum(u32) {
    /// For a test that does not care which one it is.
    any = 0,
    _,
};

/// What an input method may write at once: a thousand letters of Chinese. More could come, but
/// nobody writes so fast.
pub const written_max = 3 << 10;

/// What a key writes, with the dead keys before it already joined (ADR 0020).
pub const KeyText = struct {
    bytes: [size_max]u8 = @splat(0),
    size: u8 = 0,
    /// Of a longer text that an input method wrote at once. It counts when all of it is there.
    part: Part = .whole,

    pub const Part = enum(u2) { whole, first, middle, last };

    /// A text of any length, as the pieces that go in the queue one after the other.
    pub const Pieces = struct {
        rest: []const u8,
        is_first: bool = true,

        pub fn next(pieces: *Pieces) ?KeyText {
            if (pieces.rest.len == 0) return null;
            var piece = take(&pieces.rest);
            const is_last = pieces.rest.len == 0;
            piece.part = if (pieces.is_first)
                (if (is_last) .whole else .first)
            else
                (if (is_last) .last else .middle);
            pieces.is_first = false;
            return piece;
        }
    };

    pub const size_max = 16;

    /// Null when it does not fit. Whoever has a longer text sends it in pieces.
    pub fn of(text: []const u8) ?KeyText {
        if (text.len > size_max) return null;
        var result: KeyText = .{ .size = @intCast(text.len) };
        @memcpy(result.bytes[0..text.len], text);
        return result;
    }

    /// The letters that fit, and leaves the others in `rest`. Never half of one.
    pub fn take(rest: *[]const u8) KeyText {
        const size = stdx.fitting(rest.*, size_max);
        defer rest.* = rest.*[size..];
        return of(rest.*[0..size]).?;
    }

    pub fn slice(text: *const KeyText) []const u8 {
        return text.bytes[0..text.size];
    }
};

/// A key and what it means with the layout and the modifiers of this moment.
pub const KeyPress = struct {
    key: Key,
    /// For shortcuts. Null for a key that means nothing, for a modifier alone, and for the keys
    /// that a dead key joined in one letter.
    stroke: ?stdx.Stroke = null,
    /// Empty with ctrl, alt or super, and for keys that write nothing.
    text: KeyText = .{},
};

const button_first = 0x110;
const button_count = 8;
const key_count = 768;

/// The most that Wayland can express. Beyond it an `f32` no longer tells one unit from the next.
pub const coordinate_max = 1 << 23;

/// Two fingers that open or close over a touchpad, a step at a time.
pub const Pinch = struct {
    what: What,
    /// How much further apart they are since the step before: 1 is the same, 2 is twice as far.
    scale: f32 = 1,

    pub const What = enum(u2) { begin, change, end, cancel };

    /// The most that one step can say. No hand gets there.
    pub const scale_max = 64;

    /// Null for what is no scale at all.
    fn bounded_scale(pinch: Pinch) ?Pinch {
        if (!std.math.isFinite(pinch.scale) or pinch.scale <= 0) return null;
        const scale = std.math.clamp(pinch.scale, 1.0 / @as(f32, scale_max), scale_max);
        return .{ .what = pinch.what, .scale = scale };
    }
};

/// How hard a finger presses a trackpad that knows it, which only a Mac tells. It comes while a
/// button is held, after the press of it.
pub const Push = struct {
    depth: Depth,
    /// Inside of that depth, from 0 to 1.
    amount: f32 = 0,

    /// `click` is what a normal press gets to, and `deep` is the second click below it.
    pub const Depth = enum(u2) { none, click, deep };

    /// Null for what is no force at all.
    fn bounded_amount(push: Push) ?Push {
        if (!std.math.isFinite(push.amount)) return null;
        return .{ .depth = push.depth, .amount = std.math.clamp(push.amount, 0, 1) };
    }
};

/// Some input was lost. Nothing is held any more, and a drag or a composition in progress is
/// cancelled, not finished. The rest says what is true now, since the events that said it may be
/// among the lost ones.
pub const Reset = struct {
    lost_count: u32 = 0,
    pointer: ?Point = null,
    focused: bool = false,
    /// The windows that the pointer and the focus are in.
    pointer_window: WindowIndex = .main,
    focus_window: WindowIndex = .main,
    /// Those held when it was lost, which are still held after it.
    modifiers: stdx.Modifiers = .{},
    caps_lock: bool = false,
};

pub const Input = union(enum) {
    pointer_entered: Point,
    pointer_moved: Point,
    pointer_left,
    button_pressed: Button,
    button_released: Button,
    /// How far, not where. Positive is down and to the right.
    scrolled: Point,
    /// Where the pointer is, which stays there meanwhile.
    pinched: Pinch,
    /// Two fingers over a touchpad. What `scrolled` says between `begin` and the end is of them.
    slid: stdx.Slide,
    /// Where the pointer is.
    pushed: Push,
    /// A finger on the screen. It is no pointer: before it comes down nobody knows where it is, and
    /// after it goes up it is nowhere.
    finger_pressed: Point,
    finger_moved: Point,
    finger_released,
    /// It went up, or not, and nothing that it began is meant.
    finger_cancelled,
    focus_gained,
    focus_lost,
    key_pressed: KeyPress,
    /// It is still held, and the desktop wants it again. Without a stroke it is instead the rest
    /// of a text that did not fit in one event.
    key_repeated: KeyPress,
    key_released: Key,
    /// What an input method wrote, with no key of its own. A long text comes in several.
    text_written: KeyText,
    /// Which of ctrl, shift, alt and super are held now, after any of them went up or down. It
    /// only comes with the focus, and clicks and scrolls read it from the state.
    modifiers_changed: stdx.Modifiers,
    /// Whether what is written now comes out in capitals because of that key. It comes with the
    /// focus too.
    caps_lock_changed: bool,
    reset: Reset,

    /// Whether somebody did it once and looks for what it did. Moving and scrolling go on, and the
    /// next frame has where they are by then.
    pub fn wants_answer(input: Input) bool {
        return switch (input) {
            .button_pressed, .button_released, .finger_pressed, .finger_released => true,
            .key_pressed, .key_released, .text_written => true,
            else => false,
        };
    }
};

pub const InputState = struct {
    /// Null while the pointer is somewhere else.
    pointer: ?Point = null,
    /// Null while there is none on the screen.
    finger: ?Point = null,
    /// Where it came down. It is of that window until it goes up.
    finger_window: WindowIndex = .main,
    focused: bool = false,
    /// Which window of the app the pointer is in, and which one has the focus. Each one is in
    /// one window at most, as the compositor says.
    pointer_window: WindowIndex = .main,
    focus_window: WindowIndex = .main,
    buttons: std.StaticBitSet(button_count) = .empty,
    keys: std.StaticBitSet(key_count) = .empty,
    /// How many buttons and keys are held, and the finger. Each one will need a release.
    held_count: u32 = 0,
    /// Held while the app has the focus, as the keyboard said last. A click with ctrl is a press
    /// with them.
    modifiers: stdx.Modifiers = .{},
    /// The same, for the key that stays on.
    caps_lock: bool = false,

    /// What the app may be told after this state, or null when there is nothing to tell.
    pub fn accept(state: *const InputState, offered: Input) ?Input {
        switch (offered) {
            .pointer_entered, .pointer_moved => |place| {
                const point = bounded(place) orelse return null;
                if (state.pointer != null) return .{ .pointer_moved = point };
                return if (offered == .pointer_entered) .{ .pointer_entered = point } else null;
            },
            .pointer_left => if (state.pointer == null) return null,
            .scrolled => |distance| {
                if (state.pointer == null) return null;
                return .{ .scrolled = bounded(distance) orelse return null };
            },
            .pinched => |pinch| {
                if (state.pointer == null) return null;
                return .{ .pinched = pinch.bounded_scale() orelse return null };
            },
            .slid => if (state.pointer == null) return null,
            .pushed => |push| {
                if (state.pointer == null) return null;
                return .{ .pushed = push.bounded_amount() orelse return null };
            },
            .button_pressed => |button| {
                if (state.pointer == null) return null;
                const index = button_index(button) orelse return null;
                if (state.buttons.isSet(index)) return null;
            },
            .button_released => |button| if (!state.holds_button(button)) return null,
            .finger_pressed => |place| {
                if (state.finger != null) return null;
                return .{ .finger_pressed = bounded(place) orelse return null };
            },
            .finger_moved => |place| {
                if (state.finger == null) return null;
                return .{ .finger_moved = bounded(place) orelse return null };
            },
            .finger_released, .finger_cancelled => if (state.finger == null) return null,
            .focus_gained => if (state.focused) return null,
            .focus_lost => if (!state.focused) return null,
            .key_pressed => |press| {
                if (!state.focused) return null;
                const index = key_index(press.key) orelse return null;
                if (state.keys.isSet(index)) return null;
                assert(press.text.size <= KeyText.size_max);
            },
            .key_repeated => |press| if (!state.holds_key(press.key)) return null,
            .key_released => |key| if (!state.holds_key(key)) return null,
            .text_written => |text| if (!state.focused or text.size == 0) return null,
            .modifiers_changed => |held| {
                if (!state.focused or std.meta.eql(held, state.modifiers)) return null;
            },
            .caps_lock_changed => |is_on| {
                if (!state.focused or is_on == state.caps_lock) return null;
            },
            .reset => |reset| return .{ .reset = .{
                .lost_count = reset.lost_count,
                .pointer = if (reset.pointer) |place| bounded(place) else null,
                .focused = reset.focused,
                .pointer_window = reset.pointer_window,
                .focus_window = reset.focus_window,
                .modifiers = if (reset.focused) reset.modifiers else .{},
                .caps_lock = reset.focused and reset.caps_lock,
            } },
        }
        return offered;
    }

    /// Only what `accept` gave. Anything else is a mistake of ours, not of the outside.
    pub fn apply(state: *InputState, input: Input) void {
        switch (input) {
            .pointer_entered => |point| {
                assert(state.pointer == null);
                state.pointer = point;
            },
            .pointer_moved => |point| {
                assert(state.pointer != null);
                state.pointer = point;
            },
            .pointer_left => {
                state.pointer = null;
                state.held_count -= @intCast(state.buttons.count());
                state.buttons = .empty;
            },
            .button_pressed => |button| {
                assert(!state.holds_button(button));
                state.buttons.set(button_index(button).?);
                state.held_count += 1;
            },
            .button_released => |button| {
                assert(state.holds_button(button));
                state.buttons.unset(button_index(button).?);
                state.held_count -= 1;
            },
            .scrolled, .pinched, .slid, .pushed => assert(state.pointer != null),
            .finger_pressed => |point| {
                assert(state.finger == null);
                state.finger = point;
                state.held_count += 1;
            },
            .finger_moved => |point| {
                assert(state.finger != null);
                state.finger = point;
            },
            .finger_released, .finger_cancelled => {
                assert(state.finger != null);
                state.finger = null;
                state.held_count -= 1;
            },
            .focus_gained => state.focused = true,
            .focus_lost => {
                state.focused = false;
                state.held_count -= @intCast(state.keys.count());
                state.keys = .empty;
                state.modifiers = .{};
                state.caps_lock = false;
            },
            .key_repeated => |press| assert(state.holds_key(press.key)),
            .text_written => assert(state.focused),
            .modifiers_changed => |held| {
                assert(state.focused);
                state.modifiers = held;
            },
            .caps_lock_changed => |is_on| {
                assert(state.focused);
                state.caps_lock = is_on;
            },
            .key_pressed => |press| state.hold_key(press.key, true),
            .key_released => |key| state.hold_key(key, false),
            // From the start, so that whatever this state remembers one day is forgotten too.
            .reset => |reset| state.* = from_reset(reset),
        }
    }

    fn hold_key(state: *InputState, key: Key, is_down: bool) void {
        assert(state.holds_key(key) != is_down);
        state.keys.setValue(key_index(key).?, is_down);
        if (is_down) state.held_count += 1 else state.held_count -= 1;
    }

    /// What a reset says is true, and nothing held.
    fn from_reset(reset: Reset) InputState {
        return .{
            .pointer = reset.pointer,
            .focused = reset.focused,
            .pointer_window = reset.pointer_window,
            .focus_window = reset.focus_window,
            .modifiers = reset.modifiers,
            .caps_lock = reset.caps_lock,
        };
    }

    pub fn holds_button(state: *const InputState, button: Button) bool {
        return state.buttons.isSet(button_index(button) orelse return false);
    }

    /// Whatever the layout is, these two keys are there. A shift that sticks holds none of them,
    /// and neither does a recording of a private field.
    pub fn holds_shift(state: *const InputState) bool {
        const left = 42;
        const right = 54;
        return state.modifiers.shift or state.keys.isSet(left) or state.keys.isSet(right);
    }

    pub fn holds_key(state: *const InputState, key: Key) bool {
        return state.keys.isSet(key_index(key) orelse return false);
    }
};

/// Null for what is not a place at all. Far away is a place, so it only gets closer.
pub fn bounded(point: Point) ?Point {
    if (!std.math.isFinite(point.x)) return null;
    if (!std.math.isFinite(point.y)) return null;
    return .{
        .x = std.math.clamp(point.x, -coordinate_max, coordinate_max),
        .y = std.math.clamp(point.y, -coordinate_max, coordinate_max),
    };
}

/// Null for a button that nobody knows.
fn button_index(button: Button) ?u32 {
    const code = @backingInt(button);
    if (code < button_first) return null;
    if (code >= button_first + button_count) return null;
    return code - button_first;
}

fn key_index(key: Key) ?u32 {
    const code = @backingInt(key);
    return if (code < key_count) code else null;
}

const origin: Point = .{ .x = 0, .y = 0 };

test "input: modifiers are held only with the focus, and are news only when they change" {
    var state: InputState = .{};
    const ctrl: Input = .{ .modifiers_changed = .{ .ctrl = true } };
    try std.testing.expectEqual(null, state.accept(ctrl));
    state.apply(.focus_gained);
    state.apply(state.accept(ctrl).?);
    try std.testing.expect(state.modifiers.ctrl);
    try std.testing.expectEqual(null, state.accept(ctrl));
    state.apply(.focus_lost);
    try std.testing.expectEqual(stdx.Modifiers{}, state.modifiers);
    const reset = state.accept(.{ .reset = .{ .modifiers = .{ .shift = true } } }).?;
    try std.testing.expectEqual(stdx.Modifiers{}, reset.reset.modifiers);
}

test "input: one finger, which comes down, moves and goes up" {
    var state: InputState = .{};
    try std.testing.expectEqual(null, state.accept(.{ .finger_moved = origin }));
    try std.testing.expectEqual(null, state.accept(.finger_released));
    const nowhere: Point = .{ .x = std.math.inf(f32), .y = 0 };
    try std.testing.expectEqual(null, state.accept(.{ .finger_pressed = nowhere }));
    state.apply(state.accept(.{ .finger_pressed = origin }).?);
    try std.testing.expectEqual(null, state.accept(.{ .finger_pressed = origin }));
    try std.testing.expectEqual(1, state.held_count);
    state.apply(state.accept(.finger_cancelled).?);
    try std.testing.expectEqual(0, state.held_count);
    try std.testing.expectEqual(null, state.accept(.finger_released));
}

test "input: what makes no sense becomes nothing" {
    const nan = std.math.nan(f32);
    var state: InputState = .{};
    try std.testing.expectEqual(null, state.accept(.{ .pointer_moved = origin }));
    try std.testing.expectEqual(null, state.accept(.{ .button_pressed = .left }));
    const early: KeyPress = .{ .key = @fromBackingInt(1) };
    try std.testing.expectEqual(null, state.accept(.{ .key_pressed = early }));
    const written: Input = .{ .text_written = KeyText.of("漢").? };
    try std.testing.expectEqual(null, state.accept(written));
    try std.testing.expectEqual(null, state.accept(.{ .pointer_entered = .{ .x = nan, .y = 0 } }));
    state.apply(.{ .pointer_entered = origin });
    state.apply(.focus_gained);
    try std.testing.expect(state.accept(written) != null);
    try std.testing.expectEqual(null, state.accept(.{ .text_written = .{} }));
    try std.testing.expectEqual(null, state.accept(.{ .button_released = .left }));
    const unknown: Button = @fromBackingInt(button_first + button_count);
    try std.testing.expectEqual(null, state.accept(.{ .button_pressed = unknown }));
    const missing: Key = @fromBackingInt(key_count);
    try std.testing.expectEqual(null, state.accept(.{ .key_pressed = .{ .key = missing } }));
    const last: Key = @fromBackingInt(key_count - 1);
    try std.testing.expectEqual(null, state.accept(.{ .key_repeated = .{ .key = last } }));
    state.apply(state.accept(.{ .key_pressed = .{ .key = last } }).?);
    try std.testing.expectEqual(null, state.accept(.{ .key_pressed = .{ .key = last } }));
    try std.testing.expect(state.accept(.{ .key_repeated = .{ .key = last } }) != null);
    const far = state.accept(.{ .pointer_moved = .{ .x = 1e30, .y = -1e30 } }).?.pointer_moved;
    try std.testing.expectEqual(coordinate_max, far.x);
    try std.testing.expectEqual(-coordinate_max, far.y);
}

test "input: leaving, losing the focus and a reset end what was held" {
    const key: Key = @fromBackingInt(30);
    var state: InputState = .{};
    for ([_]Input{ .{ .pointer_entered = origin }, .focus_gained }) |input| state.apply(input);
    state.apply(.{ .button_pressed = .left });
    state.apply(.{ .key_pressed = .{ .key = key } });
    try std.testing.expectEqual(2, state.held_count);
    state.apply(.pointer_left);
    try std.testing.expect(!state.holds_button(.left));
    try std.testing.expect(state.holds_key(key));
    state.apply(.focus_lost);
    try std.testing.expectEqual(0, state.held_count);
    state.apply(.focus_gained);
    state.apply(.{ .key_pressed = .{ .key = key } });
    state.apply(.{ .reset = .{ .pointer = origin, .focused = true } });
    try std.testing.expectEqual(0, state.held_count);
    try std.testing.expect(!state.holds_key(key));
    try std.testing.expect(state.focused);
}
