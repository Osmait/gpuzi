//! What is recorded in one window, done again in another one.

const std = @import("std");
const platform = @import("platform");
const stdx = @import("stdx");
const Case = @import("field_test.zig").Case;
const Desk = @import("outside_test.zig").Desk;
const Loaded = @import("recording.zig").Loaded;
const Reader = @import("recording.zig").Reader;
const Recording = @import("recording.zig").Recording;
const Shown = @import("recording.zig").Shown;
const version = @import("recording.zig").version;
const expect_equal = std.testing.expectEqual;
const expect_error = std.testing.expectError;
const expect_text = std.testing.expectEqualStrings;

const allocator = std.testing.allocator;
const compose = @import("field_test.zig").compose;
const key = @import("field_test.zig").key;
const commit = @import("field_test.zig").commit;

const geometry: platform.Geometry = .{
    .size = .{ .width = 100, .height = 20 },
    .scale_120 = 180,
};

const a_display = blk: {
    const display: stdx.Display = .{
        .name = .of("DP-1"),
        .place = .{ -1920, 0 },
        .size = .{ .width = 1920, .height = 1080 },
        .scale = 1.5,
        .rate_millihertz = 59_940,
    };
    var room: [stdx.Display.bytes_max]u8 = undefined;
    const written = room[0..display.write(&room).len].*;
    break :blk &written;
};

/// With a name, because what an action is comes from it.
const Wanted = enum { show, quit };

/// One of each thing that can be written.
const everything = [_]platform.Event{
    .{ .geometry = geometry },
    .frame_taken,
    .{ .message = .{ .channel = .of(2), .what = .line, .bytes = "a line" } },
    .{ .message = .{ .channel = .of(1), .what = .closed } },
    .{ .time_of_day = 1_765_000_000 },
    .{ .desktop = .{ .color_scheme = .dark } },
    .{ .desktop = .{ .reduces_motion = true } },
    .{ .desktop = .{ .text_scale = 1.25 } },
    .{ .desktop = .{ .title_buttons = .{ .left = .{ .close, .none, .none } } } },
    .{ .desktop = .{ .sleeps = true } },
    .{ .desktop = .{ .saves_power = true } },
    .{ .desktop = .{ .heat = .serious } },
    .{ .desktop = .{ .notice_access = .blocked } },
    .{ .desktop = .{ .keyboard_layout = "Español" } },
    .{ .desktop = .{ .display = .{ .number = 3 } } },
    .{ .desktop = .{ .display = .{ .number = 3, .told = a_display } } },
    .{ .desktop = .{ .files = .{ .window = .of(1), .answer = .chosen, .paths = "/a\x00/b\x00" } } },
    .{ .desktop = .{ .files = .{ .window = .main, .answer = .cancelled } } },
    .{ .desktop = .{ .screen = .{ .what = .shown, .video = 3, .width = 1920, .height = 1080 } } },
    .{ .desktop = .{ .screen = .{ .what = .ended, .video = 1 } } },
    .{ .desktop = .{ .notice = .{ .ticket = 7, .what = .pressed, .button = 2 } } },
    .{ .desktop = .{ .tray = .choice(.of(Wanted.quit)) } },
    .{ .desktop = .{ .global_shortcut = .{
        .news = .of(.ready, .of(Wanted.show)),
        .keys = "⌃⌥N",
    } } },
    .quit_requested,
    .{ .asked = .{
        .window = .of(1),
        .what = .select,
        .node = 9,
        .made = 1 << 40,
        .start = 2,
        .end = 5,
    } },
    .time_passed,
    .{ .input = .{ .pointer_entered = .{ .x = 1.5, .y = -2 } } },
    .{ .input = .{ .pointer_moved = .{ .x = 3, .y = 4 } } },
    .{ .input = .{ .scrolled = .{ .x = 0, .y = 15 } } },
    .{ .input = .{ .pinched = .{ .what = .change, .scale = 1.25 } } },
    .{ .input = .{ .slid = .lift } },
    .{ .input = .{ .pushed = .{ .depth = .deep, .amount = 0.75 } } },
    .{ .input = .{ .caps_lock_changed = true } },
    .{ .input = .{ .button_pressed = .middle } },
    .{ .input = .{ .button_released = .middle } },
    .{ .input = .pointer_left },
    .{ .input = .focus_gained },
    .{ .input = .{ .key_pressed = .{
        .key = @fromBackingInt(30),
        .stroke = stdx.Stroke.parse("ctrl+shift+a") catch unreachable,
        .text = platform.KeyText.of("ñ").?,
    } } },
    .{ .input = .{ .key_repeated = .{ .key = @fromBackingInt(30) } } },
    .{ .input = .{ .key_released = @fromBackingInt(30) } },
    .{ .composed = .{ .text = "にほ", .caret = .{ .start = 3, .end = 6 } } },
    .{ .composed = .{ .text = "に", .caret = null } },
    .{ .composed = .{} },
    .{ .input = .{ .text_written = platform.KeyText.of("日本").? } },
    .{ .input = .{ .modifiers_changed = .{ .ctrl = true, .super = true } } },
    .{ .input = .{ .finger_pressed = .{ .x = 5, .y = 6 } } },
    .{ .input = .{ .finger_moved = .{ .x = 5.5, .y = 7 } } },
    .{ .input = .finger_released },
    .{ .input = .finger_cancelled },
    .{ .input = .focus_lost },
    .{ .input = .{ .reset = .{
        .lost_count = 7,
        .focused = true,
        .pointer = .{ .x = 1, .y = 2 },
        .modifiers = .{ .shift = true },
    } } },
    .{ .input = .{ .reset = .{} } },
    .close_requested,
};

