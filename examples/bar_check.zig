//! The bar without a desktop: a script says what Hyprland and the user do, good and bad, and then
//! it looks at what was asked and what is shown. Nothing waits, so it takes no time.

const std = @import("std");
const gpuzi = @import("gpuzi");
const hyprland = @import("hyprland.zig");
const view = @import("bar_view.zig");
const ChannelIndex = gpuzi.ChannelIndex;
const Bar = view.Bar;

const size: gpuzi.Size = .{ .width = 1_000, .height = view.height };
const font_size_max = 16 << 20;

pub fn check(gpa: std.mem.Allocator, io: std.Io, font_path: ?[]const u8) !void {
    var options = view.options;
    options.sources.is_scripted = true;
    var family: [1]gpuzi.FontFamily = .{.{ .name = "sans" }};
    const font = if (font_path) |path| try read_font(gpa, io, path) else null;
    defer if (font) |bytes| gpa.free(bytes);
    family[0].bytes = font;
    options.fonts = .{ .families = &family };
    // The same script has to give the same pictures.
    const first = try play(gpa, options);
    if (first != try play(gpa, options)) return error.SecondRunDiffers;
}

fn read_font(gpa: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(font_size_max));
}

const Stage = struct {
    ui: gpuzi.Ui,
    app: gpuzi.testing.HeadlessApp,
    bar: gpuzi.Entity(Bar),
    now_ns: u64 = 0,
    pictures: std.hash.Wyhash = .init(0),

    fn run(stage: *Stage, script: []const gpuzi.testing.Moment) !void {
        var moments: [32]gpuzi.testing.Moment = undefined;
        // Frames need some turns to get to the screen, so each thing has a few after it.
        const quiet = 4;
        for (script, 0..) |moment, index| {
            const own = moments[index * (quiet + 1) ..][0 .. quiet + 1];
            stage.now_ns += std.time.ns_per_ms;
            @memset(own, .{ .time_ns = stage.now_ns });
            own[0].event = moment.event;
        }
        try stage.app.run(stage.ui.view(), moments[0 .. script.len * (quiet + 1)]);
        for (stage.app.shown()) |primitive| {
            stage.pictures.update(std.mem.asBytes(&primitive.bounds));
        }
    }

    /// Nothing happens but the time.
    fn rest(stage: *Stage, duration_ns: u64) !void {
        stage.now_ns += duration_ns;
        try stage.run(&.{.{ .time_ns = 0 }});
    }

    /// What Hyprland answers, and that it has finished.
    fn answer(stage: *Stage, bytes: []const u8) !void {
        try stage.run(&.{ line(view.answers, bytes), ends(view.answers) });
    }

    fn state(stage: *const Stage) *const @FieldType(Bar, "state") {
        return &stage.ui.read(stage.bar).?.state;
    }

    fn expect_asked(stage: *Stage, expected: []const u8) !void {
        const channels = stage.ui.channels();
        if (!channels.is_open(view.answers)) return error.NothingAsked;
        if (std.mem.eql(u8, channels.sent(view.answers), expected)) return;
        std.debug.print("asked {s}, not {s}\n", .{ channels.sent(view.answers), expected });
        return error.AskedWrong;
    }

    fn expect_silent(stage: *const Stage) !void {
        if (stage.ui.inner.sources.channels.is_open(view.answers)) return error.AskedForNothing;
    }

    fn letters(stage: *const Stage) u32 {
        var count: u32 = 0;
        for (stage.app.shown()) |primitive| count += @intFromBool(primitive.kind == .letter);
        return count;
    }

    /// The middle of a capsule, counting from the left.
    fn capsule(stage: *const Stage, index: u32) !gpuzi.testing.Point {
        var count: u32 = 0;
        for (stage.app.shown()) |primitive| {
            if (primitive.kind != .rectangle) continue;
            if (count == index) return .{
                .x = primitive.bounds[0] + primitive.bounds[2] / 2,
                .y = primitive.bounds[1] + primitive.bounds[3] / 2,
            };
            count += 1;
        }
        return error.CapsuleMissing;
    }
};

fn line(channel: ChannelIndex, bytes: []const u8) gpuzi.testing.Moment {
    return happens(.{ .message = .{ .channel = channel, .what = .line, .bytes = bytes } });
}

fn ends(channel: ChannelIndex) gpuzi.testing.Moment {
    return happens(.{ .message = .{ .channel = channel, .what = .closed } });
}

/// The stage says when.
fn happens(event: gpuzi.testing.Event) gpuzi.testing.Moment {
    return .{ .time_ns = 0, .event = event };
}

const three =
    \\{"id": 1, "type": "normal", "name": "1"}
++ "\n\n\n" ++
    \\[{"id": 1, "type": "normal", "name": "1"}, {"id": 2, "type": "normal", "name": "web"},
    \\ {"type": "normal", "name": "a\"b"}]
;
const second_is_active =
    \\{"id": 2, "type": "normal", "name": "web"}
++ "\n\n\n" ++
    \\[{"id": 1, "type": "normal", "name": "1"}, {"id": 2, "type": "normal", "name": "web"}]
;

fn play(gpa: std.mem.Allocator, options: gpuzi.Ui.Options) !u64 {
    const scratch = try gpa.alloc(u8, view.scratch_size);
    defer gpa.free(scratch);
    var stage: Stage = .{
        .ui = try .init(gpa, options),
        .app = undefined,
        .bar = undefined,
    };
    defer stage.ui.deinit(gpa);
    stage.app = try .init(gpa, .{ .size = size, .primitives_max = view.primitives_max });
    defer stage.app.deinit(gpa);
    stage.bar = try view.prepare(&stage.ui, .{
        .channels = stage.ui.channels(),
        .events_path = "events",
        .answers_path = "answers",
        .scratch = scratch,
    });
    try play_good_day(&stage);
    try play_bad_day(&stage);
    return stage.pictures.final();
}

