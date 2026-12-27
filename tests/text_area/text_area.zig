//! Checks the text area (U7) at random against a model: what is written, where the caret and the
//! selection are, the column that up and down keep, what undoing brings back, and that the row of
//! the caret is always seen. A person writes, moves, presses, drags, copies, cuts, pastes and
//! undoes, and the app puts another text, marks what is selected or goes back to what it saved.
//! Letters are 5 wide and 10 tall, and the area shows three rows of ten.
//!
//! text_area [--ledger FILE] [--seed N] [--seeds M]

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const ledger = @import("ledger");
const platform = @import("platform");
const runtime = @import("runtime");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Each system has its own keys for these.
const is_mac = @import("builtin").os.tag.isDarwin();
const redo = if (is_mac) "super+shift+z" else "ctrl+y";

const model_zig = @import("model.zig");
const Model = model_zig.Model;
const Presses = model_zig.Presses;
const bytes_max = model_zig.bytes_max;
const columns = model_zig.columns;
const letter_width = model_zig.letter_width;
const row_height = model_zig.row_height;
const rows_seen = model_zig.rows_seen;

pub const actions_per_seed = 300;

const Page = struct {
    const Context = core.Context(Page);

    state: struct { area: core.Entity(elements.TextArea) },

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = page.state.area.view() });
        builder.close();
    }
};

/// What a person does, with the keys of `area_shortcuts` and `shortcuts`.
pub const Action = enum {
    letter_a,
    letter_b,
    space,
    enter,
    backspace,
    delete,
    left,
    right,
    select_left,
    select_right,
    home,
    end,
    select_home,
    select_end,
    up,
    down,
    select_up,
    select_down,
    text_start,
    text_end,
    select_all,

    fn stroke(action: Action) []const u8 {
        return switch (action) {
            .letter_a, .letter_b, .space => unreachable,
            .enter => "enter",
            .backspace => "backspace",
            .delete => "delete",
            .left => "left",
            .right => "right",
            .select_left => "shift+left",
            .select_right => "shift+right",
            .home => "home",
            .end => "end",
            .select_home => "shift+home",
            .select_end => "shift+end",
            .up => "up",
            .down => "down",
            .select_up => "shift+up",
            .select_down => "shift+down",
            .text_start => if (is_mac) "super+up" else "ctrl+home",
            .text_end => if (is_mac) "super+down" else "ctrl+end",
            .select_all => "primary+a",
        };
    }

    /// Writing is more likely, so that the text grows to many rows.
    fn random(prng: std.Random) Action {
        const roll = prng.uintLessThan(u32, 38);
        return switch (roll) {
            0...7 => .letter_a,
            8...10 => .letter_b,
            11...14 => .space,
            15...16 => .enter,
            17...18 => .backspace,
            19 => .delete,
            20...34 => @fromBackingInt(@intCast(@backingInt(Action.left) + (roll - 20))),
            35 => .text_start,
            36 => .text_end,
            else => .select_all,
        };
    }
};

