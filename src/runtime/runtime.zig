//! Joins a window, a scene and the GPU into a running app. The only layer that knows all of them.

const std = @import("std");
const builtin = @import("builtin");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;
const app_errors = @import("app_errors.zig");
const to_pixels = @import("loop.zig").to_pixels;
const WindowIndex = stdx.WindowIndex;

pub const ChannelEnd = platform.ChannelEnd;
pub const ChannelIndex = platform.ChannelIndex;
pub const ChannelNews = platform.ChannelNews;
pub const Button = platform.Button;
pub const Channels = platform.Channels;
pub const Clipboard = platform.Clipboard;
pub const ClipboardAnswer = platform.ClipboardAnswer;
pub const DropNews = platform.DropNews;
pub const Composed = @import("stdx").Composed;
pub const Drawings = @import("drawings.zig").Drawings;
pub const FontFamily = @import("app_fonts.zig").Family;
pub const list_families = platform.list_families;
pub const Asked = platform.Asked;
pub const ClipboardKind = platform.ClipboardKind;
pub const DesktopNews = platform.DesktopNews;
pub const Float = @import("loop.zig").Float;
pub const FloatBox = platform.PopupBox;
pub const FontFeature = @import("text").FontFeature;
pub const FontFile = @import("text").FontFile;
pub const FontSource = @import("text").FontSource;
pub const Geometry = platform.Geometry;
pub const GlyphLimits = gpu.Glyphs.Limits;
pub const Glyphs = gpu.Glyphs;
pub const LoopTimers = @import("loop.zig").Timers;
pub const TextLimits = @import("text").ComposerLimits;
pub const FontLimits = @FieldType(TextLimits, "fonts");
pub const FontOptions = @import("app_fonts.zig").Options;
pub const Frame = @import("loop.zig").Frame;
pub const Event = platform.Event;
pub const Framing = platform.Framing;
pub const HeadlessApp = @import("headless_app.zig").HeadlessApp;
pub const ImageApp = @import("image_app.zig").ImageApp;
pub const Person = @import("person.zig").Person;
pub const TreeOptions = @import("reading_text.zig").TreeOptions;
pub const write_tree = @import("reading_text.zig").write_tree;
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
pub const same_max = @import("loop.zig").same_max;
pub const same_interval_ns = @import("loop.zig").same_interval_ns;
pub const Message = platform.Message;
pub const Moment = platform.Moment;
pub const Outcome = @import("loop.zig").Outcome;
pub const Pinch = platform.Pinch;
pub const Slide = @import("stdx").Slide;
pub const Push = platform.Push;
pub const Point = platform.Point;
pub const Opener = @import("loop.zig").Opener;
pub const Pace = @import("loop.zig").Pace;
pub const PaintedWindow = @import("loop.zig").PaintedWindow;
pub const Reaction = @import("loop.zig").Reaction;
pub const Recording = @import("recording.zig").Recording;
pub const Reset = platform.Reset;
pub const Selection = platform.Selection;
pub const Size = platform.Size;
pub const Sources = platform.Sources;
pub const IconFinder = platform.IconFinder;
pub const Inspector = @import("inspector.zig").Inspector;
pub const Reload = @import("reload.zig").Reload;
pub const export_code = @import("reload.zig").export_code;
pub const IconPath = platform.IconPath;
pub const Timers = @import("loop.zig").Timers;
pub const Times = @import("loop.zig").Times;
pub const Ui = @import("app_ui.zig").Ui;
/// What a `Ui` is made of, for the checks of the framework.
pub const InnerUi = @import("ui.zig").Ui;
pub const ScreenHearer = @import("ui.zig").ScreenHearer;
pub const KeptInk = @import("kept_ink.zig").KeptInk;
pub const FoundLetter = @import("kept_ink.zig").Found;
pub const KnownLetter = @import("kept_ink.zig").KnownLetter;
pub const View = @import("loop.zig").View;
pub const Wish = @import("loop.zig").Wish;
pub const Writing = platform.Writing;

/// Where the driver of Vulkan is found. Without Vulkan nobody asks.
pub const system_loader = gpu.system_loader;

