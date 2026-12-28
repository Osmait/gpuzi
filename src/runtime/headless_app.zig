//! An app without a screen, for testing apps: the window is a script of what a person does, and
//! the frames are kept instead of drawn. Everything in between is the same code.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const Frame = @import("loop.zig").Frame;
const OpenError = @import("loop.zig").OpenError;
const WindowOptions = @import("loop.zig").WindowOptions;
const InputEvent = @import("loop.zig").InputEvent;
const Loop = @import("loop.zig").Loop;
const Pace = @import("loop.zig").Pace;
const Loaded = @import("recording.zig").Loaded;
const Reaction = @import("loop.zig").Reaction;
const Recording = @import("recording.zig").Recording;
const ReplayWindow = @import("replay_window.zig").ReplayWindow;
const ShownScene = @import("gpu").ShownScene;
const View = @import("loop.zig").View;
const Wish = @import("loop.zig").Wish;
const to_pixels = @import("loop.zig").to_pixels;
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

const windows_max = platform.windows_max;

pub const HeadlessApp = struct {
    queue: platform.EventQueue,
    content: ShownScene,
    target: gpu.Recorder,
    geometry: platform.Geometry,
    /// The windows after the first one, each with what it shows (ADR 0041).
    others: [windows_max - 1]?Other = @splat(null),
    /// The window shows what floats in popups, as a compositor would.
    has_popups: bool,
    pace: Pace,
    /// How many popups the last run opened.
    popups_opened: u32 = 0,
    /// Where the views of the system are in the first window, at the end of the last run.
    native_views: stdx.NativeViewsShown = @splat(null),
    clipboard_memory: platform.ClipboardMemory,
    /// Nobody else has it, and it stays from one run to the next.
    kept: platform.MemoryClipboard = .{ .queue = undefined, .memory = undefined },
    /// Frames shown in all the runs.
    frame_count: u32 = 0,
    /// Those that changed nothing and never got there, of all the windows.
    same_count: u32 = 0,
    /// The same for each window.
    frames_in: [windows_max]u32 = @splat(0),
    /// Gets all that the app hears in each run. The last one is forgotten.
    recording: ?*Recording = null,
    /// What an input method would know at the end of the last run.
    writing: ?platform.Writing = null,
    /// What a maximized window measures.
    screen: platform.Size,
    /// What the app asked for its windows in the last run, in order. The rest was not kept.
    commands: [commands_max]Asked = undefined,
    /// What they say of a title.
    command_titles: [commands_max]stdx.WindowTitle = undefined,
    command_count: u32 = 0,

    /// What a Mac would show, for a test that looks at it or asks what can be chosen now.
    menus: ?stdx.AppMenusAsked = null,
    /// How many times the app said that it keeps each window that somebody wanted closed.
    kept_windows: [windows_max]u32 = @splat(0),
    /// The last window that was brought to the front, with the word of the desktop.
    raised: ?Raised = null,
    /// The windows that the app put away and has not brought back, at the end of the last run.
    hidden_windows: [windows_max]bool = @splat(false),
    /// Of the app that ran last.
    sources: ?*platform.Sources = null,

    pub const Asked = struct { window: WindowIndex, what: stdx.WindowCommand };
    pub const Raised = struct { window: WindowIndex, word: [:0]const u8 };
    const commands_max = 16;

    pub const Options = struct {
        size: platform.Size = .{ .width = 900, .height = 600 },
        /// In parts of 120, as the desktop says it: 180 is one and a half.
        scale_120: u32 = 120,
        /// The app never has more than its own `Ui.Options.limits.primitives`. One that asks for
        /// more than this says it here too.
        primitives_max: u32 = 32_768,
        /// The letters and the pictures that are kept drawn, as in `App.Options.limits.glyphs`.
        /// Each window has its own.
        glyphs: gpu.Glyphs.Limits = .{},
        /// The longest text that can be copied or pasted.
        clipboard_bytes_max: u32 = 1 << 20,
        clipboard_picture_bytes_max: u32 = 0,
        drop_bytes_max: u32 = 4 << 10,
        has_popups: bool = false,
        /// How many windows the app may have, the others with `other_size`.
        windows: u8 = 1,
        /// How many of them are open from the start, besides the first one. Null for all.
        open_at_start: ?u8 = null,
        other_size: platform.Size = .{ .width = 320, .height = 240 },
        screen: platform.Size = .{ .width = 1_920, .height = 1_080 },
        pace: Pace = .{},
        /// Without it the app has its own title bar, as in GNOME.
        has_title_bars: bool = true,
    };

    /// A window after the first one.
    pub const Other = struct {
        content: ShownScene,
        target: gpu.Recorder,
        geometry: platform.Geometry,
        /// Until the user closes it. Then it stays closed in the next runs.
        is_open: bool = true,

        fn init(
            allocator: std.mem.Allocator,
            geometry: platform.Geometry,
            primitives_max: u32,
            glyphs: gpu.Glyphs.Limits,
        ) !Other {
            var content: ShownScene = try .init(allocator, primitives_max);
            errdefer content.deinit(allocator);
            return .{
                .content = content,
                .target = try .init(allocator, to_pixels(geometry), primitives_max, glyphs),
                .geometry = geometry,
            };
        }

        fn deinit(other: *Other, allocator: std.mem.Allocator) void {
            other.target.deinit(allocator);
            other.content.deinit(allocator);
        }

        fn part(other: *Other) Loop(platform.HeadlessWindow, gpu.Recorder).Part {
            return .{
                .target = &other.target,
                .content = &other.content,
                .background = .transparent,
                .geometry = other.geometry,
            };
        }
    };

    /// For the next run too.
    fn keep_size(app: *HeadlessApp, which: WindowIndex, size: platform.Size) void {
        const geometry = if (which == .main)
            &app.geometry
        else
            &app.others[which.index() - 1].?.geometry;
        geometry.size = size;
    }

    fn size_of_layer(layer: stdx.Layer, screen: platform.Size) platform.Size {
        return .{
            .width = if (layer.size.width > 0) layer.size.width else screen.width,
            .height = if (layer.size.height > 0) layer.size.height else screen.height,
        };
    }

    /// Opens and closes the other windows while a run lasts.
    fn Driver(comptime Window: type) type {
        return struct {
            const Self = @This();
            const RunLoop = Loop(Window, gpu.Recorder);

            app: *HeadlessApp,
            loop: *RunLoop,
            /// The size of each window before it was as large as the screen.
            free: [windows_max]?platform.Size = @splat(null),

            fn open(
                context: *anyopaque,
                which: WindowIndex,
                options: WindowOptions,
            ) OpenError!void {
                const driver: *Self = @ptrCast(@alignCast(context));
                const app = driver.app;
                if (which == .main or which.index() >= windows_max) return error.OpenFailed;
                const other = &(app.others[which.index() - 1] orelse return error.OpenFailed);
                if (other.is_open) return error.WindowOpen;
                platform.require_size(options.size, options.layer);
                other.is_open = true;
                other.geometry = app.geometry;
                other.geometry.size = options.size;
                if (options.layer) |layer| other.geometry.size = size_of_layer(layer, app.screen);
                other.target.resize(to_pixels(other.geometry));
                app.queue.push_in(driver.loop.now_ns, which, .{ .geometry = other.geometry });
                driver.loop.open(which, .{
                    .target = &other.target,
                    .content = &other.content,
                    .background = .transparent,
                    .geometry = other.geometry,
                });
            }

            fn close(context: *anyopaque, which: WindowIndex) void {
                const driver: *Self = @ptrCast(@alignCast(context));
                if (which == .main) {
                    driver.loop.closing = true;
                    driver.loop.runs_again = false;
                } else if (driver.loop.is_open(which)) driver.loop.close(which);
            }

            /// There is nobody else to say it to.
            fn name(_: *anyopaque, _: WindowIndex) []const u8 {
                return "";
            }

            fn raise(context: *anyopaque, which: WindowIndex, word: [:0]const u8) void {
                const driver: *Self = @ptrCast(@alignCast(context));
                driver.app.raised = .{ .window = which, .word = word };
                driver.show(which, true);
            }

            fn hide(context: *anyopaque, which: WindowIndex) void {
                const driver: *Self = @ptrCast(@alignCast(context));
                driver.show(which, false);
            }

            fn show(driver: *Self, which: WindowIndex, is_shown: bool) void {
                const app = driver.app;
                const part = &(driver.loop.parts[which.index()] orelse return);
                if (app.hidden_windows[which.index()] == !is_shown) return;
                app.hidden_windows[which.index()] = !is_shown;
                // What the desktop did is in the recording.
                if (Window == ReplayWindow) return;
                var geometry = part.geometry;
                geometry.state.is_hidden = !is_shown;
                app.queue.push_in(driver.loop.now_ns, which, .{ .geometry = geometry });
            }

            fn paint(context: *anyopaque, which: WindowIndex) bool {
                const driver: *Self = @ptrCast(@alignCast(context));
                return driver.loop.ask_picture(which);
            }

            fn keep(context: *anyopaque, which: WindowIndex) void {
                const driver: *Self = @ptrCast(@alignCast(context));
                driver.app.kept_windows[which.index()] += 1;
            }

            fn set_menus(context: *anyopaque, asked: stdx.AppMenusAsked) void {
                const driver: *Self = @ptrCast(@alignCast(context));
                driver.app.menus = asked;
            }

            /// As a desktop that does everything that it is asked for.
            fn control(context: *anyopaque, which: WindowIndex, command: stdx.WindowCommand) void {
                const driver: *Self = @ptrCast(@alignCast(context));
                const app = driver.app;
                if (app.command_count < commands_max) {
                    const asked = &app.commands[app.command_count];
                    asked.* = .{ .window = which, .what = command };
                    if (command == .title) {
                        const title = &app.command_titles[app.command_count];
                        title.* = .of(command.title);
                        asked.what.title = title.slice();
                    }
                    app.command_count += 1;
                }
                // What the desktop did is in the recording.
                if (Window == ReplayWindow) return;
                const part = &(driver.loop.parts[which.index()] orelse return);
                const now_ns = driver.loop.now_ns;
                var geometry = part.geometry;
                switch (command) {
                    .close => return app.queue.push_in(now_ns, which, .close_requested),
                    .size => |size| if (driver.free[which.index()]) |*free| {
                        free.* = size;
                        return;
                    } else {
                        geometry.size = size;
                        app.keep_size(which, size);
                    },
                    // A side of zero reaches from edge to edge.
                    .layer => |layer| {
                        geometry.size = size_of_layer(layer, app.screen);
                        app.keep_size(which, geometry.size);
                    },
                    .maximize => |is_on| geometry.state.is_maximized = is_on,
                    .full_screen => |is_on| geometry.state.is_full_screen = is_on,
                    else => return,
                }
                const state = &geometry.state;
                const is_large = state.is_maximized or state.is_full_screen;
                const free = driver.free[which.index()] orelse geometry.size;
                driver.free[which.index()] = if (is_large) free else null;
                geometry.size = if (is_large) app.screen else free;
                state.has_own_edges = !state.has_title_bar and !is_large;
                app.queue.push_in(now_ns, which, .{ .geometry = geometry });
            }

            /// Its target stays, for when it opens again.
            fn closed(context: *anyopaque, which: WindowIndex) void {
                const driver: *Self = @ptrCast(@alignCast(context));
                driver.app.others[which.index() - 1].?.is_open = false;
            }
        };
    }

    pub fn init(allocator: std.mem.Allocator, options: Options) !HeadlessApp {
        assert(options.windows >= 1);
        assert(options.windows <= windows_max);
        stdx.check_limits("HeadlessApp.Options.glyphs", options.glyphs, gpu.glyph_limit_rules);
        const geometry: platform.Geometry = .{
            .size = options.size,
            .scale_120 = options.scale_120,
            .state = .{
                .has_title_bar = options.has_title_bars,
                .has_own_edges = !options.has_title_bars,
            },
        };
        var queue: platform.EventQueue = try .init(allocator, 1_024);
        errdefer queue.deinit(allocator);
        var content: ShownScene = try .init(allocator, options.primitives_max);
        errdefer content.deinit(allocator);
        var clipboard_memory: platform.ClipboardMemory =
            try .init(allocator, .{
                .text_bytes_max = options.clipboard_bytes_max,
                .picture_bytes_max = options.clipboard_picture_bytes_max,
                .drop_bytes_max = options.drop_bytes_max,
            });
        errdefer clipboard_memory.deinit(allocator);
        queue.want(.{ .windows = options.windows });
        const size = to_pixels(geometry);
        const primitives_max = options.primitives_max;
        var target: gpu.Recorder = try .init(allocator, size, primitives_max, options.glyphs);
        errdefer target.deinit(allocator);
        var others: [windows_max - 1]?Other = @splat(null);
        errdefer for (&others) |*other| if (other.*) |*some| some.deinit(allocator);
        const open_count = options.open_at_start orelse options.windows - 1;
        assert(open_count < options.windows);
        for (others[0 .. options.windows - 1], 0..) |*other, index| {
            other.* = try .init(allocator, .{
                .size = options.other_size,
                .scale_120 = options.scale_120,
                .state = geometry.state,
            }, options.primitives_max, options.glyphs);
            other.*.?.is_open = index < open_count;
        }
        return .{
            .queue = queue,
            .content = content,
            .target = target,
            .geometry = geometry,
            .others = others,
            .has_popups = options.has_popups,
            .pace = options.pace,
            .screen = options.screen,
            .clipboard_memory = clipboard_memory,
        };
    }

    pub fn deinit(app: *HeadlessApp, allocator: std.mem.Allocator) void {
        for (&app.others) |*other| if (other.*) |*some| some.deinit(allocator);
        app.clipboard_memory.deinit(allocator);
        app.target.deinit(allocator);
        app.content.deinit(allocator);
        app.queue.deinit(allocator);
        app.* = undefined;
    }

    /// To copy and paste, as in a real window. The app must not move afterwards.
    pub fn clipboard(app: *HeadlessApp) platform.Clipboard {
        app.kept.queue = &app.queue;
        app.kept.memory = &app.clipboard_memory;
        return app.kept.access();
    }

    /// The text that another program would paste now. Empty when nothing was copied.
    pub fn copied(app: *const HeadlessApp) []const u8 {
        const kept = app.kept.kept.get(.clipboard);
        return if (kept.kind == .text) kept.bytes else "";
    }

    /// Does what the script says and closes the window. The app may run again after it.
    pub fn run(app: *HeadlessApp, view: View, script: []const platform.Moment) !void {
        app.start(view);
        var window: platform.HeadlessWindow = undefined;
        try window.init(&app.queue, .{
            .geometry = app.geometry,
            .script = script,
            .has_popups = app.has_popups,
        });
        defer window.deinit();
        // Each other window says its size first too.
        for (app.others, 1..) |other, index| {
            const some = other orelse continue;
            if (!some.is_open) continue;
            app.queue.push_in(0, .of(index), .{ .geometry = some.geometry });
        }
        try app.drive(view, &window);
        app.writing = window.writing;
        app.popups_opened = window.popups_opened;
        app.native_views = window.native_views;
    }

    /// Does again what was recorded, in an app that is as that one was when it started. The time
    /// is the one of the recording too.
    pub fn replay(app: *HeadlessApp, view: View, loaded: Loaded) !void {
        app.start(view);
        app.geometry = loaded.geometry;
        app.target.resize(to_pixels(loaded.geometry));
        defer app.target.is_busy = false;
        var window: ReplayWindow = .init(&app.queue, &app.target, loaded);
        try app.drive(view, &window);
    }

    fn start(app: *HeadlessApp, view: View) void {
        if (view.start) |tell| tell(view.context, app.clipboard());
        // Another window: nothing waits for it and nothing is held.
        while (app.queue.pop()) |_| {}
        app.queue.state = .{};
        app.command_count = 0;
        app.hidden_windows = @splat(false);
        app.sources = view.sources;
    }

    /// What the app shows in the tray now. Null when it shows nothing, and before the first run.
    pub fn tray(app: *const HeadlessApp) ?stdx.Tray {
        const sources = app.sources orelse return null;
        const desktop = if (sources.desktop) |*some| some else return null;
        return desktop.shown_tray();
    }

    /// The shortcuts that the app asked to hear in any app the last time.
    pub fn global_shortcuts(app: *const HeadlessApp) []const stdx.GlobalShortcut {
        const sources = app.sources orelse return &.{};
        const desktop = if (sources.desktop) |*some| some else return &.{};
        return desktop.asked_shortcuts();
    }

    fn drive(app: *HeadlessApp, view: View, window: anytype) !void {
        const Window = @TypeOf(window.*);
        const RunLoop = Loop(Window, gpu.Recorder);
        var loop: RunLoop = .init(.{
            .window = window,
            .queue = &app.queue,
            .target = &app.target,
            .content = &app.content,
            .background = .transparent,
            .geometry = app.geometry,
            .recording = app.recording,
            .pace = app.pace,
        });
        for (&app.others, 1..) |*other, index| if (other.*) |*some| {
            if (!some.is_open) continue;
            loop.open(.of(index), some.part());
        };
        var driver: Driver(Window) = .{ .app = app, .loop = &loop };
        // A script closes the window when it ends, and only the app says that it is over.
        loop.runs_again = true;
        loop.closer = .{ .context = &driver, .close = &Driver(Window).closed };
        if (view.windows) |tell| tell(view.context, .{
            .context = &driver,
            .open = &Driver(Window).open,
            .close = &Driver(Window).close,
            .control = &Driver(Window).control,
            .raise = &Driver(Window).raise,
            .name = &Driver(Window).name,
            .set_menus = &Driver(Window).set_menus,
            .keep = &Driver(Window).keep,
            .hide = &Driver(Window).hide,
            .paint = &Driver(Window).paint,
        });
        try loop.run(view);
        for (&app.others, loop.parts[1..]) |*other, part| if (other.*) |*some| {
            if (part == null) some.is_open = false;
        };
        app.frame_count += window.commit_count;
        app.same_count += loop.same_count;
        if (@hasField(@TypeOf(window.*), "commit_counts")) {
            for (&app.frames_in, window.commit_counts) |*total, count| total.* += count;
        } else app.frames_in[0] += window.commit_count;
    }

    /// What the last frame shows, in pixels and in the order in which it is painted.
    pub fn shown(app: *const HeadlessApp) []const scene.Primitive {
        return app.target.items();
    }

    /// The same for another window.
    pub fn shown_in(app: *const HeadlessApp, window: WindowIndex) []const scene.Primitive {
        if (window == .main) return app.shown();
        return app.others[window.index() - 1].?.target.items();
    }
};

