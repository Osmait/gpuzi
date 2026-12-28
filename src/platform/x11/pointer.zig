//! The mouse, the touchpad and the fingers over a window of X11, which the input extension tells
//! with fractions and with the wheels as lengths.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Button = @import("../input.zig").Button;
const CursorLibrary = @import("library.zig").CursorLibrary;
const EventQueue = @import("../event.zig").EventQueue;
const Input = @import("../input.zig").Input;
const Point = @import("../input.zig").Point;
const Server = @import("server.zig").Server;
const View = wire.View;
const now_ns = @import("../clock.zig").now_ns;
const value = wire.value;
const WindowIndex = stdx.WindowIndex;

/// What a step of a wheel moves: three lines, as in the other systems.
const wheel_length = 45;
/// The server counts what the fingers move in steps of a wheel, one for each 15 units.
const finger_length = 15;

/// What the extension calls each thing.
const Kind = enum(u16) {
    device_changed = 1,
    button_press = 4,
    button_release,
    motion,
    enter,
    leave,
    touch_begin = 18,
    touch_update,
    touch_end,
    pinch_begin = 27,
    pinch_update,
    pinch_end,
    _,

    fn bit(kind: Kind) u32 {
        return @as(u32, 1) << @intCast(@backingInt(kind));
    }
};

/// What a window hears of it.
const wanted = wanted: {
    var mask: u32 = 0;
    for (@typeInfo(Kind).@"enum".field_names) |name| mask |= Kind.bit(@field(Kind, name));
    break :wanted mask;
};
const pinches = Kind.pinch_begin.bit() | Kind.pinch_update.bit() | Kind.pinch_end.bit();

/// One direction of the wheels of the pointer, whose place only grows and shrinks.
pub const Wheel = struct {
    /// Which of its numbers it is.
    number: u16,
    axis: enum { x, y },
    /// How much a step is.
    step: f64,
    place: f64 = 0,
    /// The place is one that it has later, so the next one says where it is, and not how far it
    /// went.
    is_ahead: bool = false,

    /// How far it went, in units of the app.
    fn move(wheel: *Wheel, place: f64) f32 {
        const steps = (place - wheel.place) / wheel.step;
        defer wheel.is_ahead = false;
        wheel.place = place;
        if (wheel.is_ahead) return 0;
        if (!std.math.isFinite(steps)) return 0;
        // Nothing says whether it was a wheel. Fingers nearly never move a whole step.
        // A fine wheel tells each notch in as many as eight parts.
        const parts = steps * 8;
        const length: f64 = if (parts == @round(parts)) wheel_length else finger_length;
        return @floatCast(steps * length);
    }
};

const wheels_max = 4;