fn record_everything(recording: *Recording) void {
    recording.start(geometry);
    for (everything, 1..) |event, time_ns| {
        recording.add(.{ .time_ns = time_ns, .event = event }, false);
        if (time_ns % 3 > 0) continue;
        recording.end_turn(if (time_ns % 2 == 0) .shown else .same);
    }
    recording.end_turn(.lost);
}

test "recording: everything that is written is read again" {
    var recording: Recording = try .init(allocator, 4_096);
    defer recording.deinit(allocator);
    record_everything(&recording);
    const loaded: Loaded = try .load(recording.contents());
    try expect_equal(geometry, loaded.geometry);
    var turns = loaded.turns;
    for (everything, 1..) |event, time_ns| {
        const entry = (try turns.next()).?.entry;
        try expect_equal(time_ns, entry.time_ns);
        try std.testing.expectEqualDeep(event, entry.event);
        if (time_ns % 3 > 0) continue;
        const shown: Shown = if (time_ns % 2 == 0) .shown else .same;
        try expect_equal(shown, (try turns.next()).?.turn_end);
    }
    try expect_equal(.lost, (try turns.next()).?.turn_end);
    try expect_equal(null, try turns.next());
}

test "recording: the room of the buttons of the system is kept, and without them nothing is added" {
    var with: platform.Geometry = geometry;
    var sizes: [2]usize = undefined;
    for (&sizes, [_]stdx.Size{
        .{ .width = 0, .height = 0 },
        .{ .width = 76, .height = 32 },
    }) |*size, buttons| for ([_]bool{ false, true }) |has_own_edges| {
        var recording: Recording = try .init(allocator, 4_096);
        defer recording.deinit(allocator);
        with.state = .{ .has_own_edges = has_own_edges, .system_buttons = buttons };
        recording.start(with);
        recording.end_turn(.shown);
        const loaded: Loaded = try .load(recording.contents());
        try expect_equal(with, loaded.geometry);
        size.* = recording.contents().len;
    };
    try expect_equal(sizes[0] + 8, sizes[1]);
}

