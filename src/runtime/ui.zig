//! An app made of entities: joins the store, the retained tree and the loop.
//!
//! A click is resolved against the frame that the user is looking at, which is the last one that
//! the compositor took (A3). What its handler changes is described again in the next frame, and
//! when nothing changed there is no frame (A4).

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const gpu = @import("gpu");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const platform = @import("platform");
const AppFonts = @import("app_fonts.zig").AppFonts;
const FontOptions = @import("app_fonts.zig").Options;
const ink = @import("ink.zig");
const KeptInk = @import("kept_ink.zig").KeptInk;
const answering = @import("answering.zig");
const AppDesktop = @import("app_desktop.zig").AppDesktop;
const AppKeyboard = @import("app_keyboard.zig").AppKeyboard;
const AppWindow = @import("app_window.zig").AppWindow;
const Finger = @import("finger.zig").Finger;
const Gesture = @import("gesture.zig").Gesture;
const loop_zig = @import("loop.zig");
const Room = @import("screen_reader.zig").Room;
const services = @import("ui_services.zig");
const ScreenReader = @import("screen_reader.zig").ScreenReader;
const Seen = @import("atspi/answers.zig").Seen;
const Drawings = @import("drawings.zig").Drawings;
const helpers_most = @import("shape_crew.zig").helpers_most;
const Images = @import("images.zig").Images;
const images_zig = @import("images.zig");
const text = @import("text");
const Inspector = @import("inspector.zig").Inspector;
const ui_input = @import("ui_input.zig");
const Reload = @import("reload.zig").Reload;
const WindowIndex = stdx.WindowIndex;
const ChannelIndex = platform.ChannelIndex;
const InputEvent = loop_zig.InputEvent;
const Reaction = loop_zig.Reaction;
const View = loop_zig.View;
const Wish = loop_zig.Wish;
const assert = stdx.assert;

const windows_max = platform.windows_max;

pub const ScreenHearer = @import("app_desktop.zig").ScreenHearer;

