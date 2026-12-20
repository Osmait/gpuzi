//! How long it takes to answer to the keyboard and to the wheel, with the load of
//! docs/budgets/phase-4.md: from the event to the instances that the graphics card would draw.
//!
//! It only prints. What it says about one computer goes to the budget by hand.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const runtime = @import("runtime");
const search_zig = @import("search");

const samples_count = 1_000;
const rows_count = 100_000;
const window: platform.Size = .{ .width = 1_280, .height = 1_080 };

/// A window without the loop and without the checks that only tests make.
const Desk = struct {
    ui: *runtime.Ui,
    app: runtime.HeadlessApp,
    state: platform.InputState = .{},
    time_ns: u64 = 0,
    samples: [samples_count]u64 = undefined,

    fn init(gpa: std.mem.Allocator, ui: *runtime.Ui) !Desk {
        var desk: Desk = .{ .ui = ui, .app = try .init(gpa, .{ .size = window }) };
        _ = try desk.show();
        _ = try desk.show();
        return desk;
    }

    /// The time from the event to having what to draw, in a window that rests before and after.
    fn measure(desk: *Desk, input: platform.Input) !u64 {
        const view = desk.ui.view();
        const accepted = desk.state.accept(input).?;
        desk.state.apply(accepted);
        desk.time_ns += std.time.ns_per_s;
        const begin_ns = platform.now_ns();
        _ = view.input.?(view.context, .{
            .time_ns = desk.time_ns,
            .input = accepted,
            .state = &desk.state,
        });
        const input_ns = platform.now_ns() - begin_ns;
        const draw_ns = try desk.show();
        // What was left for a second frame.
        if (desk.ui.frame.has_changed) _ = try desk.show();
        return input_ns + draw_ns;
    }

    fn show(desk: *Desk) !u64 {
        const target = &desk.app.target;
        target.resize(.{ .width = window.width, .height = window.height });
        const started = try target.start() orelse return error.NotReady;
        const view = desk.ui.view();
        const begin_ns = platform.now_ns();
        desk.app.content.clear();
        _ = try view.draw(view.context, .{
            .time_ns = 0,
            .geometry = desk.app.geometry,
            .glyphs = &target.glyphs,
        }, &desk.app.content);
        const time_ns = platform.now_ns() - begin_ns;
        if (!try target.finish(started, .transparent, desk.app.content.items())) {
            return error.FrameLost;
        }
        _ = view.outcome.?(view.context, .taken);
        target.taken();
        return time_ns;
    }

    fn letter(desk: *Desk, text: []const u8) !u64 {
        const key: platform.Key = @fromBackingInt(30);
        const time_ns = try desk.measure(.{ .key_pressed = .{
            .key = key,
            .text = platform.KeyText.of(text).?,
        } });
        _ = try desk.measure(.{ .key_released = key });
        return time_ns;
    }

    fn stroke(desk: *Desk, comptime name: []const u8) !u64 {
        const key: platform.Key = @fromBackingInt(31);
        const time_ns = try desk.measure(.{ .key_pressed = .{
            .key = key,
            .stroke = core.stroke(name),
        } });
        _ = try desk.measure(.{ .key_released = key });
        return time_ns;
    }

    fn report(desk: *Desk, name: []const u8) void {
        std.mem.sort(u64, &desk.samples, {}, std.sort.asc(u64));
        std.debug.print("{s}: p50 {d:.4} p99 {d:.4} max {d:.4} ms\n", .{
            name,
            in_ms(desk.samples[samples_count / 2]),
            in_ms(desk.samples[samples_count * 99 / 100]),
            in_ms(desk.samples[samples_count - 1]),
        });
    }
};

fn in_ms(time_ns: u64) f64 {
    return @as(f64, @floatFromInt(time_ns)) / std.time.ns_per_ms;
}

const fonts: runtime.FontOptions = .{
    .families = &.{.{ .name = "sans", .bytes = files.latin }},
};