const Case = struct {
    ui: runtime.Ui,
    app: runtime.HeadlessApp,
    area: core.Entity(elements.TextArea),
    letters: core.PlainText = .{},
    /// What the app keeps to go back to it.
    saved: [32 + bytes_max]u8 = undefined,
    saved_size: u32 = 0,

    fn init(case: *Case, allocator: std.mem.Allocator) !void {
        case.* = .{ .ui = undefined, .app = undefined, .area = undefined };
        case.ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(elements.TextArea, 1) },
            .limits = .{ .nodes = 8, .text_size = 1024, .glyphs = 1024, .keys = 4, .scrolls = 2 },
        });
        case.ui.inner.frame_of(.main).text_maker = case.letters.maker();
        const made: elements.TextArea = try .init(allocator, .{
            .bytes_max = bytes_max,
            .text = .{ .size = 10, .line_height = 1 },
            .box = .{ .style = .{
                .width = .{ .points = columns * letter_width },
                .height = .{ .points = rows_seen * row_height },
            } },
        });
        case.area = try case.ui.create(elements.TextArea, made);
        const page = try case.ui.create(Page, .{ .state = .{ .area = case.area } });
        case.ui.show(page);
        case.ui.ask_focus(case.area, elements.TextArea.key);
        case.app = try .init(allocator, .{ .size = .{ .width = 100, .height = 60 } });
        // What is pressed is what was painted before.
        try case.does(&.{});
    }

    /// Several actions in one turn, some at the same moment, and frames in between or not.
    fn run(case: *Case, actions: []const Action, prng: std.Random) !void {
        var script: [64]platform.Moment = undefined;
        var count: u32 = 0;
        var time_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        script[count] = .{ .time_ns = time_ns, .event = .{ .input = .focus_gained } };
        count += 1;
        for (actions) |action| {
            // Or in the same turn as the one before, with no frame in between.
            if (prng.boolean()) {
                time_ns += std.time.ns_per_ms;
            } else if (count > 1) script[count - 1].and_next = true;
            const pressed = press(action);
            const released: platform.Input = .{ .key_released = pressed.key_pressed.key };
            script[count] = .{
                .time_ns = time_ns,
                .event = .{ .input = pressed },
                .and_next = true,
            };
            script[count + 1] = .{ .time_ns = time_ns, .event = .{ .input = released } };
            count += 2;
        }
        // Moments without an event bring the frames that show the last of it.
        for (0..3) |_| {
            time_ns += std.time.ns_per_ms;
            script[count] = .{ .time_ns = time_ns };
            count += 1;
        }
        try case.app.run(case.ui.view(), script[0..count]);
    }

    fn press(action: Action) platform.Input {
        const letter: ?[]const u8 = switch (action) {
            .letter_a => "a",
            .letter_b => "b",
            .space => " ",
            else => null,
        };
        if (letter) |written| return .{ .key_pressed = .{
            .key = @fromBackingInt(30),
            .text = platform.KeyText.of(written).?,
        } };
        return key(action.stroke());
    }

    fn key(name: []const u8) platform.Input {
        return .{ .key_pressed = .{
            .key = @fromBackingInt(31),
            .stroke = stdx.Stroke.parse(name) catch unreachable,
        } };
    }

    /// One thing after another, each with the frames that show it.
    fn does(case: *Case, inputs: []const platform.Input) !void {
        var script: [64]platform.Moment = undefined;
        var count: u32 = 0;
        var time_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        script[count] = .{ .time_ns = time_ns, .event = .{ .input = .focus_gained } };
        count += 1;
        for (inputs) |input| {
            time_ns += std.time.ns_per_ms;
            script[count] = .{ .time_ns = time_ns, .event = .{ .input = input } };
            count += 1;
            for (0..3) |_| {
                time_ns += std.time.ns_per_ms;
                script[count] = .{ .time_ns = time_ns };
                count += 1;
            }
        }
        try case.app.run(case.ui.view(), script[0..count]);
    }

    fn strikes(case: *Case, name: []const u8) !void {
        try case.does(&.{ key(name), .{ .key_released = @fromBackingInt(31) } });
    }

    fn editor(case: *const Case) *const elements.Editor {
        return &case.ui.read(case.area).?.data.editor;
    }

    fn scrolled(case: *Case) f64 {
        const id: core.ElementId = .{ .view = case.area.handle, .key = elements.TextArea.box_key };
        return case.ui.inner.frame_of(.main).tree.scrolls.find(id).?.down.offset;
    }
};