pub const X11Pointer = struct {
    server: *const Server,
    queue: *EventQueue,
    wheels: [wheels_max]?Wheel = @splat(null),
    /// What the server said of them, while there may be news from before that.
    answer: ?struct { number: u16, wheels: [wheels_max]?Wheel } = null,
    /// Tells of the fingers over a touchpad since its version 2.4.
    has_pinches: bool = false,
    pinch_scale: f32 = 1,
    /// The finger on the screen that is followed. Others do nothing meanwhile.
    finger: ?u32 = null,
    /// Where it is in the whole screen, in pixels.
    finger_at: [2]f32 = .{ 0, 0 },
    /// Of the last thing that the person did. Copying needs to prove that it was asked for.
    time: ?u32 = null,
    /// The button that began it, while any is held.
    held: ?u8 = null,
    held_count: u8 = 0,
    /// Where the pointer is in the whole screen, in pixels.
    at_root: [2]f32 = .{ 0, 0 },
    device: u16 = 0,

    pub fn init(server: *const Server, queue: *EventQueue) !X11Pointer {
        const answer = server.ask(&wire.Pair{
            .head = .{ .major = server.input.major, .minor = 47 },
            .first = 2,
            .second = 4,
        }, "") orelse return error.DesktopMissing;
        defer answer.deinit();
        if (answer.read(u16, 8) < 2) return error.DesktopMissing;
        var pointer: X11Pointer = .{ .server = server, .queue = queue };
        pointer.has_pinches = answer.read(u16, 10) >= 4;
        pointer.learn_wheels();
        return pointer;
    }

    pub fn listen(pointer: *const X11Pointer, window: u32) void {
        pointer.server.send(&wire.SelectInput{
            .head = .{ .major = pointer.server.input.major, .minor = 46 },
            .window = window,
            .mask = if (pointer.has_pinches) wanted else wanted & ~@as(u32, pinches),
        }, "");
    }

    /// Where the wheels are now. They also move while the pointer is over other programs.
    fn learn_wheels(pointer: *X11Pointer) void {
        const answer = pointer.server.ask(&wire.Pair{
            .head = .{ .major = pointer.server.input.major, .minor = 48 },
            .first = wire.SelectInput.all_masters,
        }, "") orelse return;
        defer answer.deinit();
        pointer.wheels = wheels_of(answer.bytes()) orelse return;
        pointer.answer = .{ .number = answer.read(u16, 2), .wheels = pointer.wheels };
    }

    fn is_before_answer(pointer: *const X11Pointer, event: View) bool {
        const answer = pointer.answer orelse return false;
        const since: i16 = @bitCast(event.read(u16, 2) -% answer.number);
        return since < 0;
    }

    /// From here on the wheels are where the server said, also when they moved over other programs
    /// since the last thing that was heard.
    pub fn catch_up(pointer: *X11Pointer) void {
        const answer = pointer.answer orelse return;
        pointer.wheels = answer.wheels;
        pointer.answer = null;
    }

    /// The kind and the window of the app are already known. `scale` is how many pixels a unit
    /// has, and `offset` where that window starts, for one that floats.
    pub fn hear(
        pointer: *X11Pointer,
        event: View,
        window: WindowIndex,
        scale: f32,
        offset: Point,
    ) void {
        const kind: Kind = @fromBackingInt(event.read(u16, 8));
        if (!pointer.is_before_answer(event)) pointer.catch_up();
        // An answer of the server would already have what comes after this event.
        if (kind == .device_changed) return pointer.hear_device(event);
        const at: Point = .{
            .x = offset.x + event.fixed(40) / scale,
            .y = offset.y + event.fixed(44) / scale,
        };
        pointer.device = event.read(u16, 10);
        pointer.at_root = .{ event.fixed(32), event.fixed(36) };
        switch (kind) {
            .enter => {
                // When it entered twice before the answer, that one is good for both.
                if (pointer.answer == null) pointer.learn_wheels();
                for (&pointer.wheels) |*slot| if (slot.*) |*wheel| {
                    wheel.is_ahead = true;
                };
                if (pointer.held != null and !has_buttons(event)) {
                    // It went up while its window was hidden, and nobody said it.
                    pointer.let_go();
                    pointer.push(pointer.queue.state.pointer_window, .pointer_left);
                }
                pointer.push(window, .{ .pointer_entered = at });
            },
            // While a button is held it goes on telling where it is. When the button goes up
            // outside, this comes again. A window that it left before says it late.
            .leave => if (pointer.held == null and pointer.queue.state.pointer_window == window) {
                pointer.push(window, .pointer_left);
            },
            .motion => pointer.move(event, window, at),
            .button_press, .button_release => pointer.click(event, window, at, kind),
            .touch_begin, .touch_update, .touch_end => pointer.touch(event, window, at, kind),
            .pinch_begin, .pinch_update, .pinch_end => pointer.pinch(event, window, kind),
            else => {},
        }
    }

    /// Another device took the place of the last one. The event brings its wheels, with where each
    /// one was then.
    fn hear_device(pointer: *X11Pointer, event: View) void {
        // The keyboard of the server says it too, and has no wheels.
        if (event.read(u16, 10) != pointer.device) return;
        pointer.wheels = @splat(null);
        const start = 32;
        const found = wheels_in(event.bytes_from(start), 0, event.read(u16, 16)) orelse return;
        pointer.wheels = found.wheels;
    }

    /// Nobody says any more what becomes of the button that is held.
    pub fn let_go(pointer: *X11Pointer) void {
        pointer.held = null;
        pointer.held_count = 0;
    }

    /// Whether any is down, as an event that enters says it.
    fn has_buttons(event: View) bool {
        const size = @as(usize, event.read(u16, 50)) * 4;
        const at = 72;
        if (at + size > event.size()) return false;
        for (at..at + size) |place| if (event.read(u8, place) != 0) return true;
        return false;
    }

    fn move(pointer: *X11Pointer, event: View, window: WindowIndex, at: Point) void {
        const scrolled = pointer.scroll(event);
        const known = pointer.queue.state.pointer;
        const is_same = if (known) |place| place.x == at.x and place.y == at.y else false;
        // After something was dragged nobody says that the pointer is here again. When the app
        // knows that it is, this is one more step.
        if (!is_same) pointer.push(window, .{ .pointer_entered = at });
        if (scrolled.x == 0 and scrolled.y == 0) return;
        pointer.push(window, .{ .scrolled = scrolled });
    }

    /// Reads the numbers of the wheels, which are only there when they changed.
    fn scroll(pointer: *X11Pointer, event: View) Point {
        var scrolled: Point = .{ .x = 0, .y = 0 };
        const buttons_size = @as(usize, event.read(u16, 48)) * 4;
        const mask_size = @as(usize, event.read(u16, 50)) * 4;
        const mask_at = 80 + buttons_size;
        var at = mask_at + mask_size;
        if (at > event.size()) return scrolled;
        for (0..mask_size * 8) |number| {
            const byte = event.read(u8, mask_at + number / 8);
            if (byte >> @intCast(number % 8) & 1 == 0) continue;
            if (at + 8 > event.size()) return scrolled;
            const place = event.long_fixed(at);
            at += 8;
            for (&pointer.wheels) |*slot| {
                const wheel = &(slot.* orelse continue);
                if (wheel.number != number) continue;
                const length = wheel.move(place);
                switch (wheel.axis) {
                    .x => scrolled.x += length,
                    .y => scrolled.y += length,
                }
            }
        }
        return scrolled;
    }

    fn click(
        pointer: *X11Pointer,
        event: View,
        window: WindowIndex,
        at: Point,
        kind: Kind,
    ) void {
        const by_wheel = 1 << 16;
        const number = event.read(u32, 16);
        if (event.read(u32, 56) & by_wheel != 0) return;
        const is_down = kind == .button_press;
        // A device without lengths, such as the one of a program that writes for the person.
        if (number >= 4 and number <= 7) {
            if (is_down) pointer.push(window, .{ .scrolled = step_of(number) });
            return;
        }
        const button = button_of(number) orelse return;
        pointer.time = event.read(u32, 12);
        pointer.held_count = if (is_down) pointer.held_count +| 1 else pointer.held_count -| 1;
        if (is_down and pointer.held == null) pointer.held = @truncate(number);
        if (pointer.held_count == 0) pointer.held = null;
        pointer.push(window, .{ .pointer_entered = at });
        pointer.push(window, if (is_down)
            .{ .button_pressed = button }
        else
            .{ .button_released = button });
    }

    fn touch(pointer: *X11Pointer, event: View, window: WindowIndex, at: Point, kind: Kind) void {
        const which = event.read(u32, 16);
        if (kind == .touch_begin) {
            // The queue ends it with its window, and the server never says that it goes up there.
            const goes_on = pointer.finger != null and pointer.queue.state.finger != null;
            if (goes_on) return;
            pointer.finger = which;
            pointer.finger_at = pointer.at_root;
            pointer.time = event.read(u32, 12);
            return pointer.push(window, .{ .finger_pressed = at });
        }
        if (pointer.finger != which) return;
        pointer.finger_at = pointer.at_root;
        const its_window = pointer.queue.state.finger_window;
        if (kind == .touch_update) return pointer.push(its_window, .{ .finger_moved = at });
        pointer.finger = null;
        pointer.push(its_window, .finger_released);
    }

    fn pinch(pointer: *X11Pointer, event: View, window: WindowIndex, kind: Kind) void {
        switch (kind) {
            .pinch_begin => {
                pointer.pinch_scale = 1;
                pointer.push(window, .{ .pinched = .{ .what = .begin } });
            },
            .pinch_update => {
                const scale = event.fixed(64);
                // Nothing can be told from fingers that are at no distance.
                if (!(scale > 0)) return;
                const step = scale / pointer.pinch_scale;
                pointer.pinch_scale = scale;
                if (step == 1) return;
                pointer.push(window, .{ .pinched = .{ .what = .change, .scale = step } });
            },
            else => {
                const is_cancelled = event.read(u32, 96) & 1 != 0;
                pointer.push(window, .{ .pinched = .{
                    .what = if (is_cancelled) .cancel else .end,
                } });
            },
        }
    }

    /// The app hears no more of the finger that it follows. Null without one.
    pub fn take_finger(pointer: *X11Pointer) ?u32 {
        const finger = pointer.finger orelse return null;
        pointer.finger = null;
        if (pointer.queue.state.finger == null) return null;
        pointer.push(pointer.queue.state.finger_window, .finger_cancelled);
        return finger;
    }

    /// The desktop takes the pointer, and nobody says here that the button goes up.
    pub fn give_away(pointer: *X11Pointer) void {
        pointer.held = null;
        pointer.held_count = 0;
        // For any device that this app has.
        pointer.server.send(&wire.One{ .head = .{ .major = 27 }, .id = 0 }, "");
        pointer.server.send(&Ungrab{
            .head = .{ .major = pointer.server.input.major, .minor = 52 },
            .device = pointer.device,
        }, "");
        pointer.push(pointer.queue.state.pointer_window, .pointer_left);
    }

    const Ungrab = extern struct { head: wire.Head, time: u32 = 0, device: u16, pad: u16 = 0 };

    pub fn push(pointer: *X11Pointer, window: WindowIndex, input: Input) void {
        pointer.queue.push_in(now_ns(), window, .{ .input = input });
    }
};