pub const Ui = struct {
    store: core.Store,
    /// Those that `Options.windows` reserved. The first one is the app.
    windows: []AppWindow,
    /// Null in an app that writes nothing.
    fonts: ?*AppFonts,
    images: Images,
    videos: gpu.Videos,
    /// The ones that changed since somebody looked which windows show them.
    videos_changed: gpu.VideoSet = .empty,
    native_views: stdx.NativeViews = .{},
    native_views_changed: bool = false,
    /// For who writes the app. Null in a build that did not ask for it.
    inspector: ?*Inspector = null,
    /// The library whose code takes the place of the one that runs. Null without it.
    reload: ?Reload = null,
    drawings: Drawings,
    on_refusal: *const fn (core.FrameRefusal) void,
    /// The window of what is being handled now.
    at: WindowIndex = .main,
    /// The window with the focus, as the last input said.
    focus_window: WindowIndex = .main,
    /// Which windows the last reaction changed, one bit each.
    changed_windows: loop_zig.WindowSet = 0,
    /// What opens and closes the other windows, from whoever runs the app.
    opener: ?loop_zig.Opener = null,
    /// What the app hears besides its window. Its functions open and close the channels here.
    sources: platform.Sources,
    /// Who hears each channel and the time of day.
    listeners: [platform.channels_max]?core.HandlerOf(platform.ChannelNews) = @splat(null),
    time_listener: ?core.HandlerOf(u64) = null,
    /// Who hears what the desktop says, and what was asked of it.
    desktop: AppDesktop = .{},
    /// Somebody wrote since the pointer moved, and the app wants it out of the way.
    hides_pointer: bool,
    is_pointer_hidden: bool = false,
    keyboard: AppKeyboard = .{},
    gesture: Gesture = .{},
    /// The first key of a shortcut of two, while the second one is waited for.
    chord: ?AppKeyboard.Chord = null,
    clipboard: ?platform.Clipboard = null,
    /// Who would take what is dragged from another program now, and in which window.
    aimed: ?core.DropTarget = null,
    aimed_window: WindowIndex = .main,
    /// That window closed, and who is aimed at has to hear that nothing is over it.
    is_aim_lost: bool = false,
    /// A window closed in the middle of a pinch or a swipe, and who hears it has not heard of the
    /// end.
    are_fingers_lost: bool = false,
    /// From where somebody asked for what was copied. The answer comes later.
    pasted_in: WindowIndex = .main,
    /// The windows that closed since the pointer was in them. Nobody says that it left those.
    lost_pointers: std.StaticBitSet(windows_max) = .empty,
    /// The one on the screen, and what it is doing.
    finger: Finger = .{},
    /// Who hears how hard the trackpad is pressed, until it is not.
    is_running: bool = false,
    pushed: ?core.ElementId = null,
    /// What that one was told last, to say that it is over also when it is gone.
    push_heard: ?core.Heard(core.Pushed) = null,
    pushed_window: WindowIndex = .main,
    /// That window closed, and who hears it has not heard that it is over.
    is_push_lost: bool = false,
    /// Null when no screen reader may read the app.
    reader: ?ScreenReader,
    /// The window that has the focus now, if one of them has it.
    active: ?WindowIndex = null,

    pub const Options = struct {
        /// Every type of entity with how many may live at the same time.
        entities: []const core.Kind,
        /// How many entities there may be comes from the list above.
        limits: core.FrameLimits = .{},
        /// Null for an app without texts, which then starts faster.
        fonts: ?FontOptions = .{},
        /// How many images, and how large, `load_image` may keep. None by default.
        images: Images.Limits = .{},
        /// The largest frame of each video that `show_video` copies. None by default.
        videos: gpu.Videos.Rooms = @splat(null),
        /// What the numbers of the colors of the app are. With `.display_p3` they are purer than
        /// those of sRGB. Files, emoji and videos are shown as they are, and a color that is known
        /// in sRGB is `Color.from_srgb`. Where the desktop knows nothing of it, all is turned into
        /// sRGB.
        colors: stdx.Colors = .srgb,
        /// For what is drawn with `Builder.open_drawing`.
        drawings: Drawings.Limits = .{},
        /// The time of day and other programs, for an app that asks for them.
        sources: platform.Sources.Options = .{},
        /// From `core.shortcuts`. When several have the same keys, the first one that somebody
        /// answers.
        shortcuts: []const core.Shortcut = &.{},
        /// How many of them the app may have when it changes them with `Context.set_shortcuts`.
        /// Zero for one that never does. A key that a person leaves without anything to do counts
        /// too.
        shortcuts_max: u32 = 0,
        /// The pointer goes away while somebody writes, until it moves.
        hides_pointer: bool = false,
        /// Called when a change does not fit. The window stays as it was, or without the images and
        /// drawings that did not fit at the scale of its screen.
        on_refusal: *const fn (core.FrameRefusal) void = &complain,
        /// How many windows the app may have open at once, each with a frame of these limits.
        windows: u8 = 1,
        /// Ctrl+Shift+I shows which line of the code made what is under the pointer. Only in a
        /// debug build unless the app says something else. It needs `fonts`.
        inspector: ?Inspector.Options = if (builtin.mode == .debug) .{} else null,
        /// Loads the views of the app again each time that they are compiled, with the window open
        /// and its state in it. Only a debug build does it. It takes one of the channels.
        reload: ?Reload.Options = null,
    };

    pub const Error = AppFonts.Error || platform.Sources.Error;

    pub const turn_to = answering.turn_to;
    pub const is_stopped = answering.is_stopped;

    /// Reserves everything. Nothing is reserved later.
    pub fn init(allocator: std.mem.Allocator, options: Options) Error!Ui {
        const has_inspector = options.inspector != null and options.fonts != null;
        const kinds = try std.mem.concat(allocator, core.Kind, &.{
            options.entities,
            if (has_inspector) &.{Inspector.kind} else &.{},
        });
        // The store keeps what it needs of them.
        defer stdx.release(allocator, kinds);
        var store: core.Store = try .init(allocator, kinds);
        errdefer store.deinit(allocator);
        try store.reserve_shortcuts(allocator, options.shortcuts_max);
        store.shortcuts = options.shortcuts;
        var limits = options.limits;
        limits.entities = 0;
        for (kinds) |kind| limits.entities += kind.entities_max;
        check_options(&options);
        var pages: platform.SmallPages = .{ .inner = allocator };
        const small = pages.allocator();
        const windows = try stdx.reserve(allocator, AppWindow, options.windows);
        errdefer stdx.release(allocator, windows);
        var windows_ready: usize = 0;
        errdefer for (windows[0..windows_ready]) |*window| window.deinit(allocator);
        for (windows, 0..) |*window, index| {
            window.* = try .init(small, .of(index), limits);
            windows_ready += 1;
        }
        const reload = wanted_reload(&options);
        var sources = try create_sources(allocator, &options, reload != null);
        errdefer sources.deinit(allocator);
        var images: Images = try .init(allocator, options.images);
        images.colors = options.colors;
        errdefer images.deinit(allocator);
        var videos: gpu.Videos = try .init(allocator, options.videos);
        errdefer videos.deinit(allocator);
        var drawings: Drawings = try .init(allocator, options.drawings);
        errdefer drawings.deinit(allocator);
        const room: Room = .{ .windows = options.windows, .nodes = limits.nodes };
        var reader = if (sources.voice != null) try ScreenReader.init(allocator, room) else null;
        errdefer if (reader) |*some| some.deinit(allocator);
        const fonts = if (options.fonts) |wanted| try create_fonts(allocator, wanted) else null;
        if (fonts) |some| some.composer.fonts.colors = options.colors;
        if (fonts) |some| for (windows) |*window| {
            window.frame.text_maker = some.text_maker();
        };
        errdefer if (fonts) |some| {
            some.deinit(allocator);
            allocator.destroy(some);
        };
        const inspector: ?*Inspector = if (has_inspector)
            try .make(allocator, options.inspector.?, &store, limits)
        else
            null;
        return .{
            .inspector = inspector,
            .reload = reload,
            .store = store,
            .windows = windows,
            .fonts = fonts,
            .images = images,
            .videos = videos,
            .drawings = drawings,
            .sources = sources,
            .reader = reader,
            .hides_pointer = options.hides_pointer,
            .on_refusal = options.on_refusal,
        };
    }

    /// Nothing is made smaller or larger in silence: the app says it right, before any window.
    fn check_options(options: *const Options) void {
        const of = "Ui.Options";
        stdx.check_limits(of, .{ .windows = options.windows }, .{
            .windows = stdx.LimitRule{ .most = windows_max },
        });
        stdx.check_limits(of ++ ".limits", options.limits, core.frame_limit_rules);
        stdx.check_limits(of ++ ".images", options.images, images_zig.limit_rules);
        const strips_max = options.drawings.raster.strips_max;
        stdx.check_limits(of ++ ".drawings", options.drawings, .{
            .shapes_max = stdx.LimitRule{},
            // What was just worked out is always there.
            .strips_max = stdx.LimitRule{ .least = strips_max },
            .helpers = stdx.LimitRule{ .least = 0, .most = helpers_most },
            .ahead_words = stdx.LimitRule.any,
        });
        const raster = of ++ ".drawings.raster";
        stdx.check_limits(raster, options.drawings.raster, scene.strips.limit_rules);
        check_sources(&options.sources);
        const fonts = options.fonts orelse return;
        stdx.check_limits(of ++ ".fonts.limits", fonts.limits, text.composer_limit_rules);
        const inside = of ++ ".fonts.limits.fonts";
        stdx.check_limits(inside, fonts.limits.fonts, text.font_limit_rules);
    }

    fn check_sources(options: *const platform.Sources.Options) void {
        const of = "Ui.Options.sources";
        stdx.check_limits(of, .{ .channels = options.channels.len }, .{
            .channels = stdx.LimitRule{ .least = 0, .most = platform.channels_max },
        });
        const line_min = platform.LineBuffer.size_min;
        for (options.channels) |size| if (size < line_min) std.debug.panic(
            "a channel of `{s}.channels` cannot have {d} bytes: it takes {d} or more",
            .{ of, size, line_min },
        );
        const desktop = if (options.desktop) |*some| some else return;
        const shortcuts = .{ .global_shortcuts = desktop.global_shortcuts };
        stdx.check_limits(of ++ ".desktop", shortcuts, .{
            .global_shortcuts = stdx.LimitRule{ .least = 0, .most = stdx.GlobalShortcut.count_max },
        });
        stdx.check_limits(of ++ ".desktop.tray", desktop.tray orelse return, .{
            .entries_max = stdx.LimitRule.any,
            .text_bytes_max = stdx.LimitRule.any,
            .side_max = stdx.LimitRule{ .most = stdx.WindowIcon.side_max },
        });
    }

    fn create_fonts(allocator: std.mem.Allocator, options: FontOptions) Error!*AppFonts {
        const fonts = try allocator.create(AppFonts);
        errdefer allocator.destroy(fonts);
        try fonts.init(allocator, options);
        return fonts;
    }

    fn wanted_reload(options: *const Options) ?Reload {
        if (!core.can_reload) return null;
        const channel: ChannelIndex = .of(options.sources.channels.len);
        return .init(options.reload orelse return null, channel);
    }

    /// With one more channel for the code that is loaded again.
    fn create_sources(
        allocator: std.mem.Allocator,
        options: *const Options,
        has_reload: bool,
    ) platform.Sources.Error!platform.Sources {
        var asked = options.sources;
        asked.windows = options.windows;
        var sizes: [platform.channels_max]u32 = undefined;
        const own_count = asked.channels.len;
        if (has_reload) {
            if (own_count == sizes.len) @panic("loading code takes a channel, and all are used");
            @memcpy(sizes[0..own_count], asked.channels);
            sizes[own_count] = Reload.line_max;
            asked.channels = sizes[0 .. own_count + 1];
        }
        return .init(allocator, asked);
    }

    pub fn deinit(ui: *Ui, allocator: std.mem.Allocator) void {
        if (ui.inspector) |inspector| inspector.destroy(allocator, &ui.store);
        if (ui.reload) |*reload| reload.deinit(&ui.sources.channels);
        for (ui.windows) |*some| some.deinit(allocator);
        stdx.release(allocator, ui.windows);
        ui.images.deinit(allocator);
        ui.videos.deinit(allocator);
        ui.native_views.deinit();
        ui.drawings.deinit(allocator);
        if (ui.reader) |*reader| reader.deinit(allocator);
        if (ui.fonts) |fonts| {
            fonts.deinit(allocator);
            allocator.destroy(fonts);
        }
        ui.store.deinit(allocator);
        // Last, because the data of an entity may know it.
        ui.sources.deinit(allocator);
        ui.* = undefined;
    }

    /// Fills the first window with this entity.
    pub fn show(ui: *Ui, root: anytype) void {
        ui.frame_of(.main).set_root(root.view());
    }

    /// Fills another window with this entity, before the platform opens it.
    pub fn show_in(ui: *Ui, window: WindowIndex, root: anytype) void {
        ui.frame_of(window).set_root(root.view());
    }

    /// One that `Options.windows` reserved.
    pub fn window_at(ui: *Ui, window: WindowIndex) *AppWindow {
        ui.check_window(window);
        return &ui.windows[window.index()];
    }

    /// Whoever adds a window to an app and does not count it finds here what to change.
    fn check_window(ui: *const Ui, window: WindowIndex) void {
        if (window.index() < ui.windows.len) return;
        std.debug.panic("window {d} is not there: `Ui.Options.windows` is {d}, and it takes " ++
            "from 1 to {d}", .{ window.index(), ui.windows.len, windows_max });
    }

    /// Before any of them is done, also what the system would do without asking here.
    fn check_wish(ui: *const Ui, wish: *const core.WindowWish) void {
        ui.check_window(switch (wish.*) {
            .open => |open| open.window,
            .close, .keep, .hide, .raise => |window| window,
            .paint => |asked| asked.window,
            .command => |command| command.window orelse return,
        });
    }

    pub fn frame_of(ui: *Ui, window: WindowIndex) *core.Frame {
        return &ui.window_at(window).frame;
    }

    /// The window that is being handled now.
    pub fn window_here(ui: *Ui) *AppWindow {
        return ui.window_at(ui.at);
    }

    /// `handler` hears that the user closed this window, or that it could not open. It is not the
    /// first one, whose closing ends the app.
    pub fn hear_closed(ui: *Ui, window: WindowIndex, handler: core.Handler) void {
        assert(window != .main);
        ui.window_at(window).on_closed = handler;
    }

    /// `handler` is told when the user asks to close this window, which may be the first one. The
    /// window stays until the app closes it.
    pub fn hear_close(ui: *Ui, window: WindowIndex, handler: core.Handler) void {
        ui.window_at(window).on_close = handler;
    }

    /// The frame of the window that is being handled now.
    pub fn here(ui: *Ui) *core.Frame {
        return ui.frame_of(ui.at);
    }

    /// The window that shows a view: when several do, the one whose views are described, or else
    /// the one that is being handled. That one too when none does yet, as for a list that just
    /// opened there: it keeps the wish until it does.
    pub fn window_showing(ui: *Ui, view_handle: stdx.Handle) WindowIndex {
        if (ui.store.described_window) |described| {
            if (ui.shows(described.index, view_handle)) return described.index;
        }
        if (ui.shows(ui.at, view_handle)) return ui.at;
        for (0..ui.windows.len) |window| {
            if (ui.shows(.of(window), view_handle)) return .of(window);
        }
        return ui.at;
    }

    fn shows(ui: *Ui, window: WindowIndex, view_handle: stdx.Handle) bool {
        const some = ui.window_at(window);
        return some.now.is_shown and some.frame.tree.find_shown(view_handle) != null;
    }

    pub fn frame_showing(ui: *Ui, view_handle: stdx.Handle) *core.Frame {
        return ui.frame_of(ui.window_showing(view_handle));
    }

    /// Whoever closed it, another one may open in its place.
    fn forget_window(ui: *Ui, window: WindowIndex) void {
        assert(window != .main);
        // Who holds something there hears that it is over from `look`: this may be inside of a
        // handler, and what it asked is not done yet.
        if (ui.focus_window == window) ui.keyboard.lose(ui);
        if ((ui.gesture.window orelse ui.at) == window) ui.gesture.lose();
        ui.gesture.forget_presses(window);
        if (ui.at == window) ui.turn_to(.main);
        ui.window_at(window).close();
        ui.window_at(window).lose_picture();
        ui.lost_pointers.set(window.index());
        if (ui.aimed != null and ui.aimed_window == window) ui.is_aim_lost = true;
        const frame = &ui.window_at(window).frame;
        if (frame.pinching != null or frame.swipe.id != null) ui.are_fingers_lost = true;
        if (ui.pushed != null and ui.pushed_window == window) ui.is_push_lost = true;
        if (ui.pasted_in == window) ui.pasted_in = .main;
        ui.desktop.forget_window(window);
        if (ui.reader) |*reader| reader.forget_window(window);
        if (ui.inspector) |inspector| inspector.forget_window(window, &ui.store);
        if (ui.sources.desktop) |*desktop| desktop.forget(window);
        ui.is_news();
    }

    /// `handler` hears what arrives from this channel. The line is in `context.told()`.
    pub fn listen(
        ui: *Ui,
        channel: ChannelIndex,
        handler: core.HandlerOf(platform.ChannelNews),
    ) void {
        if (channel.index() >= ui.sources.channels.count) @panic("this channel is not in " ++
            "`Ui.Options.sources.channels`");
        ui.listeners[channel.index()] = handler;
    }

    /// `handler` is told when the minute changes, and once at the start, with the seconds since
    /// 1970 where the user is.
    pub fn hear_time(ui: *Ui, handler: core.HandlerOf(u64)) void {
        if (!ui.sources.tells_time) @panic("`Ui.Options.sources.time_of_day` is false");
        ui.time_listener = handler;
    }

    /// `handler` is told whether the person prefers dark or light: when that changes, and at the
    /// start if the desktop says it. For what keeps colors, such as a `TextField`. A view that only
    /// paints with them reads `Context.color_scheme` instead.
    pub fn hear_color_scheme(ui: *Ui, handler: core.HandlerOf(stdx.ColorScheme)) void {
        if (ui.sources.desktop == null) @panic("`Ui.Options.sources.desktop` is null");
        ui.desktop.colors_listener = handler;
    }

    /// `handler` is told `true` when the computer is about to sleep, and `false` when it woke up.
    /// To save something before, or to ask a server again after. The computer waits for nobody.
    pub fn hear_sleep(ui: *Ui, handler: core.HandlerOf(bool)) void {
        if (ui.sources.desktop == null) @panic("`Ui.Options.sources.desktop` is null");
        ui.desktop.sleep_listener = handler;
    }

    /// `handler` is told when the app is given something to open, and then `Context.told_links` has
    /// it. A Mac does it by itself, and on Linux what `give_to_first` was called with comes so.
    pub fn hear_links(ui: *Ui, handler: core.Handler) void {
        if (ui.sources.desktop == null) @panic("`Ui.Options.sources.desktop` is null");
        ui.desktop.links_listener = handler;
    }

    pub fn give_to_first(
        ui: *Ui,
        arguments: []const [:0]const u8,
    ) error{LinksRefused}!bool {
        if (ui.sources.desktop) |*desktop| return desktop.give_to_first(arguments);
        @panic("`Ui.Options.sources.desktop` is null");
    }

    /// As `Context.set_shortcuts`, for the ones that were read before the app opens.
    pub fn set_shortcuts(ui: *Ui, list: []const core.Shortcut) error{ShortcutsFull}!void {
        return ui.store.set_shortcuts(list);
    }

    /// The menus at the top of the screen of a Mac, and the one of its Dock, in place of the ones
    /// before. They have to stay while the app runs. Again when a mark changes: whether something
    /// can be chosen is asked each time that a menu opens. Elsewhere nothing shows them.
    pub fn set_menus(ui: *Ui, menus: stdx.AppMenus) void {
        if (ui.sources.desktop == null) @panic("`Ui.Options.sources.desktop` is null");
        ui.desktop.menus = menus;
        ui.desktop.show_menus(ui);
    }

    /// `handler` is told which of ctrl, shift, alt and super are held, each time that one goes down
    /// or up while a window of the app has the focus, and that none is when it loses it. For what
    /// shows something else while a key is held. A click reads `Context.modifiers` instead.
    pub fn hear_modifiers(ui: *Ui, handler: core.HandlerOf(stdx.Modifiers)) void {
        ui.keyboard.modifiers_listener = handler;
    }

    /// For `App.run`. The interface must not move meanwhile.
    pub fn view(ui: *Ui) View {
        return .{
            .context = ui,
            .draw = &draw,
            .input = &ui_input.receive,
            .sources = &ui.sources,
            .message = &hear_message,
            .hidden = &hear_hidden,
            .time_of_day = &tell_time,
            .desktop = &hear_desktop,
            .runs = &runs,
            .is_in_window = &is_in_window,
            .timers = .{ .deadline = &deadline, .pass = &pass_time, .now = &time_known },
            .clipboard = &hear_clipboard,
            .drop = &ui_input.hear_drop,
            .start = &start,
            .outcome = &hear,
            .is_private = &is_private,
            .composed = &hear_composed,
            .writing = &writing,
            .pointer_shape = &pointer_shape,
            .floats = &floats,
            .popups_shown = &popups_shown,
            .native_views = &native_views_in,
            .changed = &changed,
            .closed = &closed,
            .asks_to_close = &asks_to_close,
            .asks_to_quit = &asks_to_quit,
            .hears_close = &hears_close,
            .painted = &hear_painted,
            .windows = &take_opener,
            .speak = &speak,
            .asked = &do_asked,
            .window_count = ui.window_count(),
            .colors = ui.images.colors,
            .primitives_max = ui.primitives_max(),
        };
    }

    /// The inspector paints over what the first window has.
    fn primitives_max(ui: *const Ui) u32 {
        var count = ui.windows[0].frame.scene.primitives.len;
        if (ui.inspector) |inspector| count += inspector.frame.scene.primitives.len;
        return @intCast(count);
    }

    fn window_count(ui: *const Ui) u8 {
        return @intCast(ui.windows.len);
    }

    fn is_in_window(context: *anyopaque) bool {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        return ui.is_running;
    }

    fn runs(context: *anyopaque, is_running: bool) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.is_running = is_running;
        if (is_running) return;
        // Its windows are gone. Nobody says what became of their last frames, and what is painted
        // into an image from now on asks nothing of them.
        ui.opener = null;
        for (ui.windows) |*window| window.forget_frame();
    }

    fn take_opener(context: *anyopaque, opener: loop_zig.Opener) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.opener = opener;
        ui.store.windows = .{ .context = ui, .do_now = &open_and_close_now };
        ui.window_at(.main).now.title = .of(opener.title);
        // One that was asked for in the app before this one.
        for (ui.windows) |*some| some.lose_picture();
        ui.desktop.show_menus(ui);
        ui.put_away_at_start();
        // A test that wants to be heard says where.
        if (ui.sources.voice) |*voice| {
            if (opener.is_on_desktop or voice.address != null) voice.start();
        }
        if (ui.reader) |*reader| reader.start(.{
            .name = opener.title,
            .active = null,
            .context = ui,
            .see = &see,
        }, &opener);
    }

    fn speak(context: *anyopaque, queue: *platform.EventQueue) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const reader = if (ui.reader) |*some| some else return;
        const voice = &ui.sources.voice.?;
        reader.speak(voice, .{
            .name = if (voice.name.len > 0) voice.name else ui.window_at(.main).now.title.slice(),
            .active = ui.active,
            .context = ui,
            .see = &see,
        }, queue);
    }

    /// A window as it is now, also when what changed was not drawn yet: then it is laid out in a
    /// frame that nobody sees, and the next one shows it.
    fn see(context: *anyopaque, window: WindowIndex) ?Seen {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (window.index() >= ui.windows.len) return null;
        const seen = ui.window_at(window);
        if (!seen.now.is_shown or seen.now.is_away) return null;
        const frame = &seen.frame;
        if (frame.root == null or frame.tree.root == layout.none) return null;
        const reading = ui.read(window) orelse laid_out: {
            if (!ui.lay_out(window)) return null;
            break :laid_out ui.read(window) orelse return null;
        };
        // One without a title is the app.
        const title = seen.now.title.slice();
        // A recording may have what a screen reader asked for, also in an app without a voice.
        const name = if (ui.sources.voice) |voice| voice.name else "";
        return .{ .reading = reading, .title = if (title.len > 0) title else name };
    }

    /// What a screen reader does in place of the person. The thing may be gone already.
    fn do_asked(context: *anyopaque, asked: platform.Asked) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // Nothing of another moment is for the app, whoever asks.
        if (ui.is_stopped()) return .same;
        const seen = see(ui, asked.window) orelse return .same;
        const reading = &seen.reading;
        const thing: core.Thing = .{ .node = asked.node, .made = asked.made };
        if (!reading.has(thing)) return .same;
        ui.turn_to(asked.window);
        const id = reading.id(thing);
        const takes_focus = reading.access(thing).states.takes_focus;
        const click = reading.click(thing);
        const pointed = reading.pointed(thing);
        const value = reading.access(thing).value;
        // From here on the window may change, and what was read of it is over. A letter that waits
        // is written before the focus goes somewhere else.
        AppKeyboard.forget_chord(ui);
        if (asked.what != .click and takes_focus) ui.here().ask_focus(id.?);
        switch (asked.what) {
            .click => if (click) |handler| {
                _ = ui.store.dispatch(handler);
            },
            .focus => {},
            .value => if (value) |some| if (some.on_set) |handler| {
                const is_number = std.math.isFinite(asked.value);
                if (is_number) _ = ui.store.dispatch(handler.with(asked.value));
            },
            .caret, .select => if (pointed) |handler| {
                ui.put_caret(handler, asked.start, .press);
                if (asked.what == .select) ui.put_caret(handler, asked.end, .drag);
            },
        }
        return ui.look();
    }

    fn put_caret(
        ui: *Ui,
        handler: core.HandlerOf(core.Pointed),
        offset: u32,
        what: core.Pointed.What,
    ) void {
        const pointed: core.Pointed = .{
            .offset = offset,
            .what = what,
            .extends = what == .drag,
        };
        _ = ui.store.dispatch(pointed.told_to(handler));
    }

    /// Somebody who listens has to be told of the windows again.
    pub fn is_news(ui: *Ui) void {
        if (ui.reader) |*reader| reader.is_late = true;
    }

    /// What the app asked of its windows. One that cannot open is told as if it closed, and the
    /// others go on.
    fn open_and_close(ui: *Ui) void {
        const wishes = ui.store.take_window_wishes();
        for (wishes) |*wish| ui.check_wish(wish);
        for (wishes) |wish| switch (wish) {
            .open => |open| {
                const window = open.window;
                assert(window != .main);
                const asked = open.asked;
                const opener = ui.opener orelse {
                    ui.fill(window, open.root, asked.title);
                    continue;
                };
                const options = stdx.hand_on(loop_zig.WindowOptions, asked, .{
                    .dialog = asked.is_dialog,
                    .layer = asked.linux.layer,
                }, &.{ "is_dialog", "linux" });
                opener.open(opener.context, window, options) catch |failure| {
                    stdx.log.warn("window {d} did not open: {t}", .{ window, failure });
                    // One that is open already goes on as it was, and nobody closed it.
                    if (failure != error.WindowOpen) ui.window_at(window).is_unheard = true;
                    continue;
                };
                ui.fill(window, open.root, asked.title);
            },
            .close => |window| {
                if (window != .main) ui.forget_window(window);
                const opener = ui.opener orelse continue;
                opener.close(opener.context, window);
            },
            .keep => |window| if (ui.opener) |opener| if (opener.keep) |keep| {
                keep(opener.context, window);
            },
            .hide => |window| ui.put_away(window),
            .paint => |asked| ui.ask_picture(asked.window, asked.handler),
            .raise => |window| {
                const desktop = if (ui.sources.desktop) |*some| some else null;
                const word = if (desktop) |some| some.take_token() else null;
                ui.raise(window, word orelse "");
            },
            .command => |command| ui.control(command.window orelse ui.at, command.what),
        };
    }

    /// Where it cannot be done, the person still finds the window in the desktop.
    fn put_away(ui: *Ui, window: WindowIndex) void {
        const opener = ui.opener orelse return;
        if (opener.hide) |hide| {
            hide(opener.context, window);
            return ui.note_away(window, true);
        }
        ui.control(window, .minimize);
    }

    /// Back to the screen and to the front, with the word that the desktop gave for it.
    pub fn raise(ui: *Ui, window: WindowIndex, word: [:0]const u8) void {
        const opener = ui.opener orelse return;
        opener.raise(opener.context, window, word);
        ui.note_away(window, false);
    }

    /// The desktop says that nobody sees it. Only who asked for its state is described again.
    fn hear_hidden(context: *anyopaque, window: WindowIndex) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const now = &ui.window_at(window).now;
        if (now.state.is_hidden) return .same;
        now.state.is_hidden = true;
        if (ui.at == window) ui.store.window_state = now.state;
        ui.store.wake_window_readers();
        ui.is_news();
        return ui.look();
    }

    /// A window is not drawn while it is away, so nothing else would say it.
    fn note_away(ui: *Ui, window: WindowIndex, is_away: bool) void {
        const now = &ui.window_at(window).now;
        if (now.is_away == is_away) return;
        now.is_away = is_away;
        now.state.is_hidden = is_away;
        if (ui.at == window) ui.store.window_state = now.state;
        ui.store.wake_window_readers();
        ui.is_news();
    }

    /// One that the app wants hidden from the start never comes to the screen. The rest of what it
    /// asked waits for the first turn, and there this is asked again, which changes nothing.
    fn put_away_at_start(ui: *Ui) void {
        for (ui.store.window_wishes[0..ui.store.window_wish_count]) |wish| {
            if (wish == .hide) ui.put_away(wish.hide);
        }
    }

    /// While a function of the app runs. The window that it answers for has to stay until it ends.
    fn open_and_close_now(context: *anyopaque) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // Between two apps, what was asked waits for the next one.
        if (ui.opener == null) return false;
        for (ui.store.window_wishes[0..ui.store.window_wish_count]) |wish| {
            if (wish == .close and wish.close == ui.at) return false;
        }
        ui.open_and_close();
        return true;
    }

    fn fill(ui: *Ui, window: WindowIndex, root: stdx.Handle, title: []const u8) void {
        ui.frame_of(window).set_root(root);
        ui.window_at(window).now.title = .of(title);
    }

    pub fn control(ui: *Ui, window: WindowIndex, command: stdx.WindowCommand) void {
        ui.check_window(window);
        if (command == .title) {
            ui.window_at(window).now.title = .of(command.title);
            ui.is_news();
        }
        const opener = ui.opener orelse return;
        opener.control(opener.context, window, command);
    }

    /// What it does is of the desktop, where it says so.
    pub fn press_title_bar_twice(ui: *Ui, window: WindowIndex) void {
        if (ui.opener) |opener| if (opener.press_title_bar_twice) |press| {
            return press(opener.context, window);
        };
        ui.control(window, .{ .maximize = !ui.window_at(window).now.state.is_maximized });
    }

    fn changed(context: *anyopaque) loop_zig.WindowSet {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        return ui.changed_windows;
    }

    /// As the next one, for the first window, when who asks wants all of the app to end.
    fn asks_to_quit(context: *anyopaque) ?Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.store.is_quit_asked = true;
        defer ui.store.is_quit_asked = false;
        return asks_to_close(context, .main);
    }

    /// An app that is stopped cannot answer, and the window has to close all the same.
    fn asks_to_close(context: *anyopaque, window: WindowIndex) ?Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (ui.is_stopped()) return null;
        const handler = ui.window_at(window).on_close orelse return null;
        ui.turn_to(window);
        // Whoever would decide may be gone.
        if (ui.store.dispatch(handler) != .ran) return null;
        return ui.look();
    }

    fn hears_close(context: *anyopaque) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return !ui.is_stopped() and ui.window_at(.main).on_close != null;
    }

    fn closed(context: *anyopaque, window: WindowIndex) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.forget_window(window);
        ui.window_at(window).is_unheard = true;
        return ui.look();
    }

    fn floats(
        context: *anyopaque,
        window: WindowIndex,
        written: *[platform.popups_max]loop_zig.Float,
    ) u32 {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // In the window, where what is painted over them can be seen.
        if (ui.is_inspected(window)) return 0;
        const now = &ui.window_at(window).now;
        @memcpy(written[0..now.float_count], now.floats[0..now.float_count]);
        return now.float_count;
    }

    fn popups_shown(context: *anyopaque, window: WindowIndex, count: u32) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.window_at(window).now.popup_count = count;
    }

    fn native_views_in(context: *anyopaque, window: WindowIndex) stdx.NativeViewsShown {
        const ui: *Ui = @ptrCast(@alignCast(context));
        var result: stdx.NativeViewsShown = @splat(null);
        const places = &ui.window_at(window).now.native_places;
        for (&result, places, ui.native_views.objects) |*shown, maybe, object| {
            const place = maybe orelse continue;
            // Before the place is written, which would make it one that is there.
            const given = object orelse continue;
            shown.* = .{ .object = given, .place = place };
        }
        return result;
    }

    fn pointer_shape(context: *anyopaque, window: WindowIndex) stdx.PointerShape {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (ui.is_pointer_hidden) return .none;
        const pointed = ui.window_at(window);
        const frame = &pointed.frame;
        if (frame.pointer) |at| if (pointed.edge_at(at.x, at.y)) |edge| return switch (edge) {
            .top, .bottom => .ns_resize,
            .left, .right => .ew_resize,
            .top_left, .bottom_right => .nwse_resize,
            .top_right, .bottom_left => .nesw_resize,
        };
        return frame.pointer_shape();
    }

    fn is_private(context: *anyopaque) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.frame_of(ui.focus_window).is_focus_private();
    }

    fn hear_composed(context: *anyopaque, composed: stdx.Composed) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.frame_of(ui.focus_window).show_composition(composed);
        return ui.look();
    }

    fn writing(context: *anyopaque, window: WindowIndex) ?platform.Writing {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const frame = ui.frame_of(window);
        const place = frame.writing_place() orelse return null;
        return .{
            .session = frame.composition.session,
            .is_private = frame.is_focus_private(),
            .place = .{
                .x = whole(@floor(place.x)),
                .y = whole(@floor(place.y)),
                .width = whole(@ceil(place.width)),
                .height = whole(@ceil(place.height)),
            },
        };
    }

    fn draw(
        context: *anyopaque,
        drawn: loop_zig.Frame,
        target: *scene.Scene,
    ) error{SceneFull}!Wish {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const window = ui.window_at(drawn.window);
        window.now.is_shown = true;
        ui.is_news();
        const frame = &window.frame;
        const scale = scale_of(drawn.geometry);
        frame.set_scale(scale);
        frame.resize(.{
            .width = @as(f32, @floatFromInt(drawn.geometry.size.width)) / scale,
            .height = @as(f32, @floatFromInt(drawn.geometry.size.height)) / scale,
        });
        ui.store.wake_moving();
        var state = drawn.geometry.state;
        // The desktop may have brought it back by itself.
        if (!state.is_hidden) window.now.is_away = false;
        state.is_active = ui.active == drawn.window;
        state.size = .{ frame.window.width, frame.window.height };
        if (!std.meta.eql(window.now.state, state)) {
            window.now.state = state;
            ui.store.wake_window_readers();
        }
        ui.take_marks();
        var result = window.build(&ui.store);
        if (result == .refused) {
            ui.on_refusal(result.refused);
            // A frame that was lost before may still be owed.
            result = window.build(&ui.store);
        }
        switch (result) {
            .prepared => |number| {
                assert(window.now.on_its_way == null);
                frame.submit(number);
                window.now.on_its_way = number;
            },
            // The window needs its content again, for example after losing the graphics device.
            .nothing => {},
            // The layout of the first try asked for this one, which does not fit either.
            .refused => {},
        }
        ui.tell_wrong_lists(frame);
        if (core.take_left_over(&frame.update.builder)) |bytes| platform.give_back(bytes);
        return ui.paint_window(drawn, window, scale, target);
    }

    fn paint_window(
        ui: *Ui,
        drawn: loop_zig.Frame,
        window: *AppWindow,
        scale: f32,
        target: *scene.Scene,
    ) error{SceneFull}!Wish {
        const frame = &window.frame;
        window.kept_ink.start(drawn.glyphs, frame.scene.items(), scale);
        if (drawn.may_be_same and ui.is_settled(drawn.window) and !ui.wants_frame(frame)) {
            return .same;
        }
        window.now.is_settled = false;
        defer window.now.images_due_ns = ui.images.take_due();
        defer window.now.videos_named = drawn.glyphs.videos_named;
        window.now.native_places = @splat(null);
        const drew_too_much = window.now.draws_too_much;
        // The app has the room that it asked for, also when the inspector brought its own. If not,
        // a debug build would show what the release build leaves out.
        const room = target.primitives;
        target.primitives = room[0..@min(room.len, frame.scene.primitives.len)];
        const capacity = target.primitives.len;
        var is_late = is_late: {
            defer target.primitives = room;
            break :is_late try ui.paint_pieces(drawn, window, target);
        };
        window.now.is_settled = ui.settles(drawn, window, is_late);
        window.now.forgotten_count = ui.images.forgotten_count;
        if (ui.is_inspected(drawn.window)) {
            is_late = try ui.inspect(drawn, scale, target) or is_late;
        }
        ui.tell_left_out(window, capacity);
        ui.tell_limits(window, drawn.glyphs);
        if (window.now.draws_too_much and !drew_too_much) {
            ui.tell_full(window, .drawing_sheet, ui.drawings.raster.sheet.len);
        }
        // Soon, the letters that did not arrive will be there.
        return if (is_late) .incomplete else if (ui.wants_frame(frame)) .animate else .rest;
    }

    /// Whether painting the scene of a window again would paint what its last frame has.
    fn is_settled(ui: *Ui, index: WindowIndex) bool {
        const window = ui.window_at(index);
        // It may have been opened after that frame.
        if (ui.is_inspected(index)) return false;
        if (!window.now.is_settled or !window.kept_ink.is_all_same) return false;
        return window.now.forgotten_count == ui.images.forgotten_count;
    }

    /// Whether what was just painted depends on nothing but the scene. A video, an image that moves
    /// and what the inspector shows change by themselves, and what did not fit may fit later.
    fn settles(ui: *const Ui, drawn: loop_zig.Frame, window: *const AppWindow, is_late: bool) bool {
        if (is_late or ui.images.has_moved or ui.is_inspected(drawn.window)) return false;
        if (window.kept_ink.left_out_count > 0 or window.now.draws_too_much) return false;
        const glyphs = drawn.glyphs;
        if (glyphs.has_too_many_letters() or glyphs.has_too_many_pictures()) return false;
        return window.now.float_count == 0 and glyphs.videos_named.count() == 0;
    }

    /// Each of them once.
    fn tell_limits(ui: *const Ui, window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        tell_full_atlas(window, glyphs);
        tell_full_letters(window, glyphs);
        tell_short_of_bytes(window, glyphs);
        tell_letter_left_out(window, glyphs);
        tell_picture_left_out(window, glyphs);
        ui.tell_many_shapes(window);
    }

    fn wants_frame(ui: *const Ui, frame: *const core.Frame) bool {
        // What moves wants the next one. After two refusals, one that was lost before is owed.
        return frame.has_changed or frame.is_owed or ui.store.moving.count > 0;
    }

    /// Mistakes of the app that its own limits cannot say.
    fn tell_wrong_lists(ui: *Ui, frame: *core.Frame) void {
        if (frame.take_endless_list()) |endless| {
            const format = "a list of {s} is as tall as its rows, so it needs a height of its own";
            const name = ui.store.name_of(endless);
            if (builtin.mode == .debug) std.debug.panic(format, .{name});
            stdx.log.warn(format ++ ". It shows only the first ones", .{name});
        }
        if (frame.take_restless_list()) |restless| {
            const format = "the rows of a list of {s} are lower than it says, " ++
                "or one is over another, so there are never enough of them";
            const name = ui.store.name_of(restless);
            if (builtin.mode == .debug) std.debug.panic(format, .{name});
            stdx.log.warn(format ++ ". Some are missing", .{name});
        }
    }

    /// Images and drawings that did not fit at the scale of this screen, once until they fit.
    fn tell_left_out(ui: *Ui, window: *AppWindow, capacity: usize) void {
        const is_short = window.kept_ink.left_out_count > 0;
        defer window.now.leaves_out = is_short;
        if (is_short and !window.now.leaves_out) ui.tell_full(window, .primitives, capacity);
    }

    /// Everything is shown, and takes longer than it could.
    fn tell_many_shapes(ui: *const Ui, window: *AppWindow) void {
        if (window.now.was_shapes_full or !ui.drawings.has_too_many()) return;
        window.now.was_shapes_full = true;
        const format = "the drawings that are seen at once have more shapes than are " ++
            "remembered, so some are worked out again for each image. `drawings` of " ++
            "`Ui.Options` has room for {d}, `shapes_max`, and for {d} pieces of them, `strips_max`";
        const kept = &ui.drawings.kept;
        stdx.log.warn(format, .{ kept.shapes.len, kept.strips.len });
    }

    /// How much is seen of an image may be up to who uses the app, so this never stops it.
    fn tell_full_atlas(window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        if (window.now.was_atlas_full or !glyphs.has_too_many_pictures()) return;
        window.now.was_atlas_full = true;
        const format = "the images that are seen at once do not fit in an atlas of {d} by {d} " ++
            "pixels, and parts of them are missing. Its size is `pictures_side`, a " ++
            "multiple of 8 up to 4096";
        const side = glyphs.limits.pictures_side;
        stdx.log.warn(format, .{ side, side });
    }

    /// The same for letters, whose number is also up to the text.
    fn tell_full_letters(window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        if (window.now.was_letters_full or !glyphs.has_too_many_letters()) return;
        window.now.was_letters_full = true;
        const format = "the letters and drawings that are seen at once do not fit in an atlas " ++
            "of {d} by {d} pixels, and some are missing. Its size is `letters_side`, a " ++
            "multiple of 8 up to 4096, of `limits.glyphs` for the first window and of " ++
            "`other_glyphs` for the others";
        const side = glyphs.limits.letters_side;
        stdx.log.warn(format, .{ side, side });
    }

    /// They wait for a frame that brings less, and with something new in each one it never comes.
    fn tell_short_of_bytes(window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        if (window.now.was_short_of_bytes or !glyphs.has_too_many_bytes()) return;
        window.now.was_short_of_bytes = true;
        const format = "each frame has more new letters and drawings than it may bring, and " ++
            "some are missing all the time. It is {d} bytes, `upload_bytes_max`, of " ++
            "`limits.glyphs` for the first window and of `other_glyphs` for the others";
        stdx.log.warn(format, .{glyphs.staging_wanted});
    }

    fn tell_letter_left_out(window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        const size = window.kept_ink.letter_sizes.left_out orelse return;
        if (window.now.was_letter_left_out) return;
        window.now.was_letter_left_out = true;
        const format = "a letter of {d} by {d} pixels is missing. It is larger than what a " ++
            "frame brings, which is {d} bytes and is `upload_bytes`, and its outline has more " ++
            "than the limits of `drawings`";
        stdx.log.warn(format, .{ size[0], size[1], glyphs.limits.upload_bytes });
    }

    fn tell_picture_left_out(window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        const size = glyphs.too_large orelse return;
        if (window.now.was_picture_left_out) return;
        window.now.was_picture_left_out = true;
        const format = "a piece of {d} by {d} pixels of an image is missing. Each pixel takes 4 " ++
            "bytes, and it is more than what a frame brings, which is {d} and is " ++
            "`upload_bytes`, or than its atlas, which is `pictures_side`";
        stdx.log.warn(format, .{ size[0], size[1], glyphs.limits.upload_bytes });
    }

    fn tell_full(ui: *Ui, window: *AppWindow, pool: core.FramePool, capacity: usize) void {
        ui.on_refusal(.{ .view = window.frame.root.?, .cause = .{ .full = .{
            .pool = pool,
            .capacity = @intCast(capacity),
            .requested = @intCast(capacity + 1),
        } } });
    }

    /// The scene of a window, and where each of its floats is in `target`. Returns whether letters,
    /// images or drawings are missing.
    fn paint_pieces(
        ui: *Ui,
        drawn: loop_zig.Frame,
        window: *AppWindow,
        target: *scene.Scene,
    ) error{SceneFull}!bool {
        const frame = &window.frame;
        const items = frame.scene.items();
        // In pieces, because letters that are not there yet are left out: each float starts where
        // the target is when its piece starts.
        const floats_in_scene = frame.floats_in_scene();
        window.now.float_count = @intCast(floats_in_scene.len);
        const kept = &window.kept_ink;
        kept.has_only_boxes = ui.has_only_boxes(frame, items);
        var shown_count: u32 = 0;
        for (ui.windows) |*some| shown_count += @intFromBool(some.now.is_shown);
        ui.drawings.start_image(shown_count);
        const drawn_words = &frame.tree.drawings;
        ink.prepare_drawings(&ui.drawings, drawn_words, drawn.glyphs, kept.scale, items);
        const refused_before = ui.drawings.too_large_count;
        defer window.now.draws_too_much = ui.drawings.too_large_count != refused_before;
        var is_late = false;
        // The first piece is the window, and each one after it a float.
        var piece_start: u32 = 0;
        for (0..floats_in_scene.len + 1) |index| {
            const end: u32 = if (index < floats_in_scene.len)
                floats_in_scene[index].first
            else
                @intCast(items.len);
            assert(piece_start <= end);
            const first = target.count;
            const piece = items[piece_start..end];
            is_late = try ui.paint(drawn, frame, kept, piece, piece_start, target) or is_late;
            piece_start = end;
            if (index == 0) continue;
            const float = &floats_in_scene[index - 1];
            window.now.floats[index - 1] = .{
                .box = .{
                    .x = float.box.x,
                    .y = float.box.y,
                    .width = float.box.width,
                    .height = float.box.height,
                    .takes_input = float.takes_input,
                },
                .first = first,
                .count = target.count - first,
            };
        }
        return is_late;
    }

    /// Asked of the whole scene. It may still name an image that was forgotten since, or a drawing
    /// that is gone in a change that was refused.
    fn has_only_boxes(
        ui: *const Ui,
        frame: *const core.Frame,
        items: []const scene.Primitive,
    ) bool {
        if (ui.fonts != null or ui.images.count > 0) return false;
        if (frame.tree.drawings.used_count > 0) return false;
        for (items) |*item| switch (item.kind) {
            .named_glyph, .named_image, .named_drawing => return false,
            .rectangle, .shadow, .gradient, .frame, .inner_shadow, .pattern, .video => {},
            .letter, .striped_letter, .picture, .strip => {},
        };
        return true;
    }

    pub fn is_inspected(ui: *const Ui, window: WindowIndex) bool {
        return if (ui.inspector) |inspector| inspector.window == window else false;
    }

    /// Over everything else. Returns whether some of its letters are missing.
    fn inspect(
        ui: *Ui,
        drawn: loop_zig.Frame,
        scale: f32,
        target: *scene.Scene,
    ) error{SceneFull}!bool {
        const inspector = ui.inspector.?;
        // It describes the views of the app again, to look at them.
        const turned = ui.window_at(drawn.window).turn(&ui.store);
        defer turned.back();
        const items = inspector.build(ui.frame_of(drawn.window), &ui.store);
        inspector.kept_ink.start(drawn.glyphs, items, scale);
        inspector.kept_ink.has_only_boxes = ui.has_only_boxes(&inspector.frame, items);
        return ui.paint(drawn, &inspector.frame, &inspector.kept_ink, items, 0, target);
    }

    /// Null when the app gets the input.
    pub fn inspector_hears(ui: *Ui, event: InputEvent) ?Reaction {
        const inspector = ui.inspector orelse return null;
        const app = ui.here();
        const input = event.input;
        const before = inspector.keeps();
        const window_before = inspector.window;
        const moment_before = inspector.moment_seen();
        const heard = inspector.hear(event.window, input, event.state, app, &ui.store);
        var windows = loop_zig.bit(event.window);
        if (inspector.keeps().is_more_than(before)) {
            // The app will not hear that it goes up. Who hears it now may change any window.
            ui_input.let_go(ui, .{});
            if (ui.look() == .changed) windows |= ui.changed_windows;
        }
        // Every window shows the moment that is seen, and the one that it left is as before.
        if (inspector.moment_seen() != moment_before) {
            if (ui.look() == .changed) windows |= ui.changed_windows;
        }
        if (inspector.window != window_before) {
            if (window_before) |some| windows |= loop_zig.bit(some);
        }
        switch (heard) {
            .not_mine => return null,
            .mine => {},
            .open => {
                const said = inspector.report;
                if (said.file.len > 0) {
                    const is_copied = services.copy(ui, said.place);
                    if (inspector.on_open) |on_open| on_open(said.file, said.line);
                    if (is_copied) inspector.say_copied(&ui.store);
                }
            },
        }
        ui.changed_windows = windows;
        return .changed;
    }

    /// Returns whether letters, images or drawings are missing. `items` are of the scene of
    /// `frame`.
    fn paint(
        ui: *Ui,
        drawn_in: loop_zig.Frame,
        frame: *const core.Frame,
        kept: *KeptInk,
        items: []const scene.Primitive,
        first: u32,
        target: *scene.Scene,
    ) error{SceneFull}!bool {
        const drawn = &frame.tree.drawings;
        if (kept.has_only_boxes) {
            // Boxes alone cost less than finding out which ones changed.
            try target.add_scaled(items, kept.scale);
            kept.forget();
            return false;
        }
        return ink.paint(.{
            .fonts = if (ui.fonts) |fonts| &fonts.composer.fonts else null,
            .images = &ui.images,
            .videos = &ui.videos,
            .colors = ui.images.colors,
            .native_places = &ui.window_at(drawn_in.window).now.native_places,
            .drawings = &ui.drawings,
            .drawn = drawn,
            .now_ns = drawn_in.time_ns,
        }, drawn_in.glyphs, kept, items, first, target);
    }

    /// What is in a window, for who does not see it. Null until its next frame if something in it
    /// is about to change. It lasts until that frame.
    pub fn read(ui: *Ui, window: WindowIndex) ?core.Reading {
        ui.take_marks();
        if (ui.window_at(window).now.is_away) return null;
        return ui.window_at(window).read(&ui.store);
    }

    fn take_marks(ui: *Ui) void {
        for (ui.windows) |*some| {
            const current = some.frame.focus.current;
            if (std.meta.eql(some.now.focus, current)) continue;
            some.now.focus = current;
            ui.store.wake_focus_readers();
        }
        var views = ui.store.dirty_views();
        while (views.next()) |marked| {
            for (ui.windows) |*some| some.frame.mark(marked);
            // Also when it is not open: whoever opens it will ask for its content anyway.
            const was_marked = ui.store.take_dirty(marked);
            assert(was_marked);
        }
    }

    /// The interface stays in its place from here on, so others may point to it.
    fn start(context: *anyopaque, clipboard: platform.Clipboard) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (ui.reload) |*reload| reload.start(&ui.sources.channels);
        // The same app may run again, with the clock of before. Then the second key may still come.
        const is_same = if (ui.clipboard) |before| before.context == clipboard.context else false;
        const chord = if (is_same) ui.chord else null;
        ui.clipboard = clipboard;
        ui.store.clipboard = .{
            .context = ui,
            .copy = &services.copy,
            .ask = &services.ask,
            .drag = &services.start_drag,
            .keep_search = &services.keep_search,
        };
        ui.store.images = .{
            .context = ui,
            .load = &services.load_for_view,
            .load_pixels = &services.load_pixels,
            .forget = &services.forget_image,
            .show_video = &services.show_video_for_view,
            .show_native_view = &services.show_native_view_for_view,
            .copy = &services.copy_image,
        };
        if (ui.sources.desktop != null) ui.store.desktop = AppDesktop.access(ui);
        ui.store.measure = .{
            .context = ui,
            .size_of = &services.size_of,
            .scroll_of = &services.scroll_of,
            .row_place = &services.row_place,
            .focus = &services.focus,
        };
        // Who hears that what they held is over may ask for any of these.
        if (is_same) ui.chord = null;
        ui.forget_run();
        ui.chord = chord;
    }

    /// What was of another app that showed the same and ended: its windows, what was held in them
    /// and its clock. What the views have, and who has the focus, stays.
    fn forget_run(ui: *Ui) void {
        // It says so when it starts to run.
        ui.opener = null;
        ui_input.let_go(ui, .{});
        ui.gesture = .{};
        ui_input.make_active(ui, null);
        ui.focus_window = .main;
        ui.turn_to(.main);
        ui_input.aim(ui, null);
        ui.window_at(.main).leave_screen();
        for (1..ui.windows.len) |window| ui.forget_window(.of(window));
    }

    /// Null shows nothing. The windows that show this one get a frame when the handler ends.
    pub fn show_video(
        ui: *Ui,
        index: stdx.VideoIndex,
        frame: ?stdx.VideoFrame,
    ) stdx.VideoFrame.Error!void {
        try ui.videos.show(index, frame);
        ui.videos_changed.set(index);
    }

    /// Null takes it away. It is kept until then.
    pub fn show_native_view(ui: *Ui, index: stdx.NativeViewIndex, object: ?*anyopaque) void {
        ui.native_views.show(index, object);
        ui.native_views_changed = true;
    }

    /// Hears every picture of a screen that the app sees, to send it or to keep it. Its bytes are
    /// gone when `hear` returns. It runs in the thread of the app, so it should be short.
    pub fn hear_screens(ui: *Ui, hearer: ?ScreenHearer) void {
        ui.desktop.screen_hearer = hearer;
    }

    fn hear_desktop(context: *anyopaque, news: platform.DesktopNews) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return if (ui.desktop.hear(ui, news)) ui.look() else .same;
    }

    fn hear_clipboard(context: *anyopaque, answer: platform.ClipboardAnswer) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const kind: core.PasteKind = switch (answer.kind) {
            .text => if (answer.from == .search) .search else .text,
            .picture => .picture,
        };
        const said: core.PasteAnswer = switch (answer.result) {
            .text, .picture => .pasted,
            .nothing, .not_text => .nothing,
            .too_long => .too_long,
            .too_slow, .failed => .failed,
        };
        ui.turn_to(answering.still_open(ui, ui.pasted_in));
        ui.store.paste(kind, said, switch (answer.result) {
            .text, .picture => |bytes| bytes,
            else => "",
        });
        return ui.look();
    }

    fn hear(context: *anyopaque, window: WindowIndex, outcome: loop_zig.Outcome) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // Drawn with nothing new, so what it shows has a number already.
        const drawn = ui.window_at(window);
        const number = drawn.now.on_its_way orelse return .same;
        drawn.now.on_its_way = null;
        const frame = &drawn.frame;
        const is_known = switch (outcome) {
            .taken => frame.present(number),
            .lost, .replaced => frame.discard(number),
        };
        assert(is_known);
        if (outcome == .taken) {
            const cut_off = frame.cut_off;
            for (cut_off.handlers[0..cut_off.count]) |handler| {
                answering.run_in(ui, window, handler, "");
            }
        }
        // The focus may be somewhere else now.
        return ui.look();
    }

    /// After something ran. Whether a window has to change, and in `changed_windows` which ones.
    pub fn look(ui: *Ui) Reaction {
        // Who hears that a window did not open may ask for another one, but not for ever.
        for (0..windows_max) |_| {
            ui.do_wishes();
            if (!ui.has_unheard()) break;
        }
        ui.take_marks();
        ui.changed_windows = 0;
        for (ui.windows, 0..) |*some, window| {
            const shown_new = some.now.videos_named.intersectWith(ui.videos_changed);
            // They are placed after a frame, and changing one is rare.
            const has_changed = some.frame.has_changed or !shown_new.eql(.empty) or
                ui.native_views_changed;
            if (has_changed) ui.changed_windows |= loop_zig.bit(.of(window));
        }
        ui.videos_changed = .empty;
        ui.native_views_changed = false;
        return if (ui.changed_windows != 0) .changed else .same;
    }

    fn do_wishes(ui: *Ui) void {
        ui.tell_closed();
        if (ui.store.take_full_kind()) |name| {
            const format = "there is no room for one more {s}: `Ui.Options.entities` says how many";
            stdx.log.warn(format, .{name});
        }
        if (ui.inspector) |inspector| inspector.remember(&ui.store);
        for (0..ui.windows.len) |window| ui.tell_hover(.of(window));
        if (ui.desktop.shortcuts_shown != ui.store.shortcuts_change) ui.desktop.show_menus(ui);
        if (ui.store.take_row_move()) |wish| ui.move_rows(wish);
        // The rest may be about something in a window that opens now.
        ui.open_and_close();
        if (ui.store.take_focus_wish()) |id| {
            for (ui.windows, 0..) |*some, window| {
                if (ui.may_show(.of(window), id.view)) some.frame.ask_focus(id);
            }
        }
        for (ui.store.take_reveals().items()) |wish| {
            for (ui.windows, 0..) |*some, window| {
                if (ui.may_show(.of(window), wish.list.view)) some.frame.reveal_row(wish);
            }
        }
    }

    /// The one that `window_showing` says. When no window shows the view yet, also those that were
    /// not drawn since they opened: each one keeps the wish until it is.
    fn may_show(ui: *Ui, window: WindowIndex, view_handle: stdx.Handle) bool {
        const showing = ui.window_showing(view_handle);
        if (window == showing) return true;
        const some = ui.window_at(window);
        const is_new = some.frame.root != null and !some.now.is_shown;
        return is_new and !ui.shows(showing, view_handle);
    }

    fn has_unheard(ui: *const Ui) bool {
        if (ui.is_stopped()) return false;
        if (ui.is_aim_lost or ui.keyboard.is_lost or ui.gesture.is_lost) return true;
        if (ui.are_fingers_lost or ui.is_push_lost) return true;
        for (ui.windows) |*some| {
            if (some.is_unheard or some.is_picture_lost) return true;
        }
        return false;
    }

    /// An app that is stopped hears of its windows when it goes on.
    fn tell_closed(ui: *Ui) void {
        if (ui.is_stopped()) return;
        if (ui.keyboard.is_lost) ui.keyboard.let_go(ui, .{});
        if (ui.gesture.is_lost) {
            if (ui.finger.is_holding(&ui.gesture)) ui.finger = .{};
            ui.gesture.hold_nothing(ui);
        }
        ui_input.lose_aim(ui);
        if (ui.are_fingers_lost) ui_input.cancel_fingers(ui);
        if (ui.is_push_lost) ui_input.push_nothing(ui, null);
        for (ui.windows, 0..) |*some, window| {
            if (some.is_picture_lost) ui.tell_painted(.of(window), .{}, "");
            if (!some.is_unheard) continue;
            some.is_unheard = false;
            // It is not there any more, so who hears it is in the first one.
            answering.run_in(ui, .main, some.on_closed orelse continue, "");
        }
    }

    fn ask_picture(
        ui: *Ui,
        window: WindowIndex,
        handler: core.HandlerOf(stdx.WindowPicture),
    ) void {
        const some = ui.window_at(window);
        some.on_painted = handler;
        const opener = ui.opener orelse return some.lose_picture();
        const wants = opener.paint orelse return some.lose_picture();
        some.is_picture_lost = !wants(opener.context, window);
    }

    fn hear_painted(
        context: *anyopaque,
        window: WindowIndex,
        painted: ?loop_zig.PaintedWindow,
    ) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const picture = painted orelse {
            ui.window_at(window).lose_picture();
            return ui.look();
        };
        // An app that is stopped hears it when it goes on, and the pixels are gone by then.
        if (ui.is_stopped()) {
            ui.window_at(window).lose_picture();
            return .same;
        }
        ui.tell_painted(window, .{
            .width = @intCast(picture.size.width),
            .height = @intCast(picture.size.height),
            .is_display_p3 = picture.is_display_p3,
        }, picture.pixels);
        return ui.look();
    }

    fn tell_painted(
        ui: *Ui,
        window: WindowIndex,
        picture: stdx.WindowPicture,
        pixels: []const u8,
    ) void {
        const some = ui.window_at(window);
        some.is_picture_lost = false;
        const handler = some.on_painted orelse return;
        // Before it runs, because it may ask for another one.
        some.on_painted = null;
        answering.run_in(ui, window, handler.with(picture), pixels);
    }

    fn tell_hover(ui: *Ui, window: WindowIndex) void {
        const frame = ui.frame_of(window);
        const news = frame.take_hover_news();
        if (news.gone) |handler| answering.run_in(ui, window, handler, "");
        if (news.come) |handler| answering.run_in(ui, window, handler, "");
        const insides = frame.take_inside_news();
        for (insides.items()) |handler| answering.run_in(ui, window, handler, "");
    }

    /// Keys may come faster than frames. Then what the app has now is laid out first, in a frame
    /// that nobody sees, and the next one shows it.
    fn move_rows(ui: *Ui, wish: core.RowMove) void {
        const window = ui.window_showing(wish.id.view);
        const frame = ui.frame_of(window);
        const handler = frame.move_rows(wish) catch laid_out: {
            if (!ui.lay_out(window)) return;
            // Not even now: it shows something else, such as what an input method composes.
            break :laid_out frame.move_rows(wish) catch null;
        };
        if (handler) |found| answering.run_in(ui, window, found, "");
    }

    /// Lays out what the app has now, in a frame that nobody sees. False when it is refused.
    pub fn lay_out(ui: *Ui, window: WindowIndex) bool {
        ui.take_marks();
        switch (ui.window_at(window).build(&ui.store)) {
            .prepared => |number| assert(ui.frame_of(window).discard(number)),
            .nothing => {},
            .refused => |refusal| {
                ui.on_refusal(refusal);
                return false;
            },
        }
        return true;
    }

    fn deadline(context: *anyopaque) ?u64 {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        var first = if (ui.is_stopped()) null else ui.store.timers.deadline();
        if (ui.chord) |chord| if (chord.due_ns) |due_ns| {
            first = @min(first orelse due_ns, due_ns);
        };
        if (ui.gesture.turning) |turning| first = @min(first orelse turning.due_ns, turning.due_ns);
        for (ui.windows) |*some| {
            const due_ns = some.now.images_due_ns orelse continue;
            first = @min(first orelse due_ns, due_ns);
        }
        return first;
    }

    fn time_known(context: *anyopaque) u64 {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        return ui.store.timers.now_ns;
    }

    fn pass_time(context: *anyopaque, time_ns: u64) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const is_stopped_now = ui.is_stopped();
        // Nobody waits less because somebody looked at the past.
        if (is_stopped_now) ui.store.timers.move_to(time_ns);
        var has_run = false;
        // A timer, as what comes from a channel, is of no window. What it asks of "the window" is
        // for the one where the person writes.
        ui.turn_to(answering.window_of_keys(ui));
        if (!is_stopped_now) ui.store.timers.advance(time_ns);
        while (!is_stopped_now) switch (ui.store.run_due_until_asked()) {
            .nothing => break,
            .ran => {
                has_run = true;
                break;
            },
            .asked => {
                has_run = true;
                ui.do_wishes();
            },
        };
        if (ui.chord) |chord| if (chord.due_ns != null and chord.due_ns.? <= time_ns) {
            AppKeyboard.end_chord(ui);
            has_run = true;
        };
        AppKeyboard.tell_first_key(ui);
        if (ui.gesture.turning) |turning| {
            const before = ui.at;
            ui.turn_to(turning.window);
            defer ui.turn_to(before);
            if (ui.gesture.pass_time(ui, time_ns)) has_run = true;
        }
        var reaction: Reaction = if (has_run) ui.look() else .same;
        if (reaction == .same) ui.changed_windows = 0;
        for (ui.windows, 0..) |*some, window| {
            const due = &some.now.images_due_ns;
            if (due.* == null or due.*.? > time_ns) continue;
            // Painting it says when the next one is. If nobody does, it is not seen.
            due.* = null;
            ui.changed_windows |= loop_zig.bit(.of(window));
            reaction = .changed;
        }
        return reaction;
    }

    fn hear_message(context: *anyopaque, message: platform.Message) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.sources.channels.hear(message)) return .same;
        if (ui.reload) |*reload| if (message.channel == reload.channel) {
            if (message.what != .line) return .same;
            reload.load(&ui.store);
            return ui.look();
        };
        if (ui.is_stopped()) return .same;
        const listener = ui.listeners[message.channel.index()] orelse return .same;
        ui.turn_to(answering.window_of_keys(ui));
        // What cannot run is counted there.
        _ = ui.store.dispatch_told(listener.with(message.what), message.bytes);
        return ui.look();
    }

    fn tell_time(context: *anyopaque, seconds: u64) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (ui.is_stopped()) return .same;
        const listener = ui.time_listener orelse return .same;
        ui.turn_to(answering.window_of_keys(ui));
        _ = ui.store.dispatch(listener.with(seconds));
        return ui.look();
    }

    /// Whether the press was outside of the views that float, which were told.
    pub fn close_floats(ui: *Ui, state: *const platform.InputState) bool {
        const point = state.pointer orelse return false;
        const outside = ui.here().outside_floats(point.x, point.y);
        for (outside.handlers[0..outside.count]) |handler| _ = ui.store.dispatch(handler);
        return outside.count > 0;
    }

    pub fn clicked_at(ui: *Ui, state: *const platform.InputState) ?core.Clicked {
        const point = state.pointer orelse return null;
        return ui.here().clicked_at(point.x, point.y);
    }
};

/// Far away is as good as outside of the window.
pub fn whole(length: f32) i32 {
    return @intFromFloat(std.math.clamp(length, -platform.coordinate_max, platform.coordinate_max));
}

/// Units of the app to pixels of the screen.
fn scale_of(geometry: platform.Geometry) f32 {
    assert(geometry.scale_120 > 0);
    return @as(f32, @floatFromInt(geometry.scale_120)) / 120;
}

/// Says what is wrong. While developing it also stops, because a limit or the app has to change.
fn complain(refusal: core.FrameRefusal) void {
    const view = refusal.view.index;
    switch (refusal.cause) {
        .full => |full| report(
            "view {d} does not fit: it needs {d} {t} and there are {d}",
            .{ view, full.requested, full.pool, full.capacity },
        ),
        .wrong_number => report("view {d} has a size or a place that makes no sense", .{view}),
    }
}

fn report(comptime format: []const u8, values: anytype) void {
    if (builtin.mode == .debug) std.debug.panic(format, values);
    stdx.log.warn(format ++ ". The window does not show it", values);
}
