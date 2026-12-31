//! Whole apps, used at random. The simulator tries each part of the framework against a model. This
//! tries all of them at once, as an app has them, because most of the errors that people found were
//! between two parts that were right alone (ADR 0144).
//!
//! What has to be true of any app after anything:
//!
//! - It goes on: nothing stops it, and `run` gives no error.
//! - Once nobody touches it, it rests: it draws no more frames.
//! - What it shows is what it would show if every view were described again.
//! - A screen reader can read all of it, and each thing has a place.
//! - Doing the same again shows the same, also in another build mode.
//!
//! whole_app [--app NAME] [--seed N] [--seeds M] [--actions N] [--digest FILE] [--ledger FILE]
//! [--room tight]

const std = @import("std");
const core = @import("core");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const files = @import("test_fonts");
const chat_view = @import("chat_view");
const gallery_view = @import("gallery_view");
const notes_view = @import("notes_view");
const mixed = @import("mixed.zig");
const tight = @import("tight.zig");
const Person = @import("person.zig").Person;
const Targets = @import("person.zig").Targets;

/// For whoever reads that it stopped.
var trying: struct {
    app: []const u8 = "",
    seed: u64 = 0,
    actions: u32 = 0,
    room: []const u8 = "",
} = .{};

pub const panic = std.debug.FullPanic(on_panic);

fn on_panic(message: []const u8, address: ?usize) noreturn {
    @branchHint(.cold);
    say_how_to_repeat();
    std.debug.defaultPanic(message, address);
}

fn say_how_to_repeat() void {
    std.debug.print("whole_app: to do it again: --app {s} --seed {d} --seeds 1 " ++
        "--actions {d}{s}\n", .{ trying.app, trying.seed, trying.actions, trying.room });
}

const Primitive = gpuzi.testing.Primitive;
const latin: gpuzi.FontFamily = .{ .name = "sans", .bytes = files.latin };

const Opened = struct {
    ui: gpuzi.Ui,
    size: gpuzi.Size,
    /// Of each window after the first one.
    other_size: gpuzi.Size = .{ .width = 320, .height = 240 },
    windows: u8 = 1,
};

const Gallery = struct {
    const name = "gallery";
    const guessed_thumb: ?gpuzi.Color = null;

    fn open(gpa: std.mem.Allocator) !Opened {
        var options = gallery_view.options;
        tight.prepare(&options);
        options.fonts = .{ .families = &.{latin} };
        var ui: gpuzi.Ui = try .init(gpa, options);
        errdefer ui.deinit(gpa);
        ui.show(try gallery_view.create_gallery(&ui, gpa));
        return .{ .ui = ui, .size = gallery_view.size };
    }
};

const Notes = struct {
    const name = "notes";
    const guessed_thumb: ?gpuzi.Color = null;

    fn open(gpa: std.mem.Allocator) !Opened {
        const room: notes_view.Room = .{ .notes_max = 8, .note_bytes_max = 4 << 10 };
        var options = notes_view.options(room);
        tight.prepare(&options);
        options.fonts = .{ .families = &.{ latin, latin, latin, latin } };
        var ui: gpuzi.Ui = try .init(gpa, options);
        errdefer ui.deinit(gpa);
        const given: []const []const u8 = &.{ "# One\nsome **bold** words", "Two\n- a\n- b", "" };
        ui.show(try notes_view.create_notes(&ui, gpa, room, given));
        return .{ .ui = ui, .size = notes_view.size };
    }
};

const Chat = struct {
    const name = "chat";
    const guessed_thumb: ?gpuzi.Color = (gpuzi.Theme{}).border;
    const words = "A message that takes more than one line in a window that is not very wide.";
    const theirs: chat_view.Message = .{ .is_mine = false, .what = .{ .words = words } };
    const mine: chat_view.Message = .{ .is_mine = true, .what = .{ .words = "short" } };
    const photo: chat_view.Message = .{ .is_mine = true, .what = .{ .photo = 1 } };
    const chart: chat_view.Message = .{ .is_mine = false, .what = .chart };

    fn open(gpa: std.mem.Allocator) !Opened {
        var options = chat_view.options(.{});
        tight.prepare(&options);
        options.fonts = .{ .families = &.{latin} };
        var ui: gpuzi.Ui = try .init(gpa, options);
        errdefer ui.deinit(gpa);
        ui.show(try chat_view.create_chat(&ui, gpa, .{}, .{
            .messages = &.{ theirs, mine, photo, theirs, mine, photo, theirs, chart },
            .before = &@as([30]chat_view.Message, @splat(theirs)),
            .chart = &.{ 0.2, 0.9, 0.4, 0.6 },
        }));
        return .{ .ui = ui, .size = chat_view.size };
    }
};

