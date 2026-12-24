//! An app of the examples used as a person would, without a desktop and with the font of the tests.
//! It only gives keys, or only moves the mouse, and looks at what the window shows.

const std = @import("std");
const gpuzi = @import("gpuzi");

/// What tells a view, as `Entity.view` gives it.
pub const Handle = @TypeOf(@as(gpuzi.Entity(gpuzi.Button), undefined).view());

pub fn Stage(comptime Root: type) type {
    return struct {
        const Self = @This();

        ui: gpuzi.Ui,
        app: gpuzi.testing.HeadlessApp,
        root: gpuzi.Entity(Root),
        now_ns: u64 = 0,

        pub fn deinit(stage: *Self, gpa: std.mem.Allocator) void {
            stage.app.deinit(gpa);
            stage.ui.deinit(gpa);
        }

        /// Each input with a few frames after it, and each key let go. Each run is a window of its
        /// own, which starts with the focus.
        pub fn run(stage: *Self, inputs: []const gpuzi.testing.Input) !void {
            var moments: [256]gpuzi.testing.Moment = undefined;
            stage.now_ns += std.time.ns_per_ms;
            moments[0] = .{ .time_ns = stage.now_ns, .event = .{ .input = .focus_gained } };
            var count: u32 = 1;
            for (inputs) |input| {
                stage.now_ns += 20 * std.time.ns_per_ms;
                moments[count] = .{ .time_ns = stage.now_ns, .event = .{ .input = input } };
                count += 1;
                if (input == .key_pressed) {
                    stage.now_ns += std.time.ns_per_ms;
                    const released = input.key_pressed.key;
                    moments[count] = .{
                        .time_ns = stage.now_ns,
                        .event = .{ .input = .{ .key_released = released } },
                    };
                    count += 1;
                }
                for (0..3) |_| {
                    stage.now_ns += std.time.ns_per_ms;
                    moments[count] = .{ .time_ns = stage.now_ns };
                    count += 1;
                }
            }
            try stage.app.run(stage.ui.view(), moments[0..count]);
        }

        pub fn keys(stage: *Self, comptime strokes: []const []const u8) !void {
            var inputs: [strokes.len]gpuzi.testing.Input = undefined;
            inline for (strokes, &inputs) |stroke, *input| input.* = key(stroke);
            try stage.run(&inputs);
        }

        pub fn type_text(stage: *Self, comptime written: []const u8) !void {
            var inputs: [written.len]gpuzi.testing.Input = undefined;
            inline for (written, &inputs) |letter, *input| input.* = .{ .key_pressed = .{
                .key = @fromBackingInt(30),
                .text = gpuzi.testing.KeyText.of(&.{letter}).?,
            } };
            try stage.run(&inputs);
        }

        /// The middle of an element as it is seen, or of a part of it from its left.
        pub fn place(stage: *Self, handle: Handle, key_of: u64, part: f32) ![2]f32 {
            const frame = stage.ui.inner.frame_of(.main);
            const bounds = frame.bounds(.{ .view = handle, .key = key_of }) orelse
                return error.NotShown;
            return .{ bounds.x + bounds.width * part, bounds.y + bounds.height / 2 };
        }

        pub fn click_at(stage: *Self, at: [2]f32, count: u32) !void {
            var inputs: [8]gpuzi.testing.Input = undefined;
            inputs[0] = .{ .pointer_entered = .{ .x = at[0], .y = at[1] } };
            for (0..count) |index| {
                inputs[1 + 2 * index] = .{ .button_pressed = .left };
                inputs[2 + 2 * index] = .{ .button_released = .left };
            }
            try stage.run(inputs[0 .. 1 + 2 * count]);
        }

        pub fn click(stage: *Self, handle: Handle, key_of: u64) !void {
            try stage.click_at(try stage.place(handle, key_of, 0.5), 1);
        }

        pub fn state(stage: *const Self) @FieldType(Root, "state") {
            return stage.ui.read(stage.root).?.state;
        }

        pub fn read(stage: *const Self, entity: anytype) @TypeOf(stage.ui.read(entity).?) {
            return stage.ui.read(entity).?;
        }

        pub fn has_focus(stage: *Self, handle: Handle, key_of: u64) bool {
            const focus = stage.ui.inner.frame_of(.main).focus.current orelse return false;
            return std.meta.eql(focus, .{ .view = handle, .key = key_of });
        }

        /// The pointer goes there, and everything has time to answer to it staying.
        pub fn rest_at(stage: *Self, at: [2]f32) !void {
            try stage.run(&.{.{ .pointer_entered = .{ .x = at[0], .y = at[1] } }});
            stage.now_ns += std.time.ns_per_s;
            try stage.app.run(stage.ui.view(), &.{
                .{ .time_ns = stage.now_ns },
                .{ .time_ns = stage.now_ns + std.time.ns_per_ms },
                .{ .time_ns = stage.now_ns + 2 * std.time.ns_per_ms },
            });
            stage.now_ns += 2 * std.time.ns_per_ms;
        }
    };
}

pub fn key(comptime stroke: []const u8) gpuzi.testing.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(31),
        .stroke = gpuzi.testing.stroke(stroke),
    } };
}