fn measure_field(gpa: std.mem.Allocator, name: []const u8, length: u32) !void {
    const Field = elements.TextField;
    var ui: runtime.Ui = try .init(gpa, .{ .entities = &.{.of(Field, 1)}, .fonts = fonts });
    defer ui.deinit(gpa);
    const field = try ui.store.create(Field, try .init(gpa, .{ .bytes_max = 16 << 10 }));
    ui.show(field);
    ui.store.ask_focus(field, Field.key);
    var desk: Desk = try .init(gpa, &ui);
    defer desk.app.deinit(gpa);
    _ = try desk.measure(.focus_gained);
    const words = "the quick brown fox jumps over ";
    for (0..length) |index| _ = try desk.letter(words[index % words.len ..][0..1]);
    for (&desk.samples, 0..) |*sample, index| {
        // Adds one and takes it away, so that all of them are as long.
        sample.* = if (index % 2 == 0) try desk.letter("x") else try desk.stroke("backspace");
    }
    desk.report(name);
}

fn measure_search(gpa: std.mem.Allocator) !void {
    const tool = try gpa.create(search_zig.Tool);
    defer gpa.destroy(tool);
    try tool.init(gpa, fonts);
    defer tool.deinit(gpa);
    var desk: Desk = try .init(gpa, &tool.ui);
    defer desk.app.deinit(gpa);
    _ = try desk.measure(.focus_gained);
    const letters = "share reports";
    for (&desk.samples, 0..) |*sample, index| {
        const place = index % (letters.len + 1);
        if (place < letters.len) {
            sample.* = try desk.letter(letters[place..][0..1]);
        } else {
            sample.* = try desk.stroke("escape");
        }
    }
    desk.report("a key in the search tool, with 3,000 records");
    for (&desk.samples) |*sample| sample.* = try desk.stroke("down");
    desk.report("one row down in it");
}

const List = struct {
    state: struct {} = .{},

    pub fn describe(_: *const List, _: *const core.Context(List), builder: *core.Builder) !void {
        const rows = try builder.open_rows(.{ .key = 1 }, .{
            .count = rows_count,
            .row_height = 24,
        });
        var buffer: [64]u8 = undefined;
        for (rows.first..rows.end) |row| {
            const text = std.fmt.bufPrint(&buffer, "Row number {d} of a long list", .{row}) catch
                unreachable;
            try builder.leaf(.{
                .key = row + 1,
                .style = .{ .height = .{ .points = 24 } },
                .text = .{ .bytes = text },
            });
        }
        builder.close();
    }
};

fn measure_scroll(gpa: std.mem.Allocator) !void {
    var ui: runtime.Ui = try .init(gpa, .{ .entities = &.{.of(List, 1)}, .fonts = fonts });
    defer ui.deinit(gpa);
    ui.show(try ui.store.create(List, .{}));
    var desk: Desk = try .init(gpa, &ui);
    defer desk.app.deinit(gpa);
    _ = try desk.measure(.{ .pointer_entered = .{ .x = 100, .y = 100 } });
    for (&desk.samples) |*sample| {
        sample.* = try desk.measure(.{ .scrolled = .{ .x = 0, .y = 45 } });
    }
    desk.report("one step of the wheel in a list of 100,000 rows");
    for (&desk.samples) |*sample| {
        sample.* = try desk.measure(.{ .scrolled = .{ .x = 0, .y = 2_000 } });
    }
    desk.report("a jump to rows that were never seen");
}

/// An hour in which the mouse moves in a third of the frames, as docs/budgets/phase-5.md says.
fn measure_recording(gpa: std.mem.Allocator) !void {
    const moves_count = 72_000;
    const frame_ns = std.time.ns_per_s / 60;
    var recording: runtime.Recording = try .init(gpa, 16 << 20);
    defer recording.deinit(gpa);
    recording.start(.{ .size = window, .scale_120 = 120 });
    const begin_ns = platform.now_ns();
    for (0..moves_count) |index| {
        recording.add(.{
            .time_ns = index * 3 * frame_ns,
            .event = .{ .input = .{ .pointer_moved = .{
                .x = @floatFromInt(index % 1_280),
                .y = 40,
            } } },
        }, false);
        recording.end_turn(.shown);
    }
    const time_ns = platform.now_ns() - begin_ns;
    if (recording.is_cut) return error.RecordingTooSmall;
    std.debug.print("an hour of the mouse in a recording: {d} B, {d} B and {d} ns per move\n", .{
        recording.size,
        recording.size / moves_count,
        time_ns / moves_count,
    });
}

pub fn main(init: std.process.Init) !void {
    try measure_field(init.gpa, "a letter in a field with 60", 60);
    try measure_field(init.gpa, "a letter in a field with 10,000", 10_000);
    try measure_search(init.gpa);
    try measure_scroll(init.gpa);
    try measure_recording(init.gpa);
}