/// Copies with a key and pastes with another one.
const Copier = struct {
    clipboard: platform.Clipboard,
    pasted: [8]u8 = undefined,
    pasted_size: u32 = 0,
    draw_count: u32 = 0,

    const copy_key: platform.Key = @fromBackingInt(46);
    const paste_key: platform.Key = @fromBackingInt(47);

    fn draw(context: *anyopaque, _: Frame, _: *scene.Scene) error{SceneFull}!Wish {
        const copier: *Copier = @ptrCast(@alignCast(context));
        copier.draw_count += 1;
        return .rest;
    }

    fn receive(context: *anyopaque, event: InputEvent) Reaction {
        const copier: *Copier = @ptrCast(@alignCast(context));
        if (event.input != .key_pressed) return .same;
        const key = event.input.key_pressed.key;
        if (key == copy_key) copier.clipboard.write(.clipboard, "copied") catch unreachable;
        if (key == paste_key) stdx.assert(copier.clipboard.read(.clipboard));
        return .same;
    }

    fn paste(context: *anyopaque, answer: platform.ClipboardAnswer) Reaction {
        const copier: *Copier = @ptrCast(@alignCast(context));
        const text = answer.result.text;
        @memcpy(copier.pasted[0..text.len], text);
        copier.pasted_size = @intCast(text.len);
        return .changed;
    }
};

test "headless app: what is copied in one run is pasted in the next one, and drawn" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{
        .primitives_max = 1,
        .clipboard_bytes_max = 8,
    });
    defer app.deinit(allocator);
    var copier: Copier = .{ .clipboard = app.clipboard() };
    for ([_]platform.Key{ Copier.copy_key, Copier.paste_key }) |key| {
        const press: platform.Input = .{ .key_pressed = .{ .key = key } };
        try app.run(.{
            .context = &copier,
            .draw = &Copier.draw,
            .input = &Copier.receive,
            .clipboard = &Copier.paste,
        }, &.{
            .{ .time_ns = 1 },
            .{ .time_ns = 2, .event = .{ .input = .focus_gained } },
            .{ .time_ns = 3, .event = .{ .input = press } },
            .{ .time_ns = 4, .event = .{ .input = .focus_lost } },
            .{ .time_ns = 5 },
            .{ .time_ns = 6 },
        });
    }
    try std.testing.expectEqualStrings("copied", copier.pasted[0..copier.pasted_size]);
    // One for each run, and one for what was pasted.
    try std.testing.expectEqual(3, copier.draw_count);
}