/// The numbers of X11, which has the wheels in the middle.
fn button_of(number: u32) ?Button {
    return switch (number) {
        1 => .left,
        2 => .middle,
        3 => .right,
        8 => .side,
        9 => .extra,
        else => null,
    };
}

fn step_of(number: u32) Point {
    return switch (number) {
        4 => .{ .x = 0, .y = -wheel_length },
        5 => .{ .x = 0, .y = wheel_length },
        6 => .{ .x = -wheel_length, .y = 0 },
        else => .{ .x = wheel_length, .y = 0 },
    };
}

/// Of what the server says of its pointers. The first one with wheels is the one of the person.
/// Null when it is not whole.
fn wheels_of(bytes: []const u8) ?[wheels_max]?Wheel {
    const device_count = value(u16, bytes, 8) orelse return null;
    var at: usize = 32;
    for (0..device_count) |_| {
        const class_count = value(u16, bytes, at + 6) orelse return null;
        const name_size = value(u16, bytes, at + 8) orelse return null;
        at += 12 + name_size + wire.padding(name_size);
        const found = wheels_in(bytes, at, class_count) orelse return null;
        if (found.wheels[0] != null) return found.wheels;
        at = found.end;
    }
    return @splat(null);
}

const Found = struct { wheels: [wheels_max]?Wheel, end: u32 };

