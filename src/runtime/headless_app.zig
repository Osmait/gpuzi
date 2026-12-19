//! An app without a screen, for testing apps: the window is a script of what a person does, and
//! the frames are kept instead of drawn. Everything in between is the same code.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const Loop = @import("loop.zig").Loop;
const View = @import("loop.zig").View;
const to_pixels = @import("loop.zig").to_pixels;

pub const HeadlessApp = struct {
    queue: platform.EventQueue,
    content: scene.Scene,
    target: gpu.Recorder,
    geometry: platform.Geometry,
    /// Frames shown in all the runs.
    frame_count: u32 = 0,

    pub const Options = struct {
        size: platform.Size = .{ .width = 900, .height = 600 },
        /// In parts of 120, as the desktop says it: 180 is one and a half.
        scale_120: u32 = 120,
        primitives_max: u32 = 32_768,
    };

    pub fn init(allocator: std.mem.Allocator, options: Options) !HeadlessApp {
        const geometry: platform.Geometry = .{
            .size = options.size,
            .scale_120 = options.scale_120,
        };
        var queue: platform.EventQueue = try .init(allocator, 1_024);
        errdefer queue.deinit(allocator);
        var content: scene.Scene = try .init(allocator, options.primitives_max);
        errdefer content.deinit(allocator);
        const size = to_pixels(geometry);
        return .{
            .queue = queue,
            .content = content,
            .target = try .init(allocator, size, options.primitives_max, .{}),
            .geometry = geometry,
        };
    }

    pub fn deinit(app: *HeadlessApp, allocator: std.mem.Allocator) void {
        app.target.deinit(allocator);
        app.content.deinit(allocator);
        app.queue.deinit(allocator);
        app.* = undefined;
    }

    /// Does what the script says and closes the window. The app may run again after it.
    pub fn run(app: *HeadlessApp, view: View, script: []const platform.Moment) !void {
        // Another window: nothing waits for it and nothing is held.
        while (app.queue.pop()) |_| {}
        app.queue.state = .{};
        var window: platform.HeadlessWindow = undefined;
        try window.init(&app.queue, .{ .geometry = app.geometry, .script = script });
        defer window.deinit();
        var loop: Loop(platform.HeadlessWindow, gpu.Recorder) = .{
            .window = &window,
            .queue = &app.queue,
            .target = &app.target,
            .content = &app.content,
            .background = .transparent,
            .geometry = app.geometry,
        };
        try loop.run(view);
        app.frame_count += window.commit_count;
    }

    /// What the last frame shows, in pixels and in the order in which it is painted.
    pub fn shown(app: *const HeadlessApp) []const scene.Primitive {
        return app.target.items();
    }
};
