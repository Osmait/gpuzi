//! Checks the text area (U7) with random keys against a model: what is written, where the caret
//! and the selection are, the column that up and down keep, and that the row of the caret is
//! always seen. Letters are 5 wide and 10 tall, and the area shows three rows of ten.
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

const columns = 10;
const rows_seen = 3;
const letter_width = 5;
const row_height = 10;
const bytes_max = 96;
const actions_per_seed = 300;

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
const Action = enum {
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
    undo_redo,

    fn stroke(action: Action) []const u8 {
        return switch (action) {
            .letter_a, .letter_b, .space, .undo_redo => unreachable,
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
        const roll = prng.uintLessThan(u32, 40);
        return switch (roll) {
            0...7 => .letter_a,
            8...10 => .letter_b,
            11...14 => .space,
            15...16 => .enter,
            17...18 => .backspace,
            19 => .delete,
            20...35 => @fromBackingInt(@intCast(@backingInt(Action.left) + (roll - 20))),
            36 => .text_start,
            37 => .text_end,
            38 => .select_all,
            else => .undo_redo,
        };
    }
};

/// The rules of `text.Lines` and of the caret, for these letters only.
const Model = struct {
    bytes: [bytes_max]u8 = undefined,
    size: u32 = 0,
    cursor: u32 = 0,
    anchor: u32 = 0,
    /// The column that up and down keep until anything else is pressed.
    goal: ?struct { column: f32, offset: u32, text: u64 } = null,

    const Row = struct { start: u32, end: u32, has_break: bool };
    const Rows = struct { items: [bytes_max + 1]Row = undefined, count: u32 = 0, real: u32 = 0 };

    fn text(model: *const Model) []const u8 {
        return model.bytes[0..model.size];
    }

    fn hash(model: *const Model) u64 {
        return std.hash.Wyhash.hash(0, model.text());
    }

    /// Words go to the next row when they do not fit, and a word longer than a row is broken.
    /// After a line break at the end there is an empty row, and an empty text has one too.
    fn rows(model: *const Model) Rows {
        var result: Rows = .{};
        const bytes = model.text();
        var start: u32 = 0;
        while (start < bytes.len) {
            var width: u32 = 0;
            var ended: ?u32 = null;
            var index = start;
            const row: Row = while (true) {
                if (index == bytes.len) break .{ .start = start, .end = index, .has_break = false };
                const byte = bytes[index];
                width += 1;
                index += 1;
                if (byte != ' ' and byte != '\n' and width > columns) {
                    const end = ended orelse index - 1;
                    break .{ .start = start, .end = end, .has_break = false };
                }
                if (byte == '\n') break .{ .start = start, .end = index, .has_break = true };
                if (byte == ' ') ended = index;
            };
            result.items[result.count] = row;
            result.count += 1;
            start = row.end;
        }
        result.real = result.count;
        const is_open = bytes.len == 0 or bytes[bytes.len - 1] == '\n';
        if (is_open) {
            const size = model.size;
            result.items[result.count] = .{ .start = size, .end = size, .has_break = false };
            result.count += 1;
        }
        return result;
    }

    fn row_of(all: *const Rows, offset: u32) u32 {
        var found: u32 = 0;
        for (all.items[0..all.count], 0..) |row, index| {
            if (row.start <= offset) found = @intCast(index);
        }
        return found;
    }

    /// As `Texts.offset_at` inside one row, with `column` in letters from its left.
    fn offset_in(model: *const Model, all: *const Rows, index: u32, column: f32) u32 {
        const row = all.items[index];
        const count = row.end - row.start;
        if (count == 0) return row.start;
        const x = column * letter_width;
        var letter: u32 = count - 1;
        for (0..count) |each| {
            if (x < @as(f32, @floatFromInt((each + 1) * letter_width))) {
                letter = @intCast(each);
                break;
            }
        }
        const middle = (@as(f32, @floatFromInt(letter)) + 0.5) * letter_width;
        var found = row.start + letter + @intFromBool(x > middle);
        const is_next = row.has_break or row.end < model.size;
        if (found == row.end and is_next) found -= 1;
        return found;
    }

    fn move_rows(model: *Model, step: i32, extends: bool) void {
        const all = model.rows();
        const from = row_of(&all, model.cursor);
        var column: f32 = @floatFromInt(model.cursor - all.items[from].start);
        if (model.goal) |goal| {
            if (goal.offset == model.cursor and goal.text == model.hash()) column = goal.column;
        }
        const target = @as(i64, from) + step;
        const offset = if (target < 0)
            0
        else if (target >= all.real)
            model.size
        else
            model.offset_in(&all, @intCast(target), column);
        model.goal = .{ .column = column, .offset = offset, .text = model.hash() };
        model.put(offset, extends);
    }

    fn put(model: *Model, offset: u32, extends: bool) void {
        model.cursor = offset;
        if (!extends) model.anchor = offset;
    }

    fn selection(model: *const Model) ?[2]u32 {
        if (model.cursor == model.anchor) return null;
        return .{ @min(model.cursor, model.anchor), @max(model.cursor, model.anchor) };
    }

    fn replace(model: *Model, start: u32, end: u32, given: []const u8) void {
        if (model.size - (end - start) + given.len > bytes_max) return;
        const tail_size = model.size - end;
        const new_end: u32 = @intCast(start + given.len);
        // The rest moves to either side, over itself.
        const tail = model.bytes[end..model.size];
        const moved = model.bytes[new_end..][0..tail_size];
        if (new_end > end) {
            std.mem.copyBackwards(u8, moved, tail);
        } else {
            std.mem.copyForwards(u8, moved, tail);
        }
        @memcpy(model.bytes[start..new_end], given);
        model.size = new_end + tail_size;
        model.put(new_end, false);
    }

    fn write(model: *Model, given: []const u8) void {
        const range = model.selection() orelse .{ model.cursor, model.cursor };
        model.replace(range[0], range[1], given);
    }

    fn delete(model: *Model, forward: bool) void {
        if (model.selection()) |range| return model.replace(range[0], range[1], "");
        const at = model.cursor;
        if (forward and at < model.size) model.replace(at, at + 1, "");
        if (!forward and at > 0) model.replace(at - 1, at, "");
    }

    fn line_start(model: *const Model) u32 {
        const before = model.bytes[0..model.cursor];
        return if (std.mem.lastIndexOfScalar(u8, before, '\n')) |at| @intCast(at + 1) else 0;
    }

    fn line_end(model: *const Model) u32 {
        const at = std.mem.indexOfScalarPos(u8, model.text(), model.cursor, '\n');
        return if (at) |found| @intCast(found) else model.size;
    }

    fn side(model: *Model, forward: bool, extends: bool) void {
        if (!extends) if (model.selection()) |range| {
            return model.put(if (forward) range[1] else range[0], false);
        };
        const target = if (forward) @min(model.cursor + 1, model.size) else model.cursor -| 1;
        model.put(target, extends);
    }

    fn act(model: *Model, action: Action) void {
        switch (action) {
            .up, .down, .select_up, .select_down => {},
            else => model.goal = null,
        }
        switch (action) {
            .letter_a => model.write("a"),
            .letter_b => model.write("b"),
            .space => model.write(" "),
            .enter => model.write("\n"),
            .backspace => model.delete(false),
            .delete => model.delete(true),
            .left => model.side(false, false),
            .right => model.side(true, false),
            .select_left => model.side(false, true),
            .select_right => model.side(true, true),
            .home => model.put(model.line_start(), false),
            .end => model.put(model.line_end(), false),
            .select_home => model.put(model.line_start(), true),
            .select_end => model.put(model.line_end(), true),
            .up => model.move_rows(-1, false),
            .down => model.move_rows(1, false),
            .select_up => model.move_rows(-1, true),
            .select_down => model.move_rows(1, true),
            .text_start => model.put(0, false),
            .text_end => model.put(model.size, false),
            .select_all => {
                model.anchor = 0;
                model.cursor = model.size;
            },
            .undo_redo => unreachable,
        }
    }
};

const Case = struct {
    ui: runtime.Ui,
    app: runtime.HeadlessApp,
    area: core.Entity(elements.TextArea),
    letters: core.PlainText = .{},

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
            const strokes: []const []const u8 = switch (action) {
                .undo_redo => &.{ "primary+z", redo },
                else => &.{""},
            };
            for (strokes) |stroke| {
                const pressed = press(action, stroke);
                const released: platform.Input = .{ .key_released = pressed.key_pressed.key };
                script[count] = .{
                    .time_ns = time_ns,
                    .event = .{ .input = pressed },
                    .and_next = true,
                };
                script[count + 1] = .{ .time_ns = time_ns, .event = .{ .input = released } };
                count += 2;
            }
        }
        // Moments without an event bring the frames that show the last of it.
        for (0..3) |_| {
            time_ns += std.time.ns_per_ms;
            script[count] = .{ .time_ns = time_ns };
            count += 1;
        }
        try case.app.run(case.ui.view(), script[0..count]);
    }

    fn press(action: Action, stroke: []const u8) platform.Input {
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
        const name = if (action == .undo_redo) stroke else action.stroke();
        return .{ .key_pressed = .{
            .key = @fromBackingInt(31),
            .stroke = stdx.Stroke.parse(name) catch unreachable,
        } };
    }

    fn editor(case: *const Case) *const elements.Editor {
        return &case.ui.read(case.area).?.data.editor;
    }

    fn scrolled(case: *Case) f64 {
        const id: core.ElementId = .{ .view = case.area.handle, .key = elements.TextArea.box_key };
        return case.ui.inner.frame_of(.main).tree.scrolls.find(id).?.down.offset;
    }
};