test "recording: all of the state of a window is kept, except what is of `Ui`" {
    const State = stdx.WindowState;
    const names = @typeInfo(State).@"struct".field_names;
    inline for (names) |name| {
        const is_of_ui = comptime std.mem.eql(u8, name, "is_active") or
            std.mem.eql(u8, name, "size");
        var with: platform.Geometry = geometry;
        const usual = @field(with.state, name);
        @field(with.state, name) = switch (@TypeOf(usual)) {
            bool => !usual,
            ?u8 => 3,
            stdx.Size => .{ .width = 76, .height = 32 },
            [2]f32 => .{ 5, 6 },
            else => @compileError("say what another value of " ++ name ++ " is"),
        };
        var recording: Recording = try .init(allocator, 4_096);
        defer recording.deinit(allocator);
        recording.start(with);
        recording.end_turn(.shown);
        const loaded: Loaded = try .load(recording.contents());
        try expect_equal(!is_of_ui, std.meta.eql(with, loaded.geometry));
    }
}

test "recording: another version is refused" {
    var recording: Recording = try .init(allocator, 4_096);
    defer recording.deinit(allocator);
    record_everything(&recording);
    const bytes = recording.bytes[0..recording.size];
    const place = bytes["gpuzi recording\n".len..][0..4];
    for ([_]u32{ 0, version - 1, version + 1, std.math.maxInt(u32) }) |other| {
        std.mem.writeInt(u32, place, other, .little);
        try expect_error(error.OtherVersion, Loaded.load(bytes));
    }
    std.mem.writeInt(u32, place, version, .little);
    _ = try Loaded.load(bytes);
    bytes[0] +%= 1;
    try expect_error(error.NotRecording, Loaded.load(bytes));
    try expect_error(error.NotRecording, Loaded.load(""));
}

test "recording: the format does not change without its version" {
    var recording: Recording = try .init(allocator, 4_096);
    defer recording.deinit(allocator);
    record_everything(&recording);
    // If this fails, what people recorded cannot be read any more: change `version` too.
    try expect_equal(15, version);
    const digest = std.hash.Wyhash.hash(0, recording.contents());
    try expect_equal(3940250590729744386, digest);
}

test "recording: the clipboard is left out" {
    var recording: Recording = try .init(allocator, 1 << 16);
    defer recording.deinit(allocator);
    var case: Case = try .init(64);
    defer case.deinit();
    case.app.recording = &recording;
    try case.app.clipboard().write(.clipboard, "from outside");
    try case.run(&.{ key("primary+v"), key("primary+v") });
    try expect_text("from outsidefrom outside", case.text());
    try expect_equal(null, std.mem.indexOf(u8, recording.contents(), "outside"));

    // Nobody copied anything in the run itself, so there is nothing to paste.
    var other: Case = try .init(64);
    defer other.deinit();
    try other.app.replay(other.ui.view(), try .load(recording.contents()));
    try expect_text("", other.text());
}

test "recording: a private field leaves only how many letters it has" {
    var recording: Recording = try .init(allocator, 1 << 16);
    defer recording.deinit(allocator);
    var case: Case = try .init(64);
    defer case.deinit();
    case.set_private(true);
    case.app.recording = &recording;
    try case.run(&.{
        letter(30, "ñ"),
        letter(31, "q"),
        letter(32, "Z"),
        key("left"),
        key("backspace"),
        // A dead key, which still writes nothing.
        .{ .key_pressed = .{ .key = @fromBackingInt(40) } },
        letter(33, "é"),
    });
    try expect_text("ñéZ", case.text());
    var turns = (try Loaded.load(recording.contents())).turns;
    while (try turns.next()) |step| {
        if (step != .entry or step.entry.event != .input) continue;
        const code: u32 = switch (step.entry.event.input) {
            .key_pressed, .key_repeated => |press| code: {
                for (press.text.slice()) |byte| try expect_equal('x', byte);
                break :code @backingInt(press.key);
            },
            .key_released => |released| @backingInt(released),
            else => continue,
        };
        // The second one is the key of `left` and `backspace`, which a letter had too.
        try std.testing.expect(code == 0 or code == 31);
    }
    var other: Case = try .init(64);
    defer other.deinit();
    other.set_private(true);
    try other.app.replay(other.ui.view(), try .load(recording.contents()));
    try expect_text("xxx", other.text());

    // The same keys in a field like any other.
    case.set_private(false);
    try case.run(&.{letter(34, "w")});
    try std.testing.expect(std.mem.indexOfScalar(u8, recording.contents(), 'w') != null);
}