const Mixed = struct {
    const name = "mixed";
    const guessed_thumb: ?gpuzi.Color = mixed.thumb;

    fn open(gpa: std.mem.Allocator) !Opened {
        var options = mixed.options;
        tight.prepare(&options);
        options.fonts = .{ .families = &.{latin} };
        var ui: gpuzi.Ui = try .init(gpa, options);
        errdefer ui.deinit(gpa);
        try mixed.open(&ui, gpa);
        return .{
            .ui = ui,
            .size = mixed.size,
            .other_size = mixed.side_size,
            .windows = mixed.windows,
        };
    }
};

const apps = .{ Gallery, Notes, Chat, Mixed };

const Arguments = struct {
    app: []const u8 = "",
    seed: u64 = 1,
    seeds: u64 = 60,
    actions: u32 = 240,
    digest: ?[]const u8 = null,
    ledger: ?[]const u8 = null,
    /// With hardly any room instead of what the app says.
    is_tight: bool = false,
};

/// Then it looks again at what there is.
const actions_per_look = 4;
const looks_until_it_leaves = 16;
/// How many times more often it goes to what does something than to what only says something.
const usable_weight = 8;
/// More than any animation, tooltip or timer of these apps takes.
const rest_ms = 4_000;
const moments_per_action = 24;
/// With fewer than these it may be luck.
const seeds_to_reach_all = 200;
const rounds_to_judge = 100;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try read_arguments(try init.minimal.args.toSlice(arena));
    var debug: std.heap.DebugAllocator(.{}) = .init;
    const room = moments_per_action * actions_per_look + 512;
    const moments = try arena.alloc(gpuzi.testing.Moment, room);
    var hasher: std.hash.Wyhash = .init(0);
    var checks: std.ArrayList([]const u8) = .empty;
    inline for (apps) |App| {
        if (arguments.app.len == 0 or std.mem.eql(u8, arguments.app, App.name)) {
            for (arguments.seed..arguments.seed + arguments.seeds) |seed| {
                trying = .{
                    .app = App.name,
                    .seed = seed,
                    .actions = arguments.actions,
                    .room = if (arguments.is_tight) " --room tight" else "",
                };
                errdefer say_how_to_repeat();
                const digest = if (arguments.is_tight)
                    try try_tight(App, debug.allocator(), moments, seed)
                else
                    try try_seed(App, debug.allocator(), moments, seed);
                hasher.update(std.mem.asBytes(&digest));
            }
            std.debug.print("whole_app: {s} goes on after {d} seeds of {d} actions\n", .{
                App.name, arguments.seeds, arguments.actions,
            });
            const name = if (arguments.is_tight) "tight." else "whole_app.";
            try checks.append(arena, try std.mem.concat(arena, u8, &.{ name, App.name }));
        }
    }
    if (checks.items.len == 0) return error.NoSuchApp;
    if (arguments.is_tight) std.debug.print("whole_app: {d} of them were refused something, and " ++
        "{d} had enough\n", .{ refused_seeds, enough_seeds });
    if (stayed_rounds >= rounds_to_judge) try check_looked();
    const is_mixed = arguments.app.len == 0 or std.mem.eql(u8, arguments.app, Mixed.name);
    if (is_mixed and arguments.seeds >= seeds_to_reach_all) try check_reached();
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    if (arguments.digest) |path| {
        const text = try std.fmt.allocPrint(arena, "{x}\n", .{hasher.final()});
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = text });
    }
    if (arguments.ledger) |path| try ledger.write(init.io, path, checks.items);
}

/// Rounds that ended before the person left, and in how many of them they looked at a window. Keys
/// go nowhere without that.
var stayed_rounds: u32 = 0;
var looked_rounds: u32 = 0;

