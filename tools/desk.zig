//! A window without a screen for the tools that measure: it tells the time that an event takes.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const runtime = @import("runtime");

const samples_count = 1_000;

/// A window without the loop and without the checks that only tests make.
pub const Desk = struct {
    ui: *runtime.Ui,
    app: runtime.HeadlessApp,
    state: platform.InputState = .{},
    time_ns: u64 = 0,
    samples: [samples_count]u64 = undefined,

    pub fn init(gpa: std.mem.Allocator, ui: *runtime.Ui, size: platform.Size) !Desk {
        var desk: Desk = .{ .ui = ui, .app = try .init(gpa, .{ .size = size }) };
        desk.app.target.checks_drawn = false;
        _ = try desk.show();
        _ = try desk.show();
        return desk;
    }

    /// The time from the event to having what to draw, in a window that rests before and after.
    pub fn measure(desk: *Desk, input: platform.Input) !u64 {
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
        if (desk.ui.inner.frame_of(.main).has_changed) _ = try desk.show();
        return input_ns + draw_ns;
    }

    /// The time to have what to draw after the window changes its size.
    pub fn resize(desk: *Desk, size: platform.Size) !u64 {
        desk.app.geometry.size = size;
        const time_ns = try desk.show();
        if (desk.ui.inner.frame_of(.main).has_changed) _ = try desk.show();
        return time_ns;
    }

    fn show(desk: *Desk) !u64 {
        const target = &desk.app.target;
        const size = desk.app.geometry.size;
        target.resize(.{ .width = size.width, .height = size.height });
        const started = try target.start() orelse return error.NotReady;
        const view = desk.ui.view();
        const begin_ns = platform.now_ns();
        desk.app.content.start();
        _ = try view.draw(view.context, .{
            .time_ns = 0,
            .geometry = desk.app.geometry,
            .glyphs = &target.glyphs,
        }, desk.app.content.now());
        const time_ns = platform.now_ns() - begin_ns;
        const shapes = desk.app.content.items();
        if (!try target.finish(started, .transparent, shapes, .everything)) {
            return error.FrameLost;
        }
        _ = view.outcome.?(view.context, .main, .taken);
        target.taken();
        return time_ns;
    }

    pub fn letter(desk: *Desk, text: []const u8) !u64 {
        const key: platform.Key = @fromBackingInt(30);
        const time_ns = try desk.measure(.{ .key_pressed = .{
            .key = key,
            .text = platform.KeyText.of(text).?,
        } });
        _ = try desk.measure(.{ .key_released = key });
        return time_ns;
    }

    pub fn stroke(desk: *Desk, comptime name: []const u8) !u64 {
        const key: platform.Key = @fromBackingInt(31);
        const time_ns = try desk.measure(.{ .key_pressed = .{
            .key = key,
            .stroke = core.stroke(name),
        } });
        _ = try desk.measure(.{ .key_released = key });
        return time_ns;
    }

    /// Sorts the first `count` samples and prints them.
    pub fn report(desk: *Desk, name: []const u8, count: usize) void {
        const samples = desk.samples[0..count];
        std.mem.sort(u64, samples, {}, std.sort.asc(u64));
        std.debug.print("{s}: p50 {d:.4} p99 {d:.4} max {d:.4} ms\n", .{
            name,
            in_ms(samples[count / 2]),
            in_ms(samples[count * 99 / 100]),
            in_ms(samples[count - 1]),
        });
    }
};

fn in_ms(time_ns: u64) f64 {
    return @as(f64, @floatFromInt(time_ns)) / std.time.ns_per_ms;
}