/// Hyprland does as it should.
fn play_good_day(stage: *Stage) !void {
    try stage.expect_asked(hyprland.ask_workspaces);
    try stage.run(&.{happens(.{ .time_of_day = 1_797_689_100 })});
    // "Sat19Dec14:05".
    if (stage.letters() != 13) return error.WrongTime;
    try stage.answer(three);
    if (stage.state().workspaces.active != 1) return error.WrongWorkspace;
    try stage.expect_asked(hyprland.ask_title);
    try stage.answer("{\"title\": \"notes\"}");
    try stage.expect_silent();
    // "1", "web", "a"b" and "notes".
    if (stage.letters() != 13 + 1 + 3 + 3 + 5) return error.WrongText;

    const second = try stage.capsule(1);
    try stage.run(&.{
        happens(.{ .input = .{ .pointer_entered = second } }),
        happens(.{ .input = .{ .button_pressed = .left } }),
        happens(.{ .input = .{ .button_released = .left } }),
    });
    try stage.expect_asked("dispatch hl.dsp.focus({workspace=2})");
    // Hyprland tells the change before it answers.
    try stage.run(&.{line(view.events, "workspacev2>>2,web")});
    try stage.answer("ok");
    try stage.expect_asked(hyprland.ask_workspaces);
    try stage.answer(second_is_active);
    if (stage.state().workspaces.active != 2) return error.WrongWorkspace;
    try stage.expect_silent();

    const frames = stage.app.frame_count;
    try stage.run(&.{line(view.events, "activewindow>>kitty,\xff\x1b[31m a, b")});
    if (!std.mem.eql(u8, stage.state().title.slice(), "\xff [31m a, b")) return error.WrongTitle;
    if (stage.app.frame_count == frames) return error.TitleNotShown;
    try stage.expect_silent();
    const long: [4_000]u8 = @splat('W');
    try stage.run(&.{line(view.events, "activewindow>>kitty," ++ long)});
    // The capsules on both sides are still where they were.
    const end = try stage.capsule(2);
    if (end.x < size.width - 100 or end.x > size.width) return error.TitlePushedTheTime;
    for (stage.app.shown()) |primitive| {
        if (primitive.kind != .letter or primitive.bounds[0] < size.width * 3 / 4) continue;
        // Half of the bar is the most that the title gets. Only the time is here.
        if (primitive.bounds[0] < end.x - 80) return error.TitleNotCut;
    }
    try play_late_answer(stage);
}

/// The title changes while the answer about the one before is on its way.
fn play_late_answer(stage: *Stage) !void {
    try stage.run(&.{happens(.{ .message = .{ .channel = view.events, .what = .lost } })});
    try stage.answer(second_is_active);
    try stage.expect_asked(hyprland.ask_title);
    try stage.run(&.{line(view.events, "activewindow>>kitty,new")});
    try stage.answer("{\"title\": \"old\"}");
    if (!std.mem.eql(u8, stage.state().title.slice(), "new")) return error.OldTitle;
    try stage.expect_silent();
}

/// Hyprland says nonsense, says nothing, and goes away.
fn play_bad_day(stage: *Stage) !void {
    const before = stage.state().workspaces;
    const later_ns = 3 * std.time.ns_per_s;
    for ([_][]const u8{ "", ">>", "workspacev2", "\x00\xff", "activewindow>>" }) |each| {
        try stage.run(&.{line(view.events, each)});
        try stage.expect_silent();
    }
    for ([_][]const u8{ three[0..60], "unknown request", "\xff\n\n\n\xff" }) |each| {
        try stage.run(&.{line(view.events, "workspacev2>>1,1")});
        try stage.expect_asked(hyprland.ask_workspaces);
        try stage.answer(each);
        // Not at once, because it would only get the same.
        try stage.expect_silent();
        if (stage.state().workspaces.count != before.count) return error.BelievedNonsense;
        try stage.rest(later_ns);
        try stage.expect_asked(hyprland.ask_workspaces);
        try stage.answer(second_is_active);
        try stage.answer("{}");
        try stage.expect_silent();
    }
    // Nobody answers, again and again. It gives up and tries later, and never more than one.
    try stage.run(&.{happens(.{ .message = .{ .channel = view.events, .what = .lost } })});
    for (0..5) |_| {
        try stage.expect_asked(hyprland.ask_workspaces);
        try stage.rest(later_ns);
        if (stage.ui.inner.store.timers.count != 1) return error.WrongTimers;
        // It gave up after two seconds, and asks again after four.
        try stage.rest(std.time.ns_per_s);
    }
    try stage.answer(second_is_active);
    try stage.answer("{}");
    // It restarts.
    try stage.run(&.{ends(view.events)});
    if (stage.ui.inner.sources.channels.is_open(view.events)) return error.EventsStillOpen;
    try stage.rest(later_ns);
    if (!stage.ui.inner.sources.channels.is_open(view.events)) return error.EventsNotOpenedAgain;
    try stage.answer(three);
    try stage.answer("{\"title\": \"back\"}");
    try stage.expect_silent();
    if (!std.mem.eql(u8, stage.state().title.slice(), "back")) return error.WrongTitle;
    if (stage.state().workspaces.count != 3) return error.WrongWorkspace;
    if (stage.ui.inner.store.timers.count != 0) return error.TimersLeft;
    // And then nothing happens for a day.
    const frames = stage.app.frame_count;
    try stage.rest(24 * std.time.ns_per_hour);
    if (stage.app.frame_count > frames + 1) return error.DrewForNothing;
}
