//! Joins a window, a scene and the GPU into a running app. The only layer that knows all of them.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const to_pixels = @import("loop.zig").to_pixels;

pub const Arrival = platform.Arrival;
pub const Button = platform.Button;
pub const Channels = platform.Channels;
pub const Clipboard = platform.Clipboard;
pub const ClipboardAnswer = platform.ClipboardAnswer;
pub const Composed = @import("stdx").Composed;
pub const Float = @import("loop.zig").Float;
pub const FontFamily = @import("app_fonts.zig").Family;
pub const FontOptions = @import("app_fonts.zig").Options;
pub const Frame = @import("loop.zig").Frame;
pub const HeadlessApp = @import("headless_app.zig").HeadlessApp;
pub const Input = platform.Input;
pub const Images = @import("images.zig").Images;
pub const InputEvent = @import("loop.zig").InputEvent;
pub const InputState = platform.InputState;
pub const Key = platform.Key;
pub const KeyPress = platform.KeyPress;
pub const KeyText = platform.KeyText;
pub const Layer = platform.Layer;
pub const LoadError = @import("recording.zig").LoadError;
pub const Loaded = @import("recording.zig").Loaded;
pub const Loop = @import("loop.zig").Loop;
pub const Message = platform.Message;
pub const Moment = platform.Moment;
pub const Outcome = @import("loop.zig").Outcome;
pub const Point = platform.Point;
pub const Reaction = @import("loop.zig").Reaction;
pub const Recording = @import("recording.zig").Recording;
pub const Reset = platform.Reset;
pub const Selection = platform.Selection;
pub const Size = platform.Size;
pub const Sources = platform.Sources;
pub const IconFinder = platform.IconFinder;
pub const IconPath = platform.IconPath;
pub const Timers = @import("loop.zig").Timers;
pub const Times = @import("loop.zig").Times;
pub const Ui = @import("ui.zig").Ui;
pub const View = @import("loop.zig").View;
pub const Wish = @import("loop.zig").Wish;
pub const Writing = platform.Writing;

extern fn vkGetInstanceProcAddr() callconv(.c) void;

/// Everything that is reserved at the start (D5). Nothing grows later.
pub const Limits = struct {
    /// 64 bytes each, three times: one in the scene and one for each frame in flight.
    primitives_max: u32 = 32_768,
    /// Events that wait for their turn, up to 64 bytes each. When input does not fit, what is held
    /// is released and the app gets a `reset`.
    events_max: u32 = 1_024,
    /// The longest text that can be copied or pasted, reserved three times: one for what arrives,
    /// and one for each text that other programs may ask for. Zero for an app that does neither.
    clipboard_bytes_max: u32 = 1 << 20,
    /// The two atlases, and how many new glyphs a frame may bring.
    glyphs: gpu.Glyphs.Limits = .{},
};

pub const Options = struct {
    title: [*:0]const u8,
    app_id: [*:0]const u8,
    size: platform.Size = .{ .width = 900, .height = 600 },
    /// Instead of a window, a part of the desktop such as a bar, which has its own size. Without
    /// the protocol for it `init` gives `LayerShellMissing`, and without the screen that it names,
    /// `OutputMissing`. When its screen goes away `run` returns, as for a window that was closed.
    layer: ?platform.Layer = null,
    background: scene.Color = .{ .red = 24, .green = 24, .blue = 37 },
    limits: Limits = .{},
    /// Needs the Khronos validation layer to be installed.
    validation: bool = false,
    loader: ?gpu.Loader = null,
    /// Gets how many times the validation layer complained, counted after closing everything.
    complaints: ?*u32 = null,
    /// Called after each frame, for measuring.
    on_frame: ?*const fn (Times) void = null,
    /// Gets all that the app hears, to do it again with `HeadlessApp.replay`. It is made with the
    /// room that it may take, and it stays until the app ends.
    recording: ?*Recording = null,
};

pub const App = struct {
    memory: stdx.PhasedAllocator,
    queue: platform.EventQueue,
    clipboard_memory: platform.ClipboardMemory,
    window: platform.WaylandWindow,
    device: gpu.Device,
    target: gpu.Window,
    content: scene.Scene,
    loop: Loop(platform.WaylandWindow, gpu.Window),
    complaints: ?*u32,

    /// In place, because the parts point to each other.
    pub fn init(app: *App, allocator: std.mem.Allocator, options: Options) !void {
        app.memory = .{ .parent = allocator };
        app.complaints = options.complaints;
        const limits = options.limits;
        app.queue = try .init(app.memory.allocator(), limits.events_max);
        errdefer app.deinit_queue();
        app.content = try .init(app.memory.allocator(), limits.primitives_max);
        errdefer app.deinit_content();
        app.clipboard_memory = try .init(app.memory.allocator(), limits.clipboard_bytes_max);
        errdefer app.deinit_clipboard();
        try app.window.init(&app.queue, .{
            .title = options.title,
            .app_id = options.app_id,
            .size = options.size,
            .layer = options.layer,
            .clipboard = &app.clipboard_memory,
        });
        errdefer app.window.deinit();
        const handles = app.window.handles();
        try app.device.init(.{
            .loader = options.loader orelse @ptrCast(&vkGetInstanceProcAddr),
            .validation = options.validation,
            .display = handles.display,
        });
        errdefer app.device.deinit();
        app.target = try .init(app.memory.allocator(), &app.device, .{
            .surface = handles.surface,
            .size = to_pixels(app.window.geometry()),
            .crops = app.window.viewport != null,
            .primitives_max = limits.primitives_max,
            .glyphs = limits.glyphs,
        });
        app.loop = .init(.{
            .window = &app.window,
            .queue = &app.queue,
            .target = &app.target,
            .content = &app.content,
            .background = options.background,
            .geometry = app.window.geometry(),
            .on_frame = options.on_frame,
            .recording = options.recording,
        });
        app.memory.start_running();
    }

    pub fn deinit(app: *App) void {
        app.memory.start_deinit();
        app.target.deinit(app.memory.allocator());
        app.device.deinit();
        if (app.complaints) |complaints| {
            complaints.* = app.device.message_count.load(.monotonic);
        }
        app.window.deinit();
        app.deinit_clipboard();
        app.deinit_content();
        app.deinit_queue();
        app.* = undefined;
    }

    fn deinit_queue(app: *App) void {
        app.queue.deinit(app.memory.allocator());
    }

    fn deinit_content(app: *App) void {
        app.content.deinit(app.memory.allocator());
    }

    fn deinit_clipboard(app: *App) void {
        app.clipboard_memory.deinit(app.memory.allocator());
    }

    /// To copy and paste. What is read arrives in `View.clipboard`.
    pub fn clipboard(app: *App) Clipboard {
        return app.window.clipboard_access();
    }

    /// Returns when the window is closed.
    pub fn run(app: *App, view: View) !void {
        if (view.start) |start| start(view.context, app.clipboard());
        try app.loop.run(view);
    }

    pub fn close(app: *App) void {
        app.loop.closing = true;
    }
};

test {
    _ = @import("headless_app.zig");
    _ = @import("loop.zig");
    _ = @import("area_test.zig");
    _ = @import("controls_test.zig");
    _ = @import("field_test.zig");
    _ = @import("images_test.zig");
    _ = @import("keys_test.zig");
    _ = @import("outside_test.zig");
    _ = @import("recording_test.zig");
    _ = @import("text_test.zig");
    _ = @import("ui_test.zig");
}
