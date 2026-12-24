//! Two apps, and a person who drags files and texts from one to the other (U8). This program is the
//! desktop between them: it only knows what it is given, and asks before it lets go. The names and
//! the pipes of a real one are in `tests/faults/typing.zig`.
//!
//! dragging [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const platform = @import("platform");
const Stage = @import("stage").Stage(Shelf);

/// Four paths of 40 bytes, with three in the link for each, take a little more than this.
const drop_bytes_max = 500;
const files_max = 4;
const path_size_max = 40;
const seeds = 100;
const drags_per_seed = 20;

/// Each byte of it takes three in a link.
const too_long: [path_size_max]u8 = blk: {
    var path: [path_size_max]u8 = @splat(0xff);
    path[0] = '/';
    break :blk path;
};

const Place = enum(u8) { files, words, source, nowhere };

/// From the top: a place for files, one for a text, one to drag from, and one for nothing.
const Shelf = struct {
    state: State = .{},

    const Context = gpuzi.Context(Shelf);

    const State = struct {
        gives: Gift = .{},
        /// What was let go last, and how many times something was.
        taken: Gift = .{},
        taken_count: u32 = 0,
        /// Where the last thing went.
        at: Place = .nowhere,
        files_over: bool = false,
        words_over: bool = false,
        refused_count: u32 = 0,
    };

    pub fn describe(shelf: *const Shelf, context: *const Context, builder: *gpuzi.Builder) !void {
        _ = shelf;
        try builder.open(.{ .style = .{ .direction = .column, .align_items = .start } });
        for (std.enums.values(Place)) |place| try builder.leaf(.{
            .key = @backingInt(place) + 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 25 } },
            .keys = switch (place) {
                .files => &.{
                    .on_drop = context.on(.take_files),
                    .on_drop_over = context.on_hover(.over, @backingInt(place)),
                },
                .words => &.{
                    .on_drop = context.on(.take_words),
                    .drops = .text,
                    .on_drop_over = context.on_hover(.over, @backingInt(place)),
                },
                .source => &.{ .on_drag_out = context.on(.drag_out) },
                .nowhere => &.{},
            },
        });
        builder.close();
    }

    pub fn over(shelf: *Shelf, _: *Context, hovered: gpuzi.Hovered) void {
        const place: Place = @fromBackingInt(@intCast(hovered.tag));
        if (place == .files) shelf.state.files_over = hovered.is_over;
        if (place == .words) shelf.state.words_over = hovered.is_over;
    }

    pub fn take_files(shelf: *Shelf, context: *Context) void {
        var gift: Gift = .{};
        var paths = context.told_paths();
        while (paths.next()) |path| gift.add(path);
        shelf.state.taken = gift;
        shelf.state.taken_count += 1;
        shelf.state.at = .files;
    }

    pub fn take_words(shelf: *Shelf, context: *Context) void {
        var gift: Gift = .{ .kind = .text };
        gift.add(context.told());
        shelf.state.taken = gift;
        shelf.state.taken_count += 1;
        shelf.state.at = .words;
    }

    pub fn drag_out(shelf: *Shelf, context: *Context) void {
        const gift = &shelf.state.gives;
        var paths: [files_max][]const u8 = undefined;
        for (paths[0..gift.count], 0..) |*path, index| path.* = gift.get(@intCast(index));
        const is_taken = context.start_drag(switch (gift.kind) {
            .files => .{ .files = paths[0..gift.count] },
            .text => .{ .text = gift.get(0) },
        });
        shelf.state.refused_count += @intFromBool(!is_taken);
    }
};

/// Some paths, or one text.
const Gift = struct {
    kind: gpuzi.DropKind = .files,
    bytes: [files_max][path_size_max]u8 = undefined,
    sizes: [files_max]u8 = @splat(0),
    count: u32 = 0,

    fn add(gift: *Gift, bytes: []const u8) void {
        @memcpy(gift.bytes[gift.count][0..bytes.len], bytes);
        gift.sizes[gift.count] = @intCast(bytes.len);
        gift.count += 1;
    }

    fn get(gift: *const Gift, index: u32) []const u8 {
        return gift.bytes[index][0..gift.sizes[index]];
    }

    fn random(source: std.Random) Gift {
        var gift: Gift = .{ .kind = if (source.boolean()) .files else .text };
        const count = if (gift.kind == .files) 1 + source.uintLessThan(u32, files_max) else 1;
        for (0..count) |_| {
            var bytes: [path_size_max]u8 = undefined;
            const size = 1 + source.uintLessThan(usize, path_size_max - 1);
            for (bytes[0..size]) |*byte| byte.* = switch (gift.kind) {
                // A path may have anything in it but a zero.
                .files => source.intRangeAtMost(u8, 1, 255),
                .text => source.intRangeAtMost(u8, 1, 127),
            };
            if (gift.kind == .files) bytes[0] = '/';
            gift.add(bytes[0..size]);
        }
        return gift;
    }

    fn is_same(gift: *const Gift, other: *const Gift) bool {
        if (gift.kind != other.kind or gift.count != other.count) return false;
        for (0..gift.count) |index| {
            const which: u32 = @intCast(index);
            if (!std.mem.eql(u8, gift.get(which), other.get(which))) return false;
        }
        return true;
    }
};