/// What is reserved at the start, besides what the `Ui` says (D5). Nothing grows later.
const AppLimits = struct {
    /// Events that wait for their turn, up to 64 bytes each. When input does not fit, what is held
    /// is released and the app gets a `reset`.
    events_max: u32 = 1_024,
    /// The longest text that can be copied or pasted, reserved three times: one for what arrives,
    /// and one for each text that other programs may ask for. Zero for an app that does neither.
    clipboard_bytes_max: u32 = 1 << 20,
    /// The largest picture that can be copied or pasted, as a PNG file. It shares the room of the
    /// texts, except that of the one that is selected. Zero for an app that does neither.
    clipboard_picture_bytes_max: u32 = 0,
    /// The most that can be dragged from another program or to one, reserved twice. The links of
    /// files take a little more than their paths. Zero for an app that does neither.
    drop_bytes_max: u32 = 64 << 10,
    /// The two atlases, and how many new glyphs a frame may bring.
    glyphs: gpu.Glyphs.Limits = .{},
};

const AppOptions = struct {
    title: [*:0]const u8,
    app_id: [*:0]const u8,
    size: platform.Size = .{ .width = 900, .height = 600 },
    /// Who draws the title bar of the first window, where the desktop can.
    title_bar: stdx.TitleBarBy = .desktop,
    /// The user cannot make it smaller. Zero for no limit.
    size_min: platform.Size = .{ .width = 0, .height = 0 },
    /// Whether the first window hears the pointer. Without it the clicks go to what is behind.
    takes_input: bool = true,
    /// Under all that the app paints. Its alpha only counts with a `backdrop` that is not solid.
    background: scene.Color = .{ .red = 24, .green = 24, .blue = 37 },
    /// Whether the desktop is seen through the windows.
    backdrop: stdx.Backdrop = .solid,
    /// The screen that the first window opens in, as `WindowAsked.display`.
    display: ?stdx.DisplayIndex = null,
    smoothing: stdx.Smoothing = .gray,
    /// What only a Mac has. Elsewhere it changes nothing.
    mac: stdx.MacOptions = .{},
    limits: AppLimits = .{},
    /// Part of the start is done in a thread. Without it the driver is always called in the same
    /// order, for tests.
    in_threads: bool = true,
    /// What only Vulkan has.
    vulkan: VulkanOptions = .{},
    /// What only Linux has.
    linux: LinuxOptions = .{},
    /// How often the windows are drawn when nobody would notice. `.calm` spends less in what moves
    /// without the focus. The power counts with `hears_power` in the options of the desktop.
    pace: Pace = .{},
    /// Called after each frame, for measuring.
    on_frame: ?*const fn (Times) void = null,
    /// Gets all that the app hears, to do it again with `HeadlessApp.replay`. It is made with the
    /// room that it may take, and it stays until the app ends.
    recording: ?*Recording = null,
    /// The atlases of the other windows, which are often small and with few pictures. They have as
    /// much room for letters as the first one: a page of Chinese needs it at any size.
    other_glyphs: gpu.Glyphs.Limits = .{ .pictures_side = 512 },
};

const VulkanOptions = struct {
    /// Looks for mistakes in how Vulkan is used. It needs the Khronos validation layer to be
    /// installed.
    validation: bool = false,
    /// Gets how many times it complained, counted after closing everything.
    complaints: ?*u32 = null,
    /// Another way to find the driver, for tests. Null for the one of the system.
    loader: ?gpu.Loader = null,
};

const LinuxOptions = struct {
    /// Instead of a window, a part of the desktop such as a bar, which has its own size. Without
    /// the protocol for it `init` gives `LayerShellMissing`, and without the screen that it names,
    /// `OutputMissing`. If its screen goes away meanwhile it gives `WindowRefused`, and later `run`
    /// returns, as for a window that was closed.
    layer: ?platform.Layer = null,
};

const windows_max = platform.windows_max;

const OpenError = @import("loop.zig").OpenError;
pub const WindowOptions = @import("loop.zig").WindowOptions;