fn check_looked() !void {
    std.debug.print("whole_app: somebody looked at a window in {d} of {d} rounds\n", .{
        looked_rounds, stayed_rounds,
    });
    // A person looks somewhere else too, but not most of the time.
    if (2 * looked_rounds < stayed_rounds) return error.KeysGoNowhere;
}

/// A person who never opens a menu would find nothing wrong with it.
fn check_reached() !void {
    var is_all = true;
    for (std.enums.values(mixed.Reached)) |what| {
        const times = mixed.reached.get(what);
        if (times > 0) continue;
        is_all = false;
        std.debug.print("whole_app: nobody ever got to `{t}` of the mixed app\n", .{what});
    }
    if (!is_all) return error.NotEverythingWasTried;
}

fn read_arguments(words: []const []const u8) !Arguments {
    var arguments: Arguments = .{};
    if (words.len % 2 == 0) return error.WrongArguments;
    var index: usize = 1;
    while (index < words.len) : (index += 2) {
        const value = words[index + 1];
        const Name = enum {
            @"--app",
            @"--seed",
            @"--seeds",
            @"--actions",
            @"--digest",
            @"--ledger",
            @"--room",
        };
        const name = std.meta.stringToEnum(Name, words[index]) orelse return error.WrongArguments;
        switch (name) {
            .@"--app" => arguments.app = value,
            .@"--seed" => arguments.seed = try std.fmt.parseInt(u64, value, 10),
            .@"--seeds" => arguments.seeds = try std.fmt.parseInt(u64, value, 10),
            .@"--actions" => arguments.actions = try std.fmt.parseInt(u32, value, 10),
            .@"--digest" => arguments.digest = value,
            .@"--ledger" => arguments.ledger = value,
            .@"--room" => {
                if (!std.mem.eql(u8, value, "tight")) return error.WrongArguments;
                arguments.is_tight = true;
            },
        }
    }
    return arguments;
}

/// The digest of all that it showed.
fn try_seed(
    comptime App: type,
    gpa: std.mem.Allocator,
    moments: []gpuzi.testing.Moment,
    seed: u64,
) !u64 {
    const first = try use(App, gpa, moments, seed, rest_ms);
    const longer = try use(App, gpa, moments, seed, rest_ms * 2);
    if (first.digest != longer.digest) return error.ShowsSomethingElseTheSecondTime;
    if (first.frames != longer.frames) return error.NeverRests;
    return first.digest;
}

/// Of the ones with hardly any room.
var refused_seeds: u32 = 0;
var enough_seeds: u32 = 0;

fn try_tight(
    comptime App: type,
    gpa: std.mem.Allocator,
    moments: []gpuzi.testing.Moment,
    seed: u64,
) !u64 {
    var source: std.Random.DefaultPrng = .init(seed);
    const prng = source.random();
    tight.limits = null;
    var peak: tight.Peak = .{};
    var usual: core.FrameLimits = undefined;
    const roomy = try use_with(App, gpa, moments, seed, .{ .peak = &peak, .limits = &usual });
    // With the same room, and with help for its drawings (ADR 0158).
    tight.limits = usual;
    const helped = try use_with(App, gpa, moments, seed, .{});
    if (helped.digest != roomy.digest) return error.ShowsSomethingElseWithHelp;
    // The letters that are not there yet are left out, so then nothing says what has to be seen.
    const glyphs = tight.choose_glyphs(prng);
    const has_usual_glyphs = std.meta.eql(glyphs, .{});
    tight.limits = if (has_usual_glyphs or prng.boolean())
        tight.choose(prng, usual, peak)
    else
        usual;
    errdefer std.debug.print("whole_app: with {any}\n{any}\nrefused {d}, the last {any}\n", .{
        tight.limits.?, glyphs, tight.refused_count, tight.refused_last,
    });
    tight.refused_count = 0;
    const first = try use_with(App, gpa, moments, seed, .{ .glyphs = glyphs });
    const count = tight.refused_count;
    const longer = try use_with(App, gpa, moments, seed, .{
        .glyphs = glyphs,
        .rest_ms = rest_ms * 2,
    });
    if (first.digest != longer.digest) return error.ShowsSomethingElseTheSecondTime;
    if (first.frames != longer.frames) return error.NeverRests;
    (if (count > 0) &refused_seeds else &enough_seeds).* += 1;
    // The person looks for what to press in the same place as a screen reader.
    const does_the_same = first.is_read_whole and tight.limits.?.said == usual.said;
    if (count == 0 and has_usual_glyphs and does_the_same and first.digest != roomy.digest) {
        return error.ShowsSomethingElseWithoutRefusing;
    }
    return first.digest;
}

