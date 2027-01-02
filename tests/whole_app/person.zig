//! A person who does anything at all: moves, presses, writes, drags, scrolls and changes the size
//! of the window, in no order. It goes more to what can be used, because most of a window is
//! nothing.

const std = @import("std");
const gpuzi = @import("gpuzi");

const Input = gpuzi.testing.Input;
const Moment = gpuzi.testing.Moment;
const Point = gpuzi.testing.Point;

/// What a person may aim at, in each window that is open.
pub const Targets = struct {
    places: [places_max]Place = undefined,
    count: u32 = 0,

    pub const Place = struct { window: gpuzi.WindowIndex, box: gpuzi.Rect };
    const places_max = 1_024;

    pub fn add(targets: *Targets, window: gpuzi.WindowIndex, box: gpuzi.Rect) void {
        if (targets.count == places_max or box.width <= 0 or box.height <= 0) return;
        targets.places[targets.count] = .{ .window = window, .box = box };
        targets.count += 1;
    }
};

const strokes = strokes: {
    @setEvalBranchQuota(20_000);
    const names = [_][]const u8{
        // zig fmt: off
        "tab", "shift+tab", "enter", "space", "escape", "up", "down", "left", "right", "home",
        "end", "page_up", "page_down", "backspace", "delete", "shift+left", "shift+down",
        "primary+a", "primary+c", "primary+v", "primary+x", "primary+z", "ctrl+enter", "ctrl+o",
        "ctrl+n", "ctrl+d",
        // zig fmt: on
    };
    var all: [names.len]gpuzi.testing.Stroke = undefined;
    for (&all, names) |*each, name| each.* = gpuzi.testing.stroke(name);
    break :strokes all;
};
/// Letters of one, two, three and four bytes, one that joins the one before, and right to left.
const texts = [_][]const u8{ "a", " ", "é", "漢字", "👩\u{200d}🚀", "\u{301}", "שלום", "one two" };

