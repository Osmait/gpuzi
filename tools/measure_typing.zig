//! How long it takes to answer to the keyboard, to the wheel and to a finger, with the load of
//! docs/budgets/phase-4.md: from the event to the instances that the graphics card would draw.
//!
//! It only prints. What it says about one computer goes to the budget by hand.

const std = @import("std");
const core = @import("core");
const desk_zig = @import("desk.zig");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const runtime = @import("runtime");
const search_zig = @import("search");

const rows_count = 100_000;
const window: platform.Size = .{ .width = 1_280, .height = 1_080 };
const Desk = desk_zig.Desk;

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
    var desk: Desk = try .init(gpa, &ui, window);
    defer desk.app.deinit(gpa);
    _ = try desk.measure(.focus_gained);
    const words = "the quick brown fox jumps over ";
    for (0..length) |index| _ = try desk.letter(words[index % words.len ..][0..1]);
    for (&desk.samples, 0..) |*sample, index| {
        // Adds one and takes it away, so that all of them are as long.
        sample.* = if (index % 2 == 0) try desk.letter("x") else try desk.stroke("backspace");
    }
    desk.report(name, desk.samples.len);
}

fn measure_search(gpa: std.mem.Allocator) !void {
    const tool = try gpa.create(search_zig.Tool);
    defer gpa.destroy(tool);
    try tool.init(gpa, fonts);
    defer tool.deinit(gpa);
    var desk: Desk = try .init(gpa, &tool.ui, window);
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
    desk.report("a key in the search tool, with 3,000 records", desk.samples.len);
    for (&desk.samples) |*sample| sample.* = try desk.stroke("down");
    desk.report("one row down in it", desk.samples.len);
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
    var desk: Desk = try .init(gpa, &ui, window);
    defer desk.app.deinit(gpa);
    _ = try desk.measure(.{ .pointer_entered = .{ .x = 100, .y = 100 } });
    for (&desk.samples) |*sample| {
        sample.* = try desk.measure(.{ .scrolled = .{ .x = 0, .y = 45 } });
    }
    desk.report("one step of the wheel in a list of 100,000 rows", desk.samples.len);
    for (&desk.samples, 0..) |*sample, index| {
        const step = index % 10;
        const low: platform.Point = .{ .x = 100, .y = 600 };
        if (step == 0) _ = try desk.measure(.{ .finger_pressed = low });
        const at = low.y - 45 * @as(f32, @floatFromInt(step + 1));
        sample.* = try desk.measure(.{ .finger_moved = .{ .x = 100, .y = at } });
        if (step == 9) _ = try desk.measure(.finger_released);
    }
    desk.report("the same step with a finger", desk.samples.len);
    for (&desk.samples) |*sample| {
        sample.* = try desk.measure(.{ .scrolled = .{ .x = 0, .y = 2_000 } });
    }
    desk.report("a jump to rows that were never seen", desk.samples.len);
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