fn letter(code: u32, text: []const u8) platform.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(code),
        .text = platform.KeyText.of(text).?,
    } };
}

test "recording: an input method is heard again, and in a private field only how long it was" {
    for ([_]bool{ false, true }) |is_private| {
        var recording: Recording = try .init(allocator, 1 << 16);
        defer recording.deinit(allocator);
        var case: Case = try .init(64);
        defer case.deinit();
        case.set_private(is_private);
        case.app.recording = &recording;
        try case.hear(&.{ compose("にほ", 3, 6), commit("日本"), compose("ご", 0, 0) });
        try expect_text("日本", case.text());
        var other: Case = try .init(64);
        defer other.deinit();
        other.set_private(is_private);
        try other.app.replay(other.ui.view(), try .load(recording.contents()));
        try expect_text(if (is_private) "xx" else "日本", other.text());
        const composed = other.ui.frame_of(.main).composition.composed().text;
        try expect_text(if (is_private) "x" else "ご", composed);
        for ([_][]const u8{ "に", "ほ", "日", "本", "ご" }) |secret| {
            const found = std.mem.indexOf(u8, recording.contents(), secret);
            try expect_equal(is_private, found == null);
        }
    }
}

/// Anything that a person could do in a field, and nothing that comes from outside.
fn random_input(prng: *stdx.Prng) platform.Input {
    const keys = [_]platform.Input{
        key("left"),      key("shift+left"), key("primary+a"), key("primary+c"), key("primary+x"),
        key("backspace"), key("primary+v"),  key("home"),      key("enter"),     key("tab"),
    };
    const letters = [_][]const u8{ "a", "ñ", " ", "e\u{301}", "漢" };
    const point: platform.Point = .{
        .x = @floatFromInt(prng.below(100)),
        .y = @floatFromInt(prng.below(20)),
    };
    return switch (prng.below(8)) {
        0, 1 => letter(30, letters[prng.below(letters.len)]),
        2, 3 => keys[prng.below(keys.len)],
        4 => .{ .pointer_entered = point },
        5 => .{ .pointer_moved = point },
        6 => .{ .button_pressed = .left },
        else => .{ .button_released = .left },
    };
}

test "recording: doing it again shows the same, also when frames were lost" {
    for (0..40) |seed| {
        var prng: stdx.Prng = .init(seed);
        var recording: Recording = try .init(allocator, 1 << 16);
        defer recording.deinit(allocator);
        var case: Case = try .init(24);
        defer case.deinit();
        case.app.recording = &recording;
        // A device that is lost again and again ends the app.
        const is_window = prng.chance(50);
        case.app.target.trouble = if (is_window) .window_changes else .device_lost;
        case.app.target.trouble_count = prng.below(if (is_window) 6 else 2);
        // One would be busy for ever.
        case.app.target.busy_every = if (prng.chance(50)) 0 else 2 + prng.below(3);
        var inputs: [60]platform.Input = undefined;
        for (&inputs) |*input| input.* = random_input(&prng);
        try case.run(&inputs);

        var other: Case = try .init(24);
        defer other.deinit();
        try other.app.replay(other.ui.view(), try .load(recording.contents()));
        try expect_text(case.text(), other.text());
        try expect_text(case.selected(), other.selected());
        try expect_equal(case.app.frame_count, other.app.frame_count);
        const pages = [_]*Case{ &case, &other };
        var states: [2]@TypeOf(case.ui.store.read(case.page).?.state) = undefined;
        for (pages, &states) |page, *state| state.* = page.ui.store.read(page.page).?.state;
        try expect_equal(states[0], states[1]);
        try std.testing.expectEqualSlices(
            u8,
            std.mem.sliceAsBytes(case.app.shown()),
            std.mem.sliceAsBytes(other.app.shown()),
        );
    }
}

