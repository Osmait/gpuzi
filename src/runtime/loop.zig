//! When to wait, when to draw and when to stop. Written once for every kind of window and target,
//! so the tests drive the same code as an app.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

/// While the GPU works, its fences are asked again this often. They cannot wake up `wait`.
const fence_interval_ms = 1;

pub const Frame = struct {
    /// When the last event arrived. The only clock an app has.
    time_ns: u64,
    geometry: platform.Geometry,
};

pub const Wish = enum {
    /// Draw again only when something changes.
    rest,
    /// Draw again as soon as the screen wants another frame.
    animate,
};

/// What the app draws. `context` is whatever it needs to do so.
pub const View = struct {
    context: *anyopaque,
    draw: *const fn (*anyopaque, Frame, *scene.Scene) error{SceneFull}!Wish,
};

pub const Times = struct { cpu_ns: u64, gpu_ns: ?u64 };

pub fn Loop(comptime Window: type, comptime Target: type) type {
    return struct {
        const Self = @This();

        window: *Window,
        queue: *platform.EventQueue,
        target: *Target,
        content: *scene.Scene,
        background: scene.Color,
        /// For measuring. The clock is read only when this is set.
        on_frame: ?*const fn (Times) void = null,
        now_ns: u64 = 0,
        /// From showing a frame until the compositor takes it.
        frame_pending: bool = false,
        needs_frame: bool = true,
        closing: bool = false,

        pub fn run(loop: *Self, view: View) !void {
            while (!loop.closing) try loop.step(view);
        }

        /// Waits for something to happen and reacts to it. At most one frame.
        pub fn step(loop: *Self, view: View) !void {
            try loop.window.wait(loop.patience());
            while (loop.queue.pop()) |entry| {
                loop.now_ns = entry.time_ns;
                loop.handle(entry.event);
            }
            if (loop.closing) return;
            if (!loop.needs_frame) return;
            if (loop.frame_pending) return;
            try loop.draw(view);
        }

        /// Null when only the compositor can bring something new.
        fn patience(loop: *const Self) ?u31 {
            if (loop.queue.count > 0) return 0;
            if (loop.needs_frame and !loop.frame_pending) return fence_interval_ms;
            return null;
        }

        fn handle(loop: *Self, event: platform.Event) void {
            switch (event) {
                .geometry => |geometry| {
                    loop.target.resize(to_pixels(geometry));
                    loop.needs_frame = true;
                },
                .frame_taken => {
                    assert(loop.frame_pending);
                    loop.frame_pending = false;
                    loop.target.taken();
                },
                .close_requested => loop.closing = true,
            }
        }

        fn draw(loop: *Self, view: View) !void {
            const started = try loop.target.start() orelse return;
            const begin_ns = loop.clock();
            loop.content.clear();
            const wish = try view.draw(view.context, .{
                .time_ns = loop.now_ns,
                .geometry = loop.window.geometry(),
            }, loop.content);
            try loop.window.prepare_commit();
            loop.frame_pending = true;
            const items = loop.content.items();
            const shown = try loop.target.finish(started, loop.background, items);
            if (!shown) loop.window.commit();
            loop.needs_frame = wish == .animate or !shown;
            if (loop.on_frame) |on_frame| on_frame(.{
                .cpu_ns = loop.clock() - begin_ns,
                .gpu_ns = loop.target.take_duration_ns(),
            });
        }

        fn clock(loop: *const Self) u64 {
            if (loop.on_frame == null) return 0;
            return platform.now_ns();
        }
    };
}

pub fn to_pixels(geometry: platform.Geometry) gpu.Size {
    return .{ .width = geometry.size.width, .height = geometry.size.height };
}

const Harness = struct {
    queue: platform.EventQueue = .{},
    window: platform.HeadlessWindow = undefined,
    target: gpu.Recorder = undefined,
    content: scene.Scene = undefined,
    wish: Wish = .rest,
    draw_count: u32 = 0,
    shown_count: u32 = 0,
    last: ?Frame = null,

    const TestLoop = Loop(platform.HeadlessWindow, gpu.Recorder);

    fn run(harness: *Harness, loses_first: bool, script: []const platform.Moment) !void {
        const allocator = std.testing.allocator;
        const start = wide(10);
        harness.content = try .init(allocator, 4);
        defer harness.content.deinit(allocator);
        harness.target = try .init(allocator, to_pixels(start), 4);
        defer harness.target.deinit(allocator);
        harness.target.loses_next = loses_first;
        try harness.window.init(&harness.queue, .{ .geometry = start, .script = script });
        var loop: TestLoop = .{
            .window = &harness.window,
            .queue = &harness.queue,
            .target = &harness.target,
            .content = &harness.content,
            .background = .transparent,
        };
        try loop.run(.{ .context = harness, .draw = &draw });
        harness.shown_count = harness.target.frame_count;
        const last = harness.last orelse return error.NothingDrawn;
        // What was shown is what the app asked for, with the size it was told.
        try std.testing.expectEqual(1, harness.target.items().len);
        const width: f32 = @floatFromInt(last.geometry.size.width);
        try std.testing.expectEqual(width, harness.target.items()[0].bounds[2]);
        try std.testing.expectEqual(to_pixels(last.geometry), harness.target.size);
    }

    fn draw(context: *anyopaque, frame: Frame, target: *scene.Scene) error{SceneFull}!Wish {
        const harness: *Harness = @ptrCast(@alignCast(context));
        harness.draw_count += 1;
        harness.last = frame;
        const width: f32 = @floatFromInt(frame.geometry.size.width);
        try target.add_rectangle(.{
            .bounds = .{ .x = 0, .y = 0, .width = width, .height = 1 },
            .color = .{ .red = 1, .green = 2, .blue = 3 },
        });
        return harness.wish;
    }
};

fn wide(width: u32) platform.Geometry {
    return .{ .size = .{ .width = width, .height = 5 }, .scale_120 = 120 };
}

test "loop: a still app draws once for each change and not more" {
    var harness: Harness = .{};
    const quiet: [20]platform.Moment = @splat(.{ .time_ns = 5 });
    const script = quiet ++ [_]platform.Moment{
        .{ .time_ns = 9, .event = .{ .geometry = wide(30) } },
    } ++ @as([20]platform.Moment, @splat(.{ .time_ns = 9 }));
    try harness.run(false, &script);
    try std.testing.expectEqual(30, harness.last.?.geometry.size.width);
    try std.testing.expectEqual(9, harness.last.?.time_ns);
    try std.testing.expectEqual(2, harness.draw_count);
    try std.testing.expectEqual(2, harness.window.commit_count);
}

test "loop: an animation draws one frame for each one the screen takes" {
    var harness: Harness = .{ .wish = .animate };
    const script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
    try harness.run(false, &script);
    try std.testing.expectEqual(20, harness.draw_count);
}

test "loop: nothing is drawn while the window has no size" {
    var harness: Harness = .{ .wish = .animate };
    const hidden: [20]platform.Moment = @splat(.{
        .time_ns = 0,
        .event = .{ .geometry = wide(0) },
    });
    const script = hidden ++ [_]platform.Moment{
        .{ .time_ns = 1, .event = .{ .geometry = wide(7) } },
    };
    try harness.run(false, &script);
    try std.testing.expectEqual(7, harness.last.?.geometry.size.width);
    try std.testing.expectEqual(1, harness.draw_count);
}

test "loop: a frame that was lost is drawn again, once" {
    var harness: Harness = .{};
    const script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
    try harness.run(true, &script);
    try std.testing.expectEqual(2, harness.draw_count);
    try std.testing.expectEqual(1, harness.shown_count);
}