/// The wheels of one device, whose classes start at `start`. Null when they are not whole.
fn wheels_in(bytes: []const u8, start: usize, class_count: u16) ?Found {
    const class_valuator = 2;
    const class_scroll = 3;
    const vertical = 1;
    var wheels: [wheels_max]?Wheel = @splat(null);
    var count: usize = 0;
    var at = start;
    for (0..class_count) |_| {
        const size = @as(usize, value(u16, bytes, at + 2) orelse return null) * 4;
        // It would never end.
        if (size == 0) return null;
        if (value(u16, bytes, at).? == class_scroll and count < wheels_max) {
            const kind = value(u16, bytes, at + 8) orelse return null;
            const wheel: Wheel = .{
                .number = value(u16, bytes, at + 6) orelse return null,
                .axis = if (kind == vertical) .y else .x,
                .step = long_fixed(bytes, at + 16) orelse return null,
            };
            if (wheel.step != 0) {
                wheels[count] = wheel;
                count += 1;
            }
        }
        at += size;
    }
    const end = at;
    at = start;
    for (0..class_count) |_| {
        const size = @as(usize, value(u16, bytes, at + 2) orelse return null) * 4;
        if (value(u16, bytes, at).? == class_valuator) for (wheels[0..count]) |*wheel| {
            if (wheel.*.?.number != value(u16, bytes, at + 6) orelse return null) continue;
            wheel.*.?.place = long_fixed(bytes, at + 28) orelse return null;
        };
        at += size;
    }
    return .{ .wheels = wheels, .end = @intCast(end) };
}