const App = struct {
    stage: Stage,

    fn init(gpa: std.mem.Allocator) !App {
        var ui: gpuzi.Ui = try .init(gpa, .{
            .entities = &.{.of(Shelf, 1)},
            .limits = .{ .nodes = 16, .descriptions = 16 },
            .fonts = null,
        });
        errdefer ui.deinit(gpa);
        const root = try ui.create(Shelf, .{});
        ui.show(root);
        const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
            .size = .{ .width = 100, .height = 100 },
            .drop_bytes_max = drop_bytes_max,
        });
        return .{ .stage = .{ .ui = ui, .app = app, .root = root } };
    }

    fn deinit(app: *App, gpa: std.mem.Allocator) void {
        app.stage.deinit(gpa);
    }

    fn state(app: *const App) Shelf.State {
        return app.stage.state();
    }

    fn give(app: *App, gift: Gift) void {
        var lease = app.stage.ui.lease(app.stage.root).?;
        defer lease.release();
        lease.value.state.gives = gift;
    }

    /// The button goes down on what is dragged, and the pointer moves away with it.
    fn pull(app: *App) !void {
        app.stage.app.kept.dragged = null;
        try app.stage.run(&.{});
        const at = try app.middle(.source);
        try app.stage.run(&.{
            .{ .pointer_entered = at },
            .{ .button_pressed = .left },
            .{ .pointer_moved = .{ .x = at.x + 20, .y = at.y } },
            // From here on the desktop has the pointer.
            .pointer_left,
        });
    }

    fn middle(app: *App, place: Place) !platform.Point {
        const at = try app.stage.place(app.stage.root.view(), @backingInt(place) + 1, 0.5);
        return .{ .x = at[0], .y = at[1] };
    }

    /// All that is told of one thing that is dragged, from the start of the app: it knows nothing
    /// of what was over it when it ran before.
    fn hear(app: *App, all: []const gpuzi.low.DropNews) !void {
        var moments: [2 * (route_max + 1) + 1]gpuzi.testing.Moment = undefined;
        app.stage.now_ns += std.time.ns_per_ms;
        moments[0] = .{ .time_ns = app.stage.now_ns };
        for (all, 0..) |news, index| {
            const now = app.stage.now_ns;
            moments[2 * index + 1] = .{ .time_ns = now, .event = .{ .drop = news } };
            app.stage.now_ns += std.time.ns_per_ms;
            moments[2 * index + 2] = .{ .time_ns = app.stage.now_ns };
        }
        try app.stage.app.run(app.stage.ui.view(), moments[0 .. 2 * all.len + 1]);
    }

    /// What the app would take of what is over it, as it said last.
    fn answer(app: *App) ?gpuzi.DropKind {
        var result: ?gpuzi.DropKind = null;
        for (app.stage.app.commands[0..app.stage.app.command_count]) |asked| {
            if (asked.what == .take_drop) result = asked.what.take_drop;
        }
        app.stage.app.command_count = 0;
        return result;
    }
};

const route_max = 4;