const Used = struct { digest: u64, frames: u32, is_read_whole: bool };

const Manner = struct {
    rest_ms: u32 = rest_ms,
    glyphs: @FieldType(gpuzi.testing.HeadlessApp.Options, "glyphs") = .{},
    peak: ?*tight.Peak = null,
    /// Where to say what the app asks for.
    limits: ?*core.FrameLimits = null,
};

fn use(
    comptime App: type,
    gpa: std.mem.Allocator,
    moments: []gpuzi.testing.Moment,
    seed: u64,
    rest_at_end_ms: u32,
) !Used {
    return use_with(App, gpa, moments, seed, .{ .rest_ms = rest_at_end_ms });
}

fn use_with(
    comptime App: type,
    gpa: std.mem.Allocator,
    moments: []gpuzi.testing.Moment,
    seed: u64,
    manner: Manner,
) !Used {
    var opened = try App.open(gpa);
    const ui = &opened.ui;
    defer ui.deinit(gpa);
    var app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
        .size = opened.size,
        .other_size = opened.other_size,
        .windows = opened.windows,
        .open_at_start = 0,
        .has_popups = seed % 2 == 0,
        .glyphs = manner.glyphs,
    });
    defer app.deinit(gpa);
    var source: std.Random.DefaultPrng = .init(seed);
    var hasher: std.hash.Wyhash = .init(seed);
    var now_ns: u64 = std.time.ns_per_ms;
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 }, .{ .time_ns = now_ns } });
    const rounds = trying.actions / actions_per_look;
    var is_read_whole = is_whole(ui, &app);
    for (0..rounds) |round| {
        // What it did may have opened a menu, and now that is what there is to press.
        const targets = find_targets(ui, &app);
        var person: Person = .{
            .prng = source.random(),
            .targets = &targets,
            .size = opened.size,
            .other_size = opened.other_size,
            .window_count = opened.windows,
            .now_ns = now_ns,
            .moments = moments,
        };
        const is_last = round + 1 == rounds;
        const leaves = is_last or round % looks_until_it_leaves == looks_until_it_leaves - 1;
        // Each run is of a new window, which nobody looks at yet.
        person.comes();
        person.acts(actions_per_look);
        if (is_last) person.resizes_others();
        if (leaves) person.leaves();
        person.waits(if (is_last) manner.rest_ms else 20);
        now_ns = person.now_ns;
        try app.run(ui.view(), person.moments[0..person.count]);
        stayed_rounds += @intFromBool(!leaves);
        looked_rounds += @intFromBool(!leaves and app.queue.state.focused);
        try check_reading(ui, &app);
        is_read_whole = is_read_whole and is_whole(ui, &app);
        if (manner.peak) |peak| peak.note(ui, &app);
        hasher.update(std.mem.asBytes(&digest_of(&app)));
    }
    const frames = app.frame_count;
    if (manner.limits) |limits| limits.* = ui.inner.frame_of(.main).limits;
    // An app that the person closed ended before they left, and shows what it did then.
    const was_closed = app.queue.state.focused;
    if (!was_closed) try check_painted_again(App, gpa, ui, &app, now_ns);
    try check_described_again(App, gpa, ui, &app, now_ns);
    return .{ .digest = hasher.final(), .frames = frames, .is_read_whole = is_read_whole };
}

/// Whether there was room to read all of what each window shows.
fn is_whole(ui: *gpuzi.Ui, app: *const gpuzi.testing.HeadlessApp) bool {
    for (0..app.others.len + 1) |index| {
        const window: gpuzi.WindowIndex = .of(index);
        if (!is_open(app, window)) continue;
        const reading = ui.reading(window) orelse continue;
        if (!reading.is_whole) return false;
    }
    return true;
}

/// Whether a window shows what it was before, because what it is now did not fit. Or letters or
/// pictures are missing: which ones came first is up to all that it showed before.
fn is_refused(ui: *gpuzi.Ui, app: *const gpuzi.testing.HeadlessApp) bool {
    for (0..app.others.len + 1) |index| {
        const window: gpuzi.WindowIndex = .of(index);
        if (!is_open(app, window)) continue;
        if (ui.inner.frame_of(window).refusal != null) return true;
        const now = &ui.inner.windows[index].now;
        if (now.was_letters_full or now.was_atlas_full) return true;
    }
    return false;
}