/// What it does at once, before it is compared with the model.
const Turn = union(enum) {
    keys: struct { all: [8]Action, count: u32 },
    pointer: Gesture,
    undo,
    redo,
    copy: Around,
    cut,
    paste,
    /// Another program copied this.
    other_copies: []const u8,
    app_sets: []const u8,
    app_marks: []const u8,
    app_goes_back: struct { is_saved_now: bool, around: Around },

    /// Up or down before it and after it, to see whether the column of before is kept or forgotten.
    const Around = struct {
        first: Action,
        then: Action,

        fn random(prng: std.Random) Around {
            return .{
                .first = if (prng.boolean()) .up else .down,
                .then = if (prng.boolean()) .up else .down,
            };
        }
    };

    const Gesture = struct {
        presses: Presses,
        extends: bool,
        from: platform.Point,
        to: [2]platform.Point,
        drags: u32,
    };

    fn random(prng: std.Random) Turn {
        return switch (prng.uintLessThan(u32, 42)) {
            0...17 => {
                var turn: Turn = .{ .keys = .{ .all = undefined, .count = undefined } };
                turn.keys.count = 1 + prng.uintLessThan(u32, turn.keys.all.len);
                for (&turn.keys.all) |*action| action.* = Action.random(prng);
                return turn;
            },
            18...25 => .{ .pointer = .{
                .presses = prng.enumValue(Presses),
                .extends = prng.uintLessThan(u32, 4) == 0,
                .from = place(prng),
                .to = .{ place(prng), place(prng) },
                .drags = prng.uintAtMost(u32, 2),
            } },
            26...29 => .undo,
            30...31 => .redo,
            32 => .{ .copy = .random(prng) },
            33 => .cut,
            34...35 => .paste,
            36 => .{ .other_copies = pick(prng, &.{ "a", "ab b", "b\na", " ", "\n\n" }) },
            37 => .{ .app_sets = pick(prng, &.{ "", "a b", "ab\nab", "aaaaaaaaaaaa b a\n" }) },
            38...39 => .{ .app_marks = pick(prng, &.{ "a", "ab", "\n" }) },
            else => .{ .app_goes_back = .{
                .is_saved_now = prng.boolean(),
                .around = .random(prng),
            } },
        };
    }

    fn pick(prng: std.Random, all: []const []const u8) []const u8 {
        return all[prng.uintLessThan(usize, all.len)];
    }

    /// In the middle of nothing, where rounding would choose. Further away it would scroll.
    fn place(prng: std.Random) platform.Point {
        return .{
            .x = @as(f32, @floatFromInt(prng.uintLessThan(u32, columns * letter_width))) + 0.2,
            .y = @as(f32, @floatFromInt(prng.uintLessThan(u32, rows_seen * row_height))) + 0.2,
        };
    }
};

/// Does the same in the area and in the model.
fn take(case: *Case, model: *Model, turn: Turn, prng: std.Random) !void {
    switch (turn) {
        .keys => |keys| {
            const actions = keys.all[0..keys.count];
            try case.run(actions, prng);
            for (actions) |action| model.act(action);
        },
        .pointer => |gesture| try point(case, model, gesture),
        .undo, .redo => {
            try case.strikes(if (turn == .undo) "primary+z" else redo);
            const editor = case.editor();
            const way: model_zig.Way = if (turn == .undo) .undo else .redo;
            try model.go(way, editor.bytes(), editor.cursor, editor.anchor);
        },
        .copy => |around| {
            try go(case, model, around.first);
            try case.strikes("primary+c");
            model.copy();
            try go(case, model, around.then);
        },
        .cut => {
            try case.strikes("primary+x");
            model.copy();
            if (model.selection() != null) model.act(.backspace) else model.goal = null;
        },
        .paste => {
            try case.strikes("primary+v");
            model.paste();
        },
        .other_copies => |bytes| {
            try case.app.clipboard().write(.clipboard, bytes);
            model.keep(bytes);
        },
        .app_sets => |bytes| {
            {
                var lease = case.ui.lease(case.area).?;
                defer lease.release();
                try lease.value.set_text(&lease.context, bytes);
            }
            try case.does(&.{});
            model.set(bytes);
        },
        .app_marks => |mark| {
            const is_done = is_done: {
                var lease = case.ui.lease(case.area).?;
                defer lease.release();
                lease.value.surround(&lease.context, mark) catch break :is_done false;
                break :is_done true;
            };
            try case.does(&.{});
            const should_be = if (model.surround(mark)) true else |_| false;
            if (is_done != should_be) return error.MarkDiffers;
        },
        .app_goes_back => |back| try go_back(case, model, back.is_saved_now, back.around),
    }
}

/// The app keeps what the area has, or not, and puts back what it kept last.
fn go_back(case: *Case, model: *Model, is_saved_now: bool, around: Turn.Around) !void {
    if (is_saved_now or model.saved == null) {
        const area = case.ui.read(case.area).?;
        const size = area.snapshot(&case.saved) orelse return error.NoRoomToSave;
        case.saved_size = @intCast(size);
        model.save();
    }
    try go(case, model, around.first);
    {
        var lease = case.ui.lease(case.area).?;
        defer lease.release();
        lease.value.restore(case.saved[0..case.saved_size]);
        lease.context.notify();
    }
    model.go_back();
    try case.does(&.{});
    try go(case, model, around.then);
}

fn go(case: *Case, model: *Model, action: Action) !void {
    try case.strikes(action.stroke());
    model.act(action);
}

