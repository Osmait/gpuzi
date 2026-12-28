//! Checks animation (U5, ADR 0039) in an app without a screen, whose script brings a frame every
//! 16 ms: a recording replayed shows the same frames, and the window sleeps when nothing moves.
//!
//! animation [--ledger FILE]

const std = @import("std");
const core = @import("core");
const ledger = @import("ledger");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

const ms = 1_000_000;
const duration_ns = 300 * ms;
const frame_ns = 16 * ms;
/// The script ends long after the last transition.
const end_ns = 1_200 * ms;

const gray: scene.Color = .{ .red = 90, .green = 90, .blue = 90 };
const green: scene.Color = .{ .red = 60, .green = 200, .blue = 90 };

/// What a view drew in each frame, as it describes itself.
const Log = struct {
    seen: [256]Seen = undefined,
    count: u32 = 0,

    const Seen = struct { time_ns: u64, opacity: f32, fill: scene.Color, place: [2]f32 };

    fn add(log: *Log, seen: Seen) void {
        assert(log.count < log.seen.len);
        log.seen[log.count] = seen;
        log.count += 1;
    }

    fn slice(log: *const Log) []const Seen {
        return log.seen[0..log.count];
    }
};

const Fader = struct {
    const Context = core.Context(Fader);

    state: struct {
        is_shown: bool = false,
        opacity: core.Transition(f32) = .at_rest(0.25),
        fill: core.Transition(scene.Color) = .at_rest(gray),
        place: core.Transition([2]f32) = .at_rest(.{ 0, 0 }),
    },
    /// Outside, so that it stays after the run.
    data: struct { log: *Log },

    /// The log belongs to whoever reads it.
    pub fn deinit(_: *Fader) void {}

    pub fn toggle(it: *Fader, context: *Context) void {
        const state = &it.state;
        state.is_shown = !state.is_shown;
        const now = context.now_ns();
        state.opacity.go(if (state.is_shown) 1 else 0.25, now, duration_ns);
        state.fill.go(if (state.is_shown) green else gray, now, duration_ns);
        const place: [2]f32 = if (state.is_shown) .{ 60, 20 } else .{ 0, 0 };
        state.place.go(place, now, duration_ns);
        context.notify();
    }

    pub fn describe(it: *const Fader, context: *const Context, builder: *core.Builder) !void {
        const state = &it.state;
        const now = context.now_ns();
        const seen: Log.Seen = .{
            .time_ns = now,
            .opacity = state.opacity.value(now),
            .fill = state.fill.value(now),
            .place = state.place.value(now),
        };
        it.data.log.add(seen);
        const is_moving = state.opacity.is_moving(now) or state.fill.is_moving(now) or
            state.place.is_moving(now);
        if (is_moving) context.next_frame();
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = 40 },
                .height = .{ .points = 40 },
                .margin = .{ .left = seen.place[0], .top = seen.place[1] },
            },
            .fill = seen.fill,
            .opacity = seen.opacity,
            .on_click = context.on(.toggle),
        });
        builder.close();
    }
};

const Case = struct {
    ui: runtime.Ui,
    app: runtime.HeadlessApp,
    log: *Log,

    fn init(allocator: std.mem.Allocator) !Case {
        const log = try allocator.create(Log);
        log.* = .{};
        var ui: runtime.Ui = try .init(allocator, .{
            .entities = &.{.of(Fader, 1)},
            .fonts = null,
        });
        ui.show(try ui.create(Fader, .{ .state = .{}, .data = .{ .log = log } }));
        const app: runtime.HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 200, .height = 100 },
            .primitives_max = 16,
        });
        return .{ .ui = ui, .app = app, .log = log };
    }
};

/// A frame every 16 ms, a click at 100 ms, and another at 260 ms that turns it back halfway.
fn script(allocator: std.mem.Allocator) ![]platform.Moment {
    var moments: std.ArrayList(platform.Moment) = .empty;
    var time_ns: u64 = frame_ns;
    while (time_ns <= end_ns) : (time_ns += frame_ns) {
        try moments.append(allocator, .{ .time_ns = time_ns });
        // Where the box is then: still at the start, and most of the way at the second one.
        const click: ?[2]f32 = switch (time_ns) {
            96 * ms => .{ 10, 10 },
            256 * ms => .{ 70, 35 },
            else => null,
        };
        const point = click orelse continue;
        for ([_]platform.Input{
            .{ .pointer_entered = .{ .x = point[0], .y = point[1] } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
            .pointer_left,
        }) |input| {
            const click_ns = time_ns + 4 * ms;
            try moments.append(allocator, .{ .time_ns = click_ns, .event = .{ .input = input } });
        }
    }
    return moments.toOwnedSlice(allocator);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        ledger_path = words[2];
    } else if (words.len != 1) return error.WrongArguments;
    const moments = try script(arena);
    var recording: runtime.Recording = try .init(arena, 1 << 20);
    var first: Case = try .init(arena);
    first.app.recording = &recording;
    try first.app.run(first.ui.view(), moments);
    try check_sleeps(first.log.slice(), first.app.frame_count + first.app.same_count);
    std.debug.print("animation: {d} frames, then asleep\n", .{first.app.frame_count});

    var second: Case = try .init(arena);
    try second.app.replay(second.ui.view(), try .load(recording.contents()));
    try check_replay(&first, &second);
    std.debug.print("animation: the replay shows the same {d} frames\n", .{second.log.count});
    const checks = [_][]const u8{ "animation.sleeps", "animation.replay" };
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}

/// Each frame while it moves is described with its own time, and then nothing is drawn.
fn check_sleeps(log: []const Log.Seen, frame_count: u32) !void {
    // Still until the click, then turned back halfway, so it ends a transition after that.
    const end_of_motion_ns = 260 * ms + duration_ns;
    var last_ns: u64 = 0;
    var moving_count: u32 = 0;
    for (log, 0..) |seen, index| {
        // Events at the same time may each bring a frame.
        if (seen.time_ns < last_ns) return error.FrameWithoutItsTime;
        last_ns = seen.time_ns;
        if (seen.time_ns < 100 * ms and index > 0) return error.DrawnWhileStill;
        if (seen.time_ns > 100 * ms and seen.time_ns < end_of_motion_ns) moving_count += 1;
    }
    // One for each frame of the screen while it moves.
    const expected = (end_of_motion_ns - 100 * ms) / frame_ns;
    if (moving_count + 1 < expected) return error.FramesMissing;
    if (last_ns < end_of_motion_ns) return error.EndedEarly;
    if (last_ns >= end_of_motion_ns + frame_ns) return error.NeverSleeps;
    const end = log[log.len - 1];
    if (end.opacity != 0.25 or end.place[0] != 0 or !std.meta.eql(end.fill, gray)) {
        return error.EndedElsewhere;
    }
    // Each frame that it described was sent or was the same, and there is none more.
    if (frame_count != log.len) return error.FramesWithoutChange;
}

fn check_replay(first: *const Case, second: *const Case) !void {
    const before = first.log.slice();
    const after = second.log.slice();
    if (before.len != after.len) return error.ReplayDiffers;
    for (before, after) |one, other| {
        if (!std.meta.eql(one, other)) return error.ReplayDiffers;
    }
    if (first.app.frame_count != second.app.frame_count) return error.ReplayDiffers;
    if (first.app.same_count != second.app.same_count) return error.ReplayDiffers;
    const shown = std.mem.sliceAsBytes(first.app.shown());
    if (!std.mem.eql(u8, shown, std.mem.sliceAsBytes(second.app.shown()))) {
        return error.ReplayDiffers;
    }
}