fn is_open(app: *const gpuzi.testing.HeadlessApp, window: gpuzi.WindowIndex) bool {
    if (window == .main) return true;
    const other = app.others[window.index() - 1] orelse return false;
    return other.is_open;
}

fn find_targets(ui: *gpuzi.Ui, app: *const gpuzi.testing.HeadlessApp) Targets {
    var targets: Targets = .{};
    for (0..app.others.len + 1) |index| {
        const window: gpuzi.WindowIndex = .of(index);
        if (!is_open(app, window)) continue;
        const reading = ui.reading(window) orelse continue;
        var things = reading.things();
        while (things.next()) |thing| {
            const is_used = reading.click(thing) != null or reading.access(thing).role != .label;
            const times: u32 = if (is_used) usable_weight else 1;
            for (0..times) |_| targets.add(window, reading.bounds(thing));
        }
    }
    return targets;
}

/// What a window shows is read whole, in valid text and with numbers that are numbers.
fn check_reading(ui: *gpuzi.Ui, app: *const gpuzi.testing.HeadlessApp) !void {
    for (0..app.others.len + 1) |index| {
        const window: gpuzi.WindowIndex = .of(index);
        if (!is_open(app, window)) continue;
        const reading = ui.reading(window) orelse continue;
        var things = reading.things();
        var focused: u32 = 0;
        while (things.next()) |thing| {
            const box = reading.bounds(thing);
            for ([_]f32{ box.x, box.y, box.width, box.height }) |side| {
                if (!std.math.isFinite(side)) return error.PlaceIsNoNumber;
            }
            var room: [1024]u8 = undefined;
            const name = reading.name(thing, &room);
            if (!std.unicode.utf8ValidateSlice(name)) return error.NameIsNoText;
            focused += @intFromBool(reading.access(thing).states.has_focus);
            if (is_clicked(ui, window, reading, thing) and !reading.is_seen(thing.node)) {
                return error.ClickedAndNotSeen;
            }
        }
        if (focused > 1) return error.FocusIsInTwoPlaces;
        try check_writing(ui.inner.frame_of(window));
    }
}

/// Where somebody writes is kept from one turn of the loop to the next.
fn check_writing(frame: *core.Frame) !void {
    const place = frame.writing_place();
    frame.writes_at = null;
    if (!std.meta.eql(place, frame.writing_place())) return error.WritesElsewhere;
}

/// Whether the user can click in the middle of it, also in a popup that is out of the window.
fn is_clicked(
    ui: *gpuzi.Ui,
    window: gpuzi.WindowIndex,
    reading: gpuzi.Reading,
    thing: core.Thing,
) bool {
    const frame = ui.inner.frame_of(window);
    const box = reading.bounds(thing);
    const x = box.x + box.width / 2;
    const y = box.y + box.height / 2;
    const area = frame.area_at(x, y) orelse return false;
    if (area.answers != thing.node) return false;
    if (ui.inner.windows[window.index()].now.popup_count == 0) {
        return x >= 0 and y >= 0 and x < frame.window.width and y < frame.window.height;
    }
    const index = reading.float_of(thing) orelse return false;
    const popup = frame.floats_in_scene()[index].box;
    return x >= popup.x and x < popup.x + popup.width and
        y >= popup.y and y < popup.y + popup.height;
}

/// Of what each window that is open shows.
fn digest_of(app: *const gpuzi.testing.HeadlessApp) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    for (0..app.others.len + 1) |index| {
        const window: gpuzi.WindowIndex = .of(index);
        if (!is_open(app, window)) continue;
        hasher.update(&.{@intCast(index)});
        hasher.update(std.mem.sliceAsBytes(app.shown_in(window)));
    }
    return hasher.final();
}