const Failure = error{ TextDiffers, CaretDiffers, CaretNotSeen, UndoChangedText };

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

fn run_seed(allocator: std.mem.Allocator, seed: u64) !void {
    var case: Case = undefined;
    try case.init(allocator);
    defer case.app.deinit(allocator);
    defer case.ui.deinit(allocator);
    var model: Model = .{};
    var source: std.Random.DefaultPrng = .init(seed);
    const prng = source.random();
    var done: u32 = 0;
    while (done < actions_per_seed) {
        var actions: [8]Action = undefined;
        var count = 1 + prng.uintLessThan(u32, actions.len);
        for (actions[0..count], 0..) |*action, index| {
            action.* = Action.random(prng);
            // Its text is compared with the one at the end of the turn.
            if (action.* != .undo_redo) continue;
            count = @intCast(index + 1);
            break;
        }
        try case.run(actions[0..count], prng);
        for (actions[0..count]) |action| {
            if (action != .undo_redo) {
                model.act(action);
                continue;
            }
            // What is undone and done again is the same text. Where the caret is after it,
            // the editor tests say.
            const editor = case.editor();
            if (!std.mem.eql(u8, editor.bytes(), model.text())) return error.UndoChangedText;
            model.cursor = editor.cursor;
            model.anchor = editor.anchor;
            model.goal = null;
        }
        check(&case, &model) catch |failure| {
            std.debug.print("text_area: seed {d}, after {d} actions: {s}\n", .{
                seed, done + count, @errorName(failure),
            });
            std.debug.print("  model {any} {d}..{d}\n", .{
                model.text(), model.anchor, model.cursor,
            });
            const editor = case.editor();
            std.debug.print("  area  {any} {d}..{d}, scrolled {d}\n", .{
                editor.bytes(), editor.anchor, editor.cursor, case.scrolled(),
            });
            std.debug.print("  last actions {any}\n", .{actions[0..count]});
            return failure;
        };
        done += count;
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
    for (seed..seed + seeds) |each| try run_seed(gpa.allocator(), each);
    std.debug.print("text_area: {d} seeds of {d} actions agree with the model\n", .{
        seeds, actions_per_seed,
    });
    if (ledger_path) |path| try ledger.write(init.io, path, &.{"text_area.random"});
}