fn point(case: *Case, model: *Model, gesture: Turn.Gesture) !void {
    var inputs: [16]platform.Input = undefined;
    var count: u32 = 0;
    inputs[0] = .{ .pointer_entered = gesture.from };
    inputs[1] = .{ .modifiers_changed = .{ .shift = gesture.extends } };
    count = 2;
    const times = @as(u32, @backingInt(gesture.presses)) + 1;
    for (0..times) |time| {
        if (time > 0) {
            inputs[count] = .{ .button_released = .left };
            count += 1;
        }
        inputs[count] = .{ .button_pressed = .left };
        count += 1;
    }
    for (gesture.to[0..gesture.drags]) |to| {
        inputs[count] = .{ .pointer_moved = to };
        count += 1;
    }
    inputs[count] = .{ .button_released = .left };
    inputs[count + 1] = .{ .modifiers_changed = .{} };
    count += 2;
    var top: u32 = @trunc(case.scrolled());
    try case.does(inputs[0..count]);
    const from = gesture.from;
    for (0..times) |time| {
        const presses: Presses = @fromBackingInt(@intCast(time));
        model.press(from.x, from.y + @as(f32, @floatFromInt(top)), presses, gesture.extends);
        top = model.revealed(top);
    }
    for (gesture.to[0..gesture.drags]) |to| {
        model.drag(to.x, to.y + @as(f32, @floatFromInt(top)));
        top = model.revealed(top);
    }
}

const Failure = error{ TextDiffers, CaretDiffers, CaretNotSeen };

fn check(case: *Case, model: *const Model) Failure!void {
    const editor = case.editor();
    if (!std.mem.eql(u8, editor.bytes(), model.text())) return error.TextDiffers;
    if (editor.cursor != model.cursor or editor.anchor != model.anchor) return error.CaretDiffers;
    const all = model.rows();
    const top: f64 = @floatFromInt(Model.row_of(&all, model.cursor) * row_height);
    const shown = case.scrolled();
    if (top < shown or top + row_height > shown + rows_seen * row_height) {
        return error.CaretNotSeen;
    }
}

fn run_seed(allocator: std.mem.Allocator, model: *Model, seed: u64) !void {
    var case: Case = undefined;
    try case.init(allocator);
    defer case.app.deinit(allocator);
    defer case.ui.deinit(allocator);
    model.kept_size = 0;
    model.saved = null;
    model.set("");
    var source: std.Random.DefaultPrng = .init(seed);
    const prng = source.random();
    var done: u32 = 0;
    while (done < actions_per_seed - 8) {
        const turn: Turn = .random(prng);
        const before = .{ .size = model.size, .anchor = model.anchor, .cursor = model.cursor };
        const both = take(&case, model, turn, prng);
        (if (both) check(&case, model) else |failure| failure) catch |failure| {
            std.debug.print("text_area: seed {d}, after {d} actions: {s}\n", .{
                seed, done, @errorName(failure),
            });
            std.debug.print("  model \"{f}\" {d}..{d}\n", .{
                std.zig.fmtString(model.text()), model.anchor, model.cursor,
            });
            const editor = case.editor();
            std.debug.print("  area  \"{f}\" {d}..{d}, scrolled {d}\n", .{
                std.zig.fmtString(editor.bytes()), editor.anchor, editor.cursor, case.scrolled(),
            });
            std.debug.print("  it was of {d} bytes, {d}..{d}, and then {any}\n", .{
                before.size, before.anchor, before.cursor, turn,
            });
            return failure;
        };
        done += if (turn == .keys) turn.keys.count else 1;
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    var seed: u64 = 1;
    var seeds: u64 = 200;
    var index: usize = 1;
    while (index < words.len) : (index += 2) {
        if (index + 1 >= words.len) return error.WrongArguments;
        const word = words[index];
        const value = words[index + 1];
        if (std.mem.eql(u8, word, "--ledger")) {
            ledger_path = value;
        } else if (std.mem.eql(u8, word, "--seed")) {
            seed = try std.fmt.parseInt(u64, value, 10);
        } else if (std.mem.eql(u8, word, "--seeds")) {
            seeds = try std.fmt.parseInt(u64, value, 10);
        } else return error.WrongArguments;
    }
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer assert(gpa.deinit() == .ok);
    const model = try arena.create(Model);
    model.* = .{};
    for (seed..seed + seeds) |each| try run_seed(gpa.allocator(), model, each);
    std.debug.print("text_area: {d} seeds of {d} actions agree with the model\n", .{
        seeds, actions_per_seed,
    });
    if (ledger_path) |path| try ledger.write(init.io, path, &.{"text_area.random"});
}