/// Over each place of `route`, and let go in the last one.
fn carry(from: *App, to: *App, route: []const Place) !void {
    try from.pull();
    const dragged = from.stage.app.kept.dragged orelse return error.NothingDragged;
    const kinds: gpuzi.low.DropKinds = switch (dragged.kind) {
        .files => .{ .files = true },
        .text => .{ .text = true },
    };
    try to.stage.run(&.{});
    var taken: ?gpuzi.DropKind = null;
    var all: [route_max + 1]gpuzi.low.DropNews = undefined;
    for (route, 0..) |place, index| {
        all[index] = .{ .over = .{ .at = try to.middle(place), .kinds = kinds } };
        _ = to.answer();
        try to.hear(all[0 .. index + 1]);
        taken = to.answer();
        try expect(taken == wanted_by(place, kinds), "the app says what it takes where it is");
        try expect(to.state().files_over == (taken == .files), "the files are seen over it");
        try expect(to.state().words_over == (taken == .text), "the text is seen over it");
    }
    const news = &all[route.len];
    const kind = taken orelse {
        news.* = .left;
        return to.hear(all[0 .. route.len + 1]);
    };
    var room: [drop_bytes_max]u8 = undefined;
    @memcpy(room[0..dragged.bytes.len], dragged.bytes);
    const whole = room[0..dragged.bytes.len];
    const bytes = if (kind == .files) platform.paths_of_list(whole) else whole;
    const at = all[route.len - 1].over.at;
    news.* = .{ .dropped = .{ .at = at, .kind = kind, .bytes = bytes } };
    try to.hear(all[0 .. route.len + 1]);
    const after = to.state();
    try expect(!after.files_over and !after.words_over, "nothing is over it any more");
}

fn wanted_by(place: Place, kinds: gpuzi.low.DropKinds) ?gpuzi.DropKind {
    if (place == .files and kinds.files) return .files;
    if (place == .words and kinds.text) return .text;
    return null;
}

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("dragging: not so: {s}\n", .{what});
    return error.CheckFailed;
}

fn there_and_back(gpa: std.mem.Allocator) !void {
    var one: App = try .init(gpa);
    defer one.deinit(gpa);
    var other: App = try .init(gpa);
    defer other.deinit(gpa);
    var files: Gift = .{};
    files.add("/home/a person/ñandú 100%.txt");
    files.add("/tmp/#1?\n");
    one.give(files);
    try carry(&one, &other, &.{ .nowhere, .words, .files });
    try expect(other.state().taken.is_same(&files), "the files arrive as they were");
    other.give(other.state().taken);
    try carry(&other, &one, &.{.files});
    try expect(one.state().taken.is_same(&files), "and they come back");
    try carry(&one, &other, &.{ .files, .nowhere });
    try expect(other.state().taken_count == 1, "where nobody takes them, nothing arrives");
    // Too much is refused whole, and what comes next works.
    var long: Gift = .{};
    for (0..files_max) |_| long.add(&too_long);
    one.give(long);
    try std.testing.expectError(error.NothingDragged, carry(&one, &other, &.{.files}));
    try expect(one.state().refused_count == 1, "the app knows that nothing is dragged");
    one.give(files);
    try carry(&one, &other, &.{.files});
    try expect(other.state().taken_count == 2, "what fits is dragged after it");
}

fn anything(gpa: std.mem.Allocator, seed: u64) !void {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var apps: [2]App = undefined;
    apps[0] = try .init(gpa);
    defer apps[0].deinit(gpa);
    apps[1] = try .init(gpa);
    defer apps[1].deinit(gpa);
    for (0..drags_per_seed) |_| {
        const gift: Gift = .random(random);
        const from = random.uintLessThan(usize, 2);
        // Also to the same app.
        const to = random.uintLessThan(usize, 2);
        var route: [4]Place = undefined;
        for (&route) |*place| place.* = random.enumValue(Place);
        const size = 1 + random.uintLessThan(usize, route.len);
        apps[from].give(gift);
        const before = apps[to].state().taken_count;
        try carry(&apps[from], &apps[to], route[0..size]);
        const after = apps[to].state();
        const wanted: Place = if (gift.kind == .files) .files else .words;
        const is_taken = route[size - 1] == wanted;
        try expect(after.taken_count == before + @intFromBool(is_taken), "it arrives once");
        if (!is_taken) continue;
        try expect(after.at == wanted, "it arrives where it was let go");
        try expect(after.taken.is_same(&gift), "what arrives is what was dragged");
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        ledger_path = words[2];
    } else if (words.len != 1) return error.WrongArguments;
    var debug: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug.allocator();
    try there_and_back(gpa);
    std.debug.print("dragging: files go from one app to another and back\n", .{});
    for (0..seeds) |seed| anything(gpa, seed) catch |failure| {
        std.debug.print("dragging: with seed {d}\n", .{seed});
        return failure;
    };
    const drags = seeds * drags_per_seed;
    std.debug.print("dragging: {d} files and texts let go anywhere\n", .{drags});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    if (ledger_path) |path| try ledger.write(init.io, path, &.{"drag_and_drop.apps"});
}