pub const Person = struct {
    prng: std.Random,
    targets: *const Targets,
    size: gpuzi.Size,
    /// Of each window after the first one, when it opens.
    other_size: gpuzi.Size,
    window_count: u8,
    now_ns: u64,
    moments: []Moment,
    count: u32 = 0,

    /// `action_count` things, each one some moments after the one before or in the same turn.
    pub fn acts(person: *Person, action_count: u32) void {
        for (0..action_count) |_| person.act();
    }

    pub fn comes(person: *Person) void {
        person.input(.main, .focus_gained);
    }

    /// Nothing is held and nobody looks at the window any more.
    pub fn leaves(person: *Person) void {
        for ([_]gpuzi.testing.MouseButton{ .left, .right, .middle }) |button| {
            person.input(.main, .{ .button_released = button });
        }
        person.input(.main, .finger_cancelled);
        person.add(.{ .time_ns = 0, .event = .{ .drop = .left } });
        person.input(.main, .{ .modifiers_changed = .{} });
        // One where the pointer or the focus is not says nothing.
        for (0..person.window_count) |index| {
            person.input(.of(index), .pointer_left);
            person.input(.of(index), .focus_lost);
        }
        // A wide window again, in which everything has room. The others too: the next run starts
        // with the size that each one had when it opened, and what they show is compared with it.
        for (0..person.window_count) |index| person.add(.{
            .time_ns = 0,
            .window = .of(index),
            .event = .{ .geometry = .{
                .size = if (index == 0) person.size else person.other_size,
                .scale_120 = 120,
            } },
        });
    }

    pub fn waits(person: *Person, milliseconds: u32) void {
        const step = 20;
        for (0..milliseconds / step) |_| {
            person.now_ns += step * std.time.ns_per_ms;
            person.add(.{ .time_ns = 0 });
        }
    }

    fn act(person: *Person) void {
        const prng = person.prng;
        if (prng.uintLessThan(u32, 4) == 0) {
            person.input(.main, .{ .button_released = .left });
            person.input(.main, .finger_released);
        }
        switch (prng.uintLessThan(u32, 100)) {
            0...26 => person.click(),
            27...31 => person.chooses(),
            32...37 => person.points(),
            38...45 => person.drags(),
            46...51 => person.scrolls(),
            52...67 => person.strikes(),
            68...73 => person.writes(),
            74...77 => person.touches(),
            78...80 => person.resizes(person.window()),
            81...83 => person.input(person.window(), .focus_gained),
            84...85 => person.input(.main, .focus_lost),
            86...87 => person.input(.main, .pointer_left),
            88...91 => person.waits(20 * (1 + prng.uintLessThan(u32, 24))),
            92...94 => person.drops(),
            95 => if (person.prng.boolean()) person.pinches() else person.slides(),
            96 => person.input(.main, .{ .modifiers_changed = .{
                .ctrl = prng.boolean(),
                .shift = prng.boolean(),
            } }),
            97 => person.loses(),
            98 => if (person.window_count > 1) person.add(.{
                .time_ns = 0,
                .event = .close_requested,
                .window = .of(1 + prng.uintLessThan(u8, person.window_count - 1)),
            }),
            else => person.add(.{ .time_ns = 0, .event = .{
                .time_of_day = prng.uintLessThan(u64, 1 << 33),
            } }),
        }
    }

    fn click(person: *Person) void {
        person.points();
        const button: gpuzi.testing.MouseButton = switch (person.prng.uintLessThan(u32, 8)) {
            0, 1 => .right,
            2 => .middle,
            else => .left,
        };
        const is_double = person.prng.uintLessThan(u32, 5) == 0;
        for (0..@as(u32, if (is_double) 2 else 1)) |_| {
            person.input(.main, .{ .button_pressed = button });
            // Sometimes it stays held while other things happen.
            if (person.prng.uintLessThan(u32, 20) == 0) return;
            person.input(.main, .{ .button_released = button });
        }
    }

    fn drags(person: *Person) void {
        person.points();
        person.input(.main, .{ .button_pressed = .left });
        for (0..1 + person.prng.uintLessThan(u32, 4)) |_| {
            person.input(.main, .{ .pointer_moved = person.somewhere().at });
        }
        if (person.prng.uintLessThan(u32, 4) > 0) {
            person.input(.main, .{ .button_released = .left });
        }
    }

    fn points(person: *Person) void {
        const place = person.somewhere();
        // One that was inside already only moves.
        person.input(place.window, .{ .pointer_entered = place.at });
    }

    fn scrolls(person: *Person) void {
        person.points();
        // Now and then to an end, whatever there is on the way.
        const is_far = person.prng.uintLessThan(u32, 6) == 0;
        const far = person.prng.floatNorm(f32) * @as(f32, if (is_far) 1 << 20 else 120);
        const is_across = person.prng.uintLessThan(u32, 5) == 0;
        const distance: Point = if (is_across) .{ .x = far, .y = 0 } else .{ .x = 0, .y = far };
        person.input(.main, .{ .scrolled = distance });
    }

    /// Opens the menu of something and goes down it, into the menus that are inside too.
    fn chooses(person: *Person) void {
        const down = comptime gpuzi.testing.stroke("down");
        const prng = person.prng;
        person.points();
        person.input(.main, .{ .button_pressed = .right });
        person.input(.main, .{ .button_released = .right });
        person.waits(20);
        for (0..1 + prng.uintLessThan(u32, 2)) |_| {
            for (0..prng.uintLessThan(u32, 8)) |_| person.strike(down);
            person.strike(comptime gpuzi.testing.stroke("right"));
        }
        person.strike(comptime gpuzi.testing.stroke("enter"));
    }

    fn strike(person: *Person, stroke: gpuzi.testing.Stroke) void {
        person.press(.{ .key = @fromBackingInt(31), .stroke = stroke });
    }

    fn strikes(person: *Person) void {
        const index = person.prng.uintLessThan(usize, strokes.len);
        person.strike(strokes[index]);
    }

    fn writes(person: *Person) void {
        const text = texts[person.prng.uintLessThan(usize, texts.len)];
        const written = gpuzi.testing.KeyText.of(text).?;
        if (person.prng.boolean()) return person.input(.main, .{ .text_written = written });
        person.press(.{ .key = @fromBackingInt(30), .text = written });
    }

    fn press(person: *Person, pressed: gpuzi.testing.KeyPress) void {
        person.input(.main, .{ .key_pressed = pressed });
        const again = person.prng.uintLessThan(u32, 8);
        if (again < 3) for (0..again) |_| person.input(.main, .{ .key_repeated = pressed });
        person.input(.main, .{ .key_released = pressed.key });
    }

    fn touches(person: *Person) void {
        const place = person.somewhere();
        person.input(place.window, .{ .finger_pressed = place.at });
        for (0..person.prng.uintLessThan(u32, 4)) |_| {
            person.input(.main, .{ .finger_moved = person.somewhere().at });
        }
        const is_lost = person.prng.uintLessThan(u32, 4) == 0;
        person.input(.main, if (is_lost) .finger_cancelled else .finger_released);
    }

    fn pinches(person: *Person) void {
        person.points();
        person.input(.main, .{ .pinched = .{ .what = .begin } });
        person.input(.main, .{ .pinched = .{ .what = .change, .scale = 1.3 } });
        person.input(.main, .{ .pinched = .{ .what = .end } });
    }

    /// Two fingers, which do not always say how they end.
    fn slides(person: *Person) void {
        person.points();
        person.input(.main, .{ .slid = .begin });
        for (0..person.prng.uintLessThan(u32, 5)) |_| {
            const x: f32 = @floatFromInt(person.prng.intRangeAtMost(i32, -60, 60));
            const y: f32 = @floatFromInt(person.prng.intRangeAtMost(i32, -20, 20));
            person.input(.main, .{ .scrolled = .{ .x = x, .y = y } });
        }
        person.input(.main, .{ .slid = person.prng.enumValue(gpuzi.testing.Slide) });
    }

    /// Each window after the first one, so that no luck is needed for it to be open and of another
    /// size when a run ends.
    pub fn resizes_others(person: *Person) void {
        for (1..person.window_count) |index| person.resizes(.of(index));
    }

    /// Also to one where hardly anything has room, and to another scale.
    fn resizes(person: *Person, which: gpuzi.WindowIndex) void {
        const prng = person.prng;
        const scales = [_]u32{ 120, 150, 180, 240 };
        person.add(.{
            .time_ns = 0,
            .window = which,
            .event = .{ .geometry = .{
                .size = .{
                    .width = 1 + prng.uintLessThan(u32, person.size.width * 2),
                    .height = 1 + prng.uintLessThan(u32, person.size.height * 2),
                },
                .scale_120 = scales[prng.uintLessThan(usize, scales.len)],
                .state = .{ .is_maximized = prng.boolean(), .is_active = prng.boolean() },
            } },
        });
    }

    /// From another program.
    fn drops(person: *Person) void {
        const place = person.somewhere();
        const is_text = person.prng.boolean();
        for (0..1 + person.prng.uintLessThan(u32, 2)) |_| person.add(.{
            .time_ns = 0,
            .window = place.window,
            .event = .{ .drop = .{ .over = .{
                .at = person.somewhere().at,
                .kinds = .{ .files = !is_text, .text = is_text },
            } } },
        });
        if (person.prng.uintLessThan(u32, 3) == 0) {
            const left: gpuzi.testing.Event = .{ .drop = .left };
            return person.add(.{ .time_ns = 0, .window = place.window, .event = left });
        }
        person.add(.{ .time_ns = 0, .window = place.window, .event = .{ .drop = .{ .dropped = .{
            .at = place.at,
            .kind = if (is_text) .text else .files,
            .bytes = if (is_text) "dropped" else "/a/file\x00",
        } } } });
    }

    fn loses(person: *Person) void {
        const place = person.somewhere();
        person.input(.main, .{ .reset = .{
            .lost_count = 3,
            .pointer = if (person.prng.boolean()) place.at else null,
            .pointer_window = place.window,
            .focused = person.prng.boolean(),
        } });
    }

    fn window(person: *Person) gpuzi.WindowIndex {
        return .of(person.prng.uintLessThan(u8, person.window_count));
    }

    /// Mostly in the middle of something, and sometimes right at its edge or out of everything.
    fn somewhere(person: *Person) struct { window: gpuzi.WindowIndex, at: Point } {
        const prng = person.prng;
        const targets = person.targets;
        if (targets.count > 0 and prng.uintLessThan(u32, 4) > 0) {
            const place = targets.places[prng.uintLessThan(u32, targets.count)];
            const parts = [_]f32{ 0, 0.1, 0.5, 0.5, 0.5, 0.9, 1 };
            return .{ .window = place.window, .at = .{
                .x = place.box.x + place.box.width * parts[prng.uintLessThan(usize, parts.len)],
                .y = place.box.y + place.box.height * parts[prng.uintLessThan(usize, parts.len)],
            } };
        }
        return .{ .window = person.window(), .at = .{
            .x = (prng.float(f32) * 1.2 - 0.1) * @as(f32, @floatFromInt(person.size.width)),
            .y = (prng.float(f32) * 1.2 - 0.1) * @as(f32, @floatFromInt(person.size.height)),
        } };
    }

    fn input(person: *Person, which: gpuzi.WindowIndex, what: Input) void {
        person.add(.{ .time_ns = 0, .window = which, .event = .{ .input = what } });
    }

    fn add(person: *Person, given: Moment) void {
        // What does not fit is not done. Whoever calls it gives room for everything.
        if (person.count == person.moments.len) return;
        var moment = given;
        // Several things in one turn, with no frame in between.
        const together = person.prng.uintLessThan(u32, 4) == 0;
        if (!together) person.now_ns += 4 * std.time.ns_per_ms;
        moment.time_ns = person.now_ns;
        moment.and_next = moment.event != null and together;
        person.moments[person.count] = moment;
        person.count += 1;
    }
};