/// What each window that is open shows, kept to compare it with what it shows later.
const Pictures = struct {
    windows: [windows_max]?[]const Primitive = @splat(null),

    /// The main one, and the others that a `HeadlessApp` has room for.
    const others = @FieldType(gpuzi.testing.HeadlessApp, "others");
    const windows_max = @typeInfo(others).array.len + 1;

    fn take(gpa: std.mem.Allocator, app: *const gpuzi.testing.HeadlessApp) !Pictures {
        var pictures: Pictures = .{};
        errdefer pictures.deinit(gpa);
        for (&pictures.windows, 0..) |*picture, index| {
            const window: gpuzi.WindowIndex = .of(index);
            if (is_open(app, window)) picture.* = try gpa.dupe(Primitive, app.shown_in(window));
        }
        return pictures;
    }

    fn deinit(pictures: *Pictures, gpa: std.mem.Allocator) void {
        for (pictures.windows) |some| if (some) |picture| gpa.free(picture);
    }
};

/// The first frame of a run is painted whole, whatever the screen has. So it says whether what was
/// left there, by frames that found nothing to paint, is what there is to show (ADR 0150).
fn check_painted_again(
    comptime App: type,
    gpa: std.mem.Allocator,
    ui: *gpuzi.Ui,
    app: *gpuzi.testing.HeadlessApp,
    now_ns: u64,
) !void {
    var before: Pictures = try .take(gpa, app);
    defer before.deinit(gpa);
    const was_refused = is_refused(ui, app);
    var soon: [3]gpuzi.testing.Moment = undefined;
    for (&soon, 1..) |*moment, index| moment.* = .{ .time_ns = now_ns + index };
    try app.run(ui.view(), &soon);
    if (was_refused or is_refused(ui, app)) return;
    var after: Pictures = try .take(gpa, app);
    defer after.deinit(gpa);
    for (before.windows, after.windows, 0..) |old, new, index| {
        // The end of a run closes the others.
        if (old == null or new == null) continue;
        compare(App.guessed_thumb, old.?, new.?, index) catch
            return error.LooksDifferentPaintedAgain;
    }
}

/// The views that nobody marked as changed are described too, and nothing may look different.
fn check_described_again(
    comptime App: type,
    gpa: std.mem.Allocator,
    ui: *gpuzi.Ui,
    app: *gpuzi.testing.HeadlessApp,
    now_ns: u64,
) !void {
    const step = 20 * std.time.ns_per_ms;
    var quiet: [20]gpuzi.testing.Moment = undefined;
    for (&quiet, 1..) |*moment, index| moment.* = .{ .time_ns = now_ns + index * step };
    try app.run(ui.view(), &quiet);
    var before: Pictures = try .take(gpa, app);
    defer before.deinit(gpa);
    ui.inner.store.start_again();
    const was_refused = is_refused(ui, app);
    for (&quiet) |*moment| moment.time_ns += quiet.len * step;
    try app.run(ui.view(), &quiet);
    // To describe all at once takes more than what changed, and what was refused is not shown.
    if (was_refused or is_refused(ui, app)) return;
    var after: Pictures = try .take(gpa, app);
    defer after.deinit(gpa);
    for (before.windows, after.windows, 0..) |old, new, index| {
        if ((old == null) != (new == null)) return error.WindowsDifferDescribedAgain;
        if (old != null) try compare(App.guessed_thumb, old.?, new.?, index);
    }
}

/// The bar of a list that measures its rows is as long as the rows that it saw say, and described
/// again it sees more of them (ADR 0059). Nothing else may be another.
fn compare(
    guessed_thumb: ?gpuzi.Color,
    before: []const Primitive,
    after: []const Primitive,
    window: usize,
) !void {
    const count = @min(before.len, after.len);
    for (before[0..count], after[0..count], 0..) |old, new, index| {
        if (std.meta.eql(old, new)) continue;
        if (guessed_thumb) |color| {
            const are_bars = old.kind == .rectangle and new.kind == .rectangle and
                std.meta.eql(old.color, color) and std.meta.eql(new.color, color);
            if (are_bars and old.bounds[0] == new.bounds[0]) continue;
        }
        std.debug.print("whole_app: in window {d}, what is painted at place {d}:\n", .{
            window, index,
        });
        std.debug.print("  {any}\n  {any}\n", .{ old, new });
        return error.LooksDifferentDescribedAgain;
    }
    if (before.len == after.len) return;
    std.debug.print("whole_app: window {d} paints {d} things, and {d} described again\n", .{
        window, before.len, after.len,
    });
    return error.LooksDifferentDescribedAgain;
}