fn long_fixed(bytes: []const u8, at: usize) ?f64 {
    const whole: f64 = @floatFromInt(value(i32, bytes, at) orelse return null);
    const parts: f64 = @floatFromInt(value(u32, bytes, at + 4) orelse return null);
    return whole + parts / 4_294_967_296;
}

/// The shapes that the pointer takes, made the first time that each one is wanted.
pub const Cursors = struct {
    server: *const Server,
    library: ?CursorLibrary = null,
    context: ?*anyopaque = null,
    /// Zero for the ones that nobody has.
    made: std.EnumArray(stdx.PointerShape, ?u32) = .initFill(null),

    pub fn init(server: *const Server, library: ?CursorLibrary) Cursors {
        var cursors: Cursors = .{ .server = server, .library = library };
        const some = library orelse return cursors;
        const screen = server.setup + server.screen.offset;
        const new = some.xcb_cursor_context_new;
        if (new(server.connection, screen, &cursors.context) < 0) cursors.context = null;
        return cursors;
    }

    /// The shapes go with the connection.
    pub fn deinit(cursors: *Cursors) void {
        if (cursors.context) |context| cursors.library.?.xcb_cursor_context_free(context);
        cursors.* = undefined;
    }

    pub fn get(cursors: *Cursors, shape: stdx.PointerShape) u32 {
        if (cursors.made.get(shape)) |made| return made;
        const made = if (shape == .none) cursors.make_nothing() else cursors.load(shape);
        cursors.made.set(shape, made);
        return made;
    }

    fn load(cursors: *Cursors, shape: stdx.PointerShape) u32 {
        const context = cursors.context orelse return 0;
        const load_cursor = cursors.library.?.xcb_cursor_load_cursor;
        for (names_of(shape)) |name| {
            const found = load_cursor(context, name);
            if (found != 0) return found;
        }
        return 0;
    }

    fn make_nothing(cursors: *Cursors) u32 {
        const server = cursors.server;
        const picture = server.new_id();
        // A picture that was just made has anything in it, so it is cleaned.
        server.send(&wire.Pixmap{
            .head = .{ .major = 53, .minor = 1 },
            .id = picture,
            .drawable = server.screen.root,
            .width = 1,
            .height = 1,
        }, "");
        const pen = server.new_id();
        const function_clear = [2]u32{ 1, 0 };
        server.send(&wire.Two{
            .head = .{ .major = 55 },
            .first = pen,
            .second = picture,
        }, std.mem.asBytes(&function_clear));
        const all = [2]u16{ 1, 1 };
        server.send(&wire.Two{
            .head = .{ .major = 70 },
            .first = picture,
            .second = pen,
        }, std.mem.asBytes(&[2]u32{ 0, @bitCast(all) }));
        const made = server.new_id();
        server.send(&wire.Cursor{
            .head = .{ .major = 93 },
            .id = made,
            .source = picture,
            .mask = picture,
        }, "");
        server.send(&wire.One{ .head = .{ .major = 60 }, .id = pen }, "");
        server.send(&wire.One{ .head = .{ .major = 54 }, .id = picture }, "");
        return made;
    }
};