test "recording: what a screen reader asked for is done again without one" {
    var recording: Recording = try .init(allocator, 1 << 12);
    defer recording.deinit(allocator);
    var case: Case = try .init(24);
    defer case.deinit();
    case.app.recording = &recording;
    var asked: [5]platform.Event = undefined;
    for (&asked, std.enums.values(platform.Asked.What)) |*event, what| {
        event.* = .{ .asked = .{ .window = .main, .what = what, .node = 1, .made = 1 } };
    }
    try case.hear(&asked);
    var other: Case = try .init(24);
    defer other.deinit();
    // As if the app had been made without a voice.
    other.ui.reader.?.deinit(allocator);
    other.ui.reader = null;
    other.ui.sources.voice.?.deinit(allocator);
    other.ui.sources.voice = null;
    try other.app.replay(other.ui.view(), try .load(recording.contents()));
    try expect_equal(case.app.frame_count, other.app.frame_count);
}

test "recording: the parts of a long text are kept, also in a private field" {
    var recording: Recording = try .init(allocator, 1 << 12);
    defer recording.deinit(allocator);
    recording.start(geometry);
    const long = "日本語を書いています";
    for ([_]bool{ false, true }) |is_private| {
        var pieces: platform.KeyText.Pieces = .{ .rest = long };
        while (pieces.next()) |piece| {
            const input: platform.Input = .{ .text_written = piece };
            recording.add(.{ .time_ns = 1, .event = .{ .input = input } }, is_private);
        }
    }
    const loaded: Loaded = try .load(recording.contents());
    var turns = loaded.turns;
    for ([_]bool{ false, true }) |is_private| {
        var pieces: platform.KeyText.Pieces = .{ .rest = long };
        while (pieces.next()) |piece| {
            const again = (try turns.next()).?.entry.event.input.text_written;
            try expect_equal(piece.part, again.part);
            try expect_equal(is_private, !std.mem.eql(u8, piece.slice(), again.slice()));
        }
    }
    try expect_equal(null, try turns.next());
}

test "recording: timers, lines and the time come again from the recording alone" {
    var recording: Recording = try .init(allocator, 1 << 16);
    defer recording.deinit(allocator);
    const line: platform.Message = .{ .channel = .of(0), .what = .line, .bytes = "ab" };
    const closed: platform.Message = .{ .channel = .of(0), .what = .closed };
    var states: [2]Desk.State = undefined;
    for (&states, 0..) |*state, round| {
        var desk: Desk = undefined;
        try desk.init();
        defer desk.deinit();
        _ = try desk.ui.store.timers.every(desk.diary.on(.tick), 7);
        desk.ui.sources.channels.open(.of(0), "first", .lines);
        if (round == 0) {
            desk.app.recording = &recording;
            try desk.app.run(desk.ui.view(), &.{
                .{ .time_ns = 10, .event = .{ .message = line } },
                .{ .time_ns = 11, .event = .{ .time_of_day = 60 } },
                .{ .time_ns = 30, .event = .{ .message = closed } },
                .{ .time_ns = 50 },
            });
        } else try desk.app.replay(desk.ui.view(), try .load(recording.contents()));
        state.* = desk.state();
    }
    try expect_equal(states[0], states[1]);
    try std.testing.expect(states[0].size >= 10);
}

test "recording: when it is full, what came before can be done again" {
    for ([_]u32{ Recording.size_min, 100, 101, 102, 150, 400 }) |bytes_max| {
        var recording: Recording = try .init(allocator, bytes_max);
        defer recording.deinit(allocator);
        var case: Case = try .init(64);
        defer case.deinit();
        case.app.recording = &recording;
        try case.type_text("some letters");
        try std.testing.expect(recording.is_cut);
        var other: Case = try .init(64);
        defer other.deinit();
        try other.app.replay(other.ui.view(), try .load(recording.contents()));
        try std.testing.expect(std.mem.startsWith(u8, case.text(), other.text()));
    }
}