pub const App = struct {
    pub const Options = AppOptions;
    pub const Limits = AppLimits;
    pub const Vulkan = VulkanOptions;
    pub const Linux = LinuxOptions;
    pub const InitError = app_errors.InitError;
    pub const RunError = app_errors.RunError;

    memory: stdx.PhasedAllocator,
    queue: platform.EventQueue,
    clipboard_memory: platform.ClipboardMemory,
    window: platform.Window,
    device: gpu.Device,
    target: gpu.Window,
    content: gpu.ShownScene,
    loop: Loop(platform.Window, gpu.Window),
    complaints: ?*u32,
    /// The windows after the first one, reserved in `init`.
    others: []?Other = &.{},
    app_id: [*:0]const u8,
    title: [*:0]const u8,
    background: scene.Color,
    backdrop: stdx.Backdrop,
    smoothing: stdx.Smoothing,
    /// What it draws and hears.
    view: View,
    other_glyphs: gpu.Glyphs.Limits,

    /// A window after the first one: what it draws, and its target while it is open.
    const Other = struct {
        content: gpu.ShownScene,
        /// While it is closed, ready for the next time.
        glyphs: ?gpu.Glyphs,
        target: ?gpu.Window = null,
    };

    /// In place, because the parts point to each other. The view is `ui.view()` in an app with a
    /// `Ui`, which says how many windows there may be and how much they draw.
    pub fn init(
        app: *App,
        allocator: std.mem.Allocator,
        options: Options,
        view: View,
    ) InitError!void {
        app.set_up(allocator, options, view) catch |failure| return app_errors.of_init(failure);
    }

    fn set_up(app: *App, allocator: std.mem.Allocator, options: Options, view: View) !void {
        assert(view.window_count >= 1);
        assert(view.window_count <= windows_max);
        const rules = gpu.glyph_limit_rules;
        stdx.check_limits("App.Options.limits.glyphs", options.limits.glyphs, rules);
        stdx.check_limits("App.Options.other_glyphs", options.other_glyphs, rules);
        app.memory = .{ .parent = allocator };
        app.complaints = options.vulkan.complaints;
        app.others = &.{};
        app.app_id = options.app_id;
        app.title = options.title;
        app.background = options.background;
        app.backdrop = options.backdrop;
        app.smoothing = options.smoothing;
        app.view = view;
        app.other_glyphs = options.other_glyphs;
        const limits = options.limits;
        const events_min = platform.EventQueue.events_min_for(view.window_count);
        const events_max = @max(limits.events_max, events_min);
        app.queue = try .init(app.memory.allocator(), events_max);
        errdefer app.deinit_queue();
        app.queue.want(.{ .windows = view.window_count });
        errdefer app.deinit_others();
        app.others = try app.memory.allocator().alloc(?Other, view.window_count - 1);
        @memset(app.others, null);
        for (app.others) |*other| {
            other.* = try reserve_other(app.memory.allocator(), &options, view.primitives_max);
        }
        app.content = try .init(app.memory.allocator(), view.primitives_max);
        errdefer app.deinit_content();
        app.clipboard_memory = try .init(app.memory.allocator(), .{
            .text_bytes_max = limits.clipboard_bytes_max,
            .picture_bytes_max = limits.clipboard_picture_bytes_max,
            .drop_bytes_max = limits.drop_bytes_max,
        });
        errdefer app.deinit_clipboard();
        // The system takes long to make a window, and the graphics card does not need it.
        const opens_first = comptime @hasDecl(gpu.Device, "start_opening");
        if (opens_first) {
            app.device.prepare(.{ .loader = system_loader, .in_threads = options.in_threads });
            if (options.in_threads) app.device.start_opening();
        }
        errdefer if (opens_first) app.device.deinit();
        try app.window.init(&app.queue, stdx.hand_on(platform.Window.Options, options, .{
            .layer = options.linux.layer,
            .clipboard = &app.clipboard_memory,
        }, &.{
            "background", "smoothing", "limits",    "in_threads",   "vulkan", "linux",
            "pace",       "on_frame",  "recording", "other_glyphs",
        }));
        errdefer app.window.deinit();
        try app.init_target(&options);
        app.loop = .init(.{
            .window = &app.window,
            .queue = &app.queue,
            .target = &app.target,
            .content = &app.content,
            .background = options.background,
            .backdrop = options.backdrop,
            .geometry = app.window.geometry(),
            .on_frame = options.on_frame,
            .recording = options.recording,
            .pace = options.pace,
        });
        if (options.in_threads) app.target.start_opening();
        app.loop.closer = .{ .context = app, .close = &release_window };
        app.memory.start_running();
    }

    /// The first frame opens the device, or waits for it.
    fn init_target(app: *App, options: *const Options) !void {
        const handles = app.window.handles();
        if (comptime !@hasDecl(gpu.Device, "start_opening")) app.device.prepare(.{
            .loader = options.vulkan.loader orelse system_loader,
            .in_threads = options.in_threads,
            .validation = options.vulkan.validation,
            .display = handles.display,
            .x11_visual = handles.x11_visual,
            .is_wide = app.view.colors != .srgb,
        });
        app.target = try .init(app.memory.allocator(), &app.device, .{
            .surface = handles.surface,
            .size = to_pixels(app.window.geometry()),
            .crops = app.window.crops(.main),
            .is_clear = options.backdrop != .solid,
            .primitives_max = app.view.primitives_max,
            .glyphs = options.limits.glyphs,
            .smoothing = app.smoothing,
            .colors = app.view.colors,
            .times_frames = options.on_frame != null,
        });
    }

    fn reserve_other(
        allocator: std.mem.Allocator,
        options: *const Options,
        primitives_max: u32,
    ) !Other {
        var content: gpu.ShownScene = try .init(allocator, primitives_max);
        errdefer content.deinit(allocator);
        return .{ .content = content, .glyphs = try .init(allocator, options.other_glyphs) };
    }

    pub fn deinit(app: *App) void {
        app.memory.start_deinit();
        // Their surfaces outlive their targets.
        for (app.others, 1..) |*other, which| if (other.*) |*some| {
            if (some.target != null) release_window(app, .of(which));
        };
        app.deinit_others();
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

    fn deinit_others(app: *App) void {
        const allocator = app.memory.allocator();
        for (app.others) |*other| if (other.*) |*some| {
            assert(some.target == null);
            if (some.glyphs) |*glyphs| glyphs.deinit(allocator);
            some.content.deinit(allocator);
            other.* = null;
        };
        stdx.release(allocator, app.others);
        app.others = &.{};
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

    /// Returns when the first window is closed.
    pub fn run(app: *App) RunError!void {
        const view = &app.view;
        if (view.start) |start| start(view.context, app.clipboard());
        if (view.windows) |tell| tell(view.context, .{
            .context = app,
            .open = &open_window,
            .close = &close_window,
            .control = &control_window,
            .raise = &raise_window,
            .name = &name_window,
            .set_menus = if (comptime @hasDecl(platform.Window, "set_menus")) &set_menus else null,
            .press_title_bar_twice = if (has_title_bars) &press_title_bar_twice else null,
            .keep = if (comptime @hasDecl(platform.Window, "keep_window")) &keep_window else null,
            .hide = if (comptime @hasDecl(platform.Window, "hide_window")) &hide_window else null,
            .paint = &paint_window,
            .hear = if (comptime @hasField(platform.Window, "hearing")) &hear else null,
            .ask = if (comptime @hasField(platform.Window, "hearing")) &ask else null,
            .title = std.mem.span(app.title),
            .is_on_desktop = true,
        });
        if (comptime @hasDecl(platform.Window, "while_busy")) {
            app.window.while_busy(app, &turn_while_busy);
        }
        if (comptime @hasDecl(platform.Window, "ask_before_end")) {
            app.window.ask_before_end(app, &hears_close);
        }
        app.loop.run(view.*) catch |failure| return app_errors.of_run(failure);
    }

    /// Called by a window from inside of its `wait`.
    fn turn_while_busy(context: *anyopaque) anyerror!void {
        const app: *App = @ptrCast(@alignCast(context));
        if (!app.loop.closing) try app.loop.after_wait(app.view);
    }

    fn hears_close(context: *anyopaque) bool {
        const app: *const App = @ptrCast(@alignCast(context));
        const hears = app.view.hears_close orelse return false;
        return hears(app.view.context);
    }

    /// Its surface, and a target with the room that was reserved for it.
    fn open_window(context: *anyopaque, which: WindowIndex, options: WindowOptions) OpenError!void {
        const app: *App = @ptrCast(@alignCast(context));
        if (which == .main or which.index() > app.others.len) return error.OpenFailed;
        const other = &(app.others[which.index() - 1] orelse return error.OpenFailed);
        const backdrop = options.backdrop orelse app.backdrop;
        if (other.target != null) return error.WindowOpen;
        // They share the device, which the first window opens.
        app.target.need_open() catch |failure| {
            stdx.log.warn("the GPU did not open: {t}", .{failure});
            return error.OpenFailed;
        };
        app.window.open(which, stdx.hand_on(platform.Window.WindowOptions, options, .{
            .app_id = app.app_id,
            .backdrop = backdrop,
        }, &.{"background"})) catch |failure| {
            stdx.log.warn("the desktop did not open window {d}: {t}", .{ which, failure });
            return error.OpenFailed;
        };
        const geometry = app.window.geometry_of(which);
        other.target = gpu.Window.attach(&app.device, .{
            .surface = app.window.handles_of(which).surface,
            .size = to_pixels(geometry),
            .crops = app.window.crops(which),
            .is_clear = backdrop != .solid,
            .primitives_max = app.view.primitives_max,
            .glyphs = app.other_glyphs,
            .smoothing = app.smoothing,
            .colors = app.view.colors,
            .times_frames = app.loop.on_frame != null,
        }, other.glyphs.?) catch |failure| {
            stdx.log.warn("the GPU did not take window {d}: {t}", .{ which, failure });
            app.window.close_window(which);
            return error.OpenFailed;
        };
        other.glyphs = null;
        app.loop.open(which, .{
            .target = &other.target.?,
            .content = &other.content,
            .background = options.background orelse app.background,
            .backdrop = backdrop,
            .geometry = geometry,
        });
    }

    fn close_window(context: *anyopaque, which: WindowIndex) void {
        const app: *App = @ptrCast(@alignCast(context));
        if (which == .main) app.loop.closing = true else if (app.loop.is_open(which)) {
            app.loop.close(which);
        }
    }

    fn control_window(context: *anyopaque, which: WindowIndex, command: stdx.WindowCommand) void {
        const app: *App = @ptrCast(@alignCast(context));
        app.window.control(which, command);
        if (command != .backdrop) return;
        const part = &(app.loop.parts[which.index()] orelse return);
        part.target.set_clear(command.backdrop != .solid);
        app.loop.set_backdrop(which, command.backdrop);
    }

    fn set_menus(context: *anyopaque, asked: stdx.AppMenusAsked) void {
        const app: *App = @ptrCast(@alignCast(context));
        if (comptime @hasDecl(platform.Window, "set_menus")) app.window.set_menus(asked);
    }

    fn press_title_bar_twice(context: *anyopaque, which: WindowIndex) void {
        const app: *App = @ptrCast(@alignCast(context));
        if (comptime has_title_bars) app.window.press_title_bar_twice(which);
    }

    fn keep_window(context: *anyopaque, which: WindowIndex) void {
        const app: *App = @ptrCast(@alignCast(context));
        // It is about to end, and then whoever waits hears that instead.
        if (app.loop.closing) return;
        if (comptime @hasDecl(platform.Window, "keep_window")) app.window.keep_window(which);
    }

    fn paint_window(context: *anyopaque, which: WindowIndex) bool {
        const app: *App = @ptrCast(@alignCast(context));
        return app.loop.ask_picture(which);
    }

    fn hide_window(context: *anyopaque, which: WindowIndex) void {
        const app: *App = @ptrCast(@alignCast(context));
        if (comptime @hasDecl(platform.Window, "hide_window")) app.window.hide_window(which);
        app.queue.leave_window(which);
    }

    const has_title_bars = @hasDecl(platform.Window, "press_title_bar_twice");

    fn hear(context: *anyopaque, hearing: stdx.Hearing) void {
        const app: *App = @ptrCast(@alignCast(context));
        if (comptime @hasField(platform.Window, "hearing")) app.window.hearing = hearing;
    }

    /// One at a time: whoever asks again before it is done is not heard.
    fn ask(context: *anyopaque, asked: platform.Asked) void {
        const app: *App = @ptrCast(@alignCast(context));
        if (app.queue.has_asked()) return;
        app.queue.push(0, .{ .asked = asked });
        app.window.wake();
    }

    fn raise_window(context: *anyopaque, which: WindowIndex, word: [:0]const u8) void {
        const app: *App = @ptrCast(@alignCast(context));
        app.window.raise(which, word);
    }

    fn name_window(context: *anyopaque, which: WindowIndex) []const u8 {
        const app: *App = @ptrCast(@alignCast(context));
        return app.window.name_of(which);
    }

    /// The target goes before its surface, and its glyphs stay for the next time.
    fn release_window(context: *anyopaque, which: WindowIndex) void {
        const app: *App = @ptrCast(@alignCast(context));
        const other = &app.others[which.index() - 1].?;
        const target = &(other.target orelse return);
        other.glyphs = target.detach();
        other.target = null;
        app.window.close_window(which);
    }

    pub fn close(app: *App) void {
        app.loop.closing = true;
    }
};

test "runtime: an app may name every error, on any system" {
    const names = struct {
        fn of_init(result: @typeInfo(@TypeOf(App.init)).@"fn".return_type.?) []const u8 {
            return if (result) |_| "" else |failure| switch (failure) {
                error.NoDesktop, error.WindowRefused, error.ConnectionLost => "desktop",
                error.LayerShellMissing, error.OutputMissing => "layer",
                error.OutOfMemory => "memory",
            };
        }

        fn of_run(result: @typeInfo(@TypeOf(App.run)).@"fn".return_type.?) []const u8 {
            return if (result) |_| "" else |failure| switch (failure) {
                error.NoGraphics, error.DeviceLost => "graphics",
                error.ConnectionLost => "desktop",
                error.ClockUnavailable => "clock",
                error.OutOfMemory => "memory",
            };
        }
    };
    try std.testing.expectEqualStrings("desktop", names.of_init(error.NoDesktop));
    try std.testing.expectEqualStrings("graphics", names.of_run(error.NoGraphics));
}

test {
    _ = @import("answering_test.zig");
    _ = @import("app_desktop_test.zig");
    _ = @import("app_errors.zig");
    _ = @import("app_keyboard_test.zig");
    _ = @import("app_ui.zig");
    _ = @import("atspi/answers.zig");
    _ = @import("atspi/field_text.zig");
    _ = @import("atspi/names.zig");
    _ = @import("atspi/news.zig");
    _ = @import("headless_app.zig");
    _ = @import("loop.zig");
    _ = @import("area_test.zig");
    _ = @import("painting_test.zig");
    _ = @import("limits_test.zig");
    _ = @import("past_edge_test.zig");
    _ = @import("text_keys_test.zig");
    _ = @import("chord_test.zig");
    _ = @import("controls_test.zig");
    _ = @import("narrow_controls_test.zig");
    _ = @import("dialog_test.zig");
    _ = @import("cut_lines_test.zig");
    _ = @import("drawings_test.zig");
    _ = @import("empty_field_test.zig");
    _ = @import("kept_shapes.zig");
    _ = @import("drop_test.zig");
    _ = @import("everywhere_test.zig");
    _ = @import("inside_test.zig");
    _ = @import("bars_test.zig");
    _ = @import("menus_test.zig");
    _ = @import("styles_test.zig");
    _ = @import("field_test.zig");
    _ = @import("image_app.zig");
    _ = @import("images_test.zig");
    _ = @import("ink.zig");
    _ = @import("resized_test.zig");
    _ = @import("source_lines.zig");
    _ = @import("measure_test.zig");
    _ = @import("keys_test.zig");
    _ = @import("outside_test.zig");
    _ = @import("person_test.zig");
    _ = @import("pinch_test.zig");
    _ = @import("promises_test.zig");
    _ = @import("push_test.zig");
    _ = @import("video_test.zig");
    _ = @import("struck_test.zig");
    _ = @import("swipe_test.zig");
    _ = @import("surroundings_test.zig");
    _ = @import("reading_test.zig");
    _ = @import("recording_test.zig");
    _ = @import("written.zig");
    _ = @import("text_test.zig");
    _ = @import("touch_test.zig");
    _ = @import("finger_nested_test.zig");
    _ = @import("gone_test.zig");
    _ = @import("letter_in_place_test.zig");
    _ = @import("low_window_test.zig");
    _ = @import("aspect_test.zig");
    _ = @import("wide_letter_test.zig");
    _ = @import("title_bar_test.zig");
    _ = @import("alerts_test.zig");
    _ = @import("atspi/answers_test.zig");
    _ = @import("ui_test.zig");
    _ = @import("windows_test.zig");
    // It asks objects that only a Mac has.
    if (comptime builtin.os.tag.isDarwin()) {
        _ = @import("mac_fonts_test.zig");
        _ = @import("voice_over_test.zig");
    }
}