/// As themes call it: first the name of CSS, and then the old one of X11.
fn names_of(shape: stdx.PointerShape) [2][*:0]const u8 {
    return switch (shape) {
        .default => .{ "default", "left_ptr" },
        .pointer => .{ "pointer", "hand2" },
        .text => .{ "text", "xterm" },
        .wait => .{ "wait", "watch" },
        .progress => .{ "progress", "left_ptr_watch" },
        .help => .{ "help", "question_arrow" },
        .crosshair => .{ "crosshair", "cross" },
        .move => .{ "move", "fleur" },
        .not_allowed => .{ "not-allowed", "crossed_circle" },
        .grab => .{ "grab", "openhand" },
        .grabbing => .{ "grabbing", "closedhand" },
        .ew_resize => .{ "ew-resize", "sb_h_double_arrow" },
        .ns_resize => .{ "ns-resize", "sb_v_double_arrow" },
        .nesw_resize => .{ "nesw-resize", "size_bdiag" },
        .nwse_resize => .{ "nwse-resize", "size_fdiag" },
        .col_resize => .{ "col-resize", "sb_h_double_arrow" },
        .row_resize => .{ "row-resize", "sb_v_double_arrow" },
        .zoom_in => .{ "zoom-in", "left_ptr" },
        .zoom_out => .{ "zoom-out", "left_ptr" },
        .none => unreachable,
    };
}

test "x11: a wheel says where it is, and fingers move less than a step" {
    var wheel: Wheel = .{ .number = 3, .axis = .y, .step = 120, .place = 600 };
    try std.testing.expectEqual(45, wheel.move(720));
    try std.testing.expectEqual(-90, wheel.move(480));
    try std.testing.expectEqual(3, wheel.move(504));
    try std.testing.expectEqual(0, wheel.move(504));
    // A fine one, whose notch comes in 1, 2, 4 or 8 parts, is a wheel all the same.
    wheel.place = 600;
    for ([_]f64{ 1, 2, 4, 8 }) |parts| {
        var length: f32 = 0;
        for (0..@intFromFloat(parts)) |_| length += wheel.move(wheel.place + 120 / parts);
        try std.testing.expectEqual(45, length);
    }
    wheel.step = 0;
    try std.testing.expectEqual(0, wheel.move(504));
}

test "x11: the wheels of the first pointer that has them, with where they are" {
    const Class = extern struct { kind: u16, size: u16, source: u16, number: u16 };
    var room: [256]u8 align(4) = undefined;
    var writer: std.Io.Writer = .fixed(&room);
    var head: [32]u8 = @splat(0);
    head[8] = 2;
    try writer.writeAll(&head);
    // One without wheels, whose name is not as long as what the protocol leaves for it.
    try writer.writeAll(std.mem.asBytes(&[6]u16{ 2, 1, 3, 0, 5, 1 }) ++ "first\x00\x00\x00");
    try writer.writeAll(std.mem.asBytes(&[6]u16{ 4, 1, 5, 2, 4, 1 }) ++ "pads");
    try writer.writeAll(std.mem.asBytes(&Class{ .kind = 3, .size = 6, .source = 4, .number = 3 }));
    try writer.writeAll(std.mem.asBytes(&[4]u16{ 1, 0, 0, 0 }));
    try writer.writeAll(std.mem.asBytes(&[2]u32{ 15, 0x8000_0000 }));
    try writer.writeAll(std.mem.asBytes(&Class{ .kind = 2, .size = 11, .source = 4, .number = 3 }));
    try writer.writeAll(std.mem.asBytes(&[9]u32{ 0, 0, 0, 0, 0, 31, 0, 0, 0 }));
    const bytes = writer.buffered();
    const wheels = wheels_of(bytes).?;
    try std.testing.expectEqual(null, wheels[1]);
    const expected: Wheel = .{ .number = 3, .axis = .y, .step = 15.5, .place = 31 };
    try std.testing.expectEqual(expected, wheels[0].?);
    for (32..bytes.len - 8) |size| try std.testing.expectEqual(null, wheels_of(bytes[0..size]));
}