test "recording: bytes that are cut or changed are refused, or can be done without harm" {
    var recording: Recording = try .init(allocator, 4_096);
    defer recording.deinit(allocator);
    record_everything(&recording);
    const good = recording.contents();
    var refused: u32 = 0;
    for (0..good.len) |size| {
        _ = Loaded.load(good[0..size]) catch |failure| {
            const is_expected = failure == error.Cut or failure == error.NotRecording;
            try std.testing.expect(is_expected);
            refused += 1;
        };
    }
    try std.testing.expect(refused > good.len / 2);

    var prng: stdx.Prng = .init(5);
    var done: u32 = 0;
    for (0..400) |_| {
        var changed: [4_096]u8 = undefined;
        @memcpy(changed[0..good.len], good);
        for (0..1 + prng.below(3)) |_| {
            const header = "gpuzi recording\n".len + 4;
            const place = header + prng.below(@intCast(good.len - header));
            changed[place] = @truncate(prng.below(256));
        }
        const loaded = Loaded.load(changed[0..good.len]) catch continue;
        done += 1;
        var case: Case = try .init(16);
        defer case.deinit();
        try case.app.replay(case.ui.view(), loaded);
    }
    try std.testing.expect(done > 50);
}

/// What a recording says, without when.
fn expect_same_events(one: []const u8, other: []const u8) !void {
    var turns = (try Loaded.load(one)).turns;
    var others = (try Loaded.load(other)).turns;
    while (try next_event(&turns)) |event| {
        try std.testing.expectEqualDeep(event, (try next_event(&others)).?);
    }
    try expect_equal(null, try next_event(&others));
}

fn next_event(turns: anytype) !?platform.Event {
    while (try turns.next()) |step| if (step == .entry) return step.entry.event;
    return null;
}

test "recording: a private field does not say which letters are capital ones" {
    const shift: platform.Input = .{ .modifiers_changed = .{ .shift = true } };
    const nothing: platform.Input = .{ .modifiers_changed = .{} };
    var recordings: [2]Recording = undefined;
    for (&recordings) |*recording| recording.* = try .init(allocator, 1 << 16);
    defer for (&recordings) |*recording| recording.deinit(allocator);
    for (&recordings, [_][]const platform.Input{
        &.{ letter(30, "a"), letter(31, "b") },
        &.{ letter(30, "a"), shift, letter(31, "B"), nothing },
    }) |*recording, inputs| {
        var case: Case = try .init(64);
        defer case.deinit();
        case.set_private(true);
        case.app.recording = recording;
        try case.run(inputs);
    }
    try expect_same_events(recordings[0].contents(), recordings[1].contents());
}

test "recording: a press with shift is the same again, also in a private field" {
    const enter: platform.Input = .{ .pointer_entered = .{ .x = 10, .y = 5 } };
    for ([_]bool{ false, true }) |is_private| {
        var recording: Recording = try .init(allocator, 1 << 16);
        defer recording.deinit(allocator);
        var case: Case = try .init(64);
        defer case.deinit();
        case.set_private(is_private);
        case.app.recording = &recording;
        try case.run(&.{
            letter(30, "a"),                              letter(31, "b"),
            letter(30, "c"),                              letter(31, "d"),
            .{ .modifiers_changed = .{ .shift = true } }, enter,
            .{ .button_pressed = .left },                 .{ .button_released = .left },
            .{ .modifiers_changed = .{} },
        });
        try expect_text("cd", case.selected());
        var other: Case = try .init(64);
        defer other.deinit();
        other.set_private(is_private);
        try other.app.replay(other.ui.view(), try .load(recording.contents()));
        try expect_text(if (is_private) "xx" else "cd", other.selected());
    }
}
