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
const elements = @import("elements");
const AppFonts = @import("app_fonts.zig").AppFonts;
const FontOptions = @import("app_fonts.zig").Options;
const ink = @import("ink.zig");
const KeptInk = @import("kept_ink.zig").KeptInk;
const AppWindow = @import("app_window.zig").AppWindow;
const Finger = @import("finger.zig").Finger;
const HeldKeys = @import("held_keys.zig").HeldKeys;
const Gesture = @import("gesture.zig").Gesture;
const Everywhere = @import("everywhere.zig").Everywhere;
const loop_zig = @import("loop.zig");
const Room = @import("screen_reader.zig").Room;
const ScreenReader = @import("screen_reader.zig").ScreenReader;
const Seen = @import("atspi/answers.zig").Seen;
const Drawings = @import("drawings.zig").Drawings;
const Images = @import("images.zig").Images;
const Inspector = @import("inspector.zig").Inspector;
const Reload = @import("reload.zig").Reload;
const Written = @import("written.zig").Written;
const WindowIndex = stdx.WindowIndex;
const ChannelIndex = platform.ChannelIndex;
const InputEvent = loop_zig.InputEvent;
const MaybePointer = @FieldType(core.Frame, "pointer");
const Reaction = loop_zig.Reaction;
const View = loop_zig.View;
const Wish = loop_zig.Wish;
const assert = stdx.assert;

const windows_max = platform.windows_max;

const Chord = struct {
    press: platform.KeyPress,
    /// Where it was pressed.
    window: WindowIndex,
    due_ns: u64,

    /// Long enough for whoever looks for the second key, and as other editors wait.
    const wait_ns = std.time.ns_per_s;
};

const ScreenListener = struct {
    handler: core.HandlerOf(stdx.ScreenNews),
    window: WindowIndex,
    /// That it was told last.
    size: [2]u16 = @splat(0),
};

/// Who hears the pictures of the screens: `Ui.hear_screens`.
pub const ScreenHearer = struct {
    context: *anyopaque,
    hear: *const fn (*anyopaque, stdx.VideoIndex, *const stdx.VideoFrame) void,
};

pub const Ui = struct {
    store: core.Store,
    /// Those that `Options.windows` reserved. The first one is the app.
    windows: []AppWindow,
    /// Null in an app that writes nothing.
    fonts: ?*AppFonts,
    images: Images,
    videos: gpu.Videos,
    /// The ones that changed since somebody looked which windows show them.
    videos_changed: gpu.VideoSet = 0,
    native_views: stdx.NativeViews = .{},
    native_views_changed: bool = false,
    /// For who writes the app. Null in a build that did not ask for it.
    inspector: ?*Inspector = null,
    /// The library whose code takes the place of the one that runs. Null without it.
    reload: ?Reload = null,
    drawings: Drawings,
    /// Which change of the shortcuts the menus of the system show.
    shortcuts_shown: u32 = 0,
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
    colors_listener: ?core.HandlerOf(stdx.ColorScheme) = null,
    sleep_listener: ?core.HandlerOf(bool) = null,
    links_listener: ?core.Handler = null,
    everywhere: Everywhere = .{},
    /// What the system shows of the app outside of its windows.
    menus: ?stdx.AppMenus = null,
    /// Somebody wrote since the pointer moved, and the app wants it out of the way.
    hides_pointer: bool,
    is_pointer_hidden: bool = false,
    /// Who asked about a secret, and from which window.
    on_secret: ?struct { handler: core.HandlerOf(stdx.SecretAnswer), window: WindowIndex } = null,
    /// Who asked for a screen of another program, for each video.
    on_screens: [stdx.videos_max]?ScreenListener = @splat(null),
    screen_hearer: ?ScreenHearer = null,
    modifiers_listener: ?core.HandlerOf(stdx.Modifiers) = null,
    /// What it heard last.
    modifiers_told: stdx.Modifiers = .{},
    notice_listeners: [platform.notices_max]NoticeListener = @splat(.{}),
    gesture: Gesture = .{},
    /// The first key of a shortcut of two, while the second one is waited for.
    chord: ?Chord = null,
    held_keys: HeldKeys = .{},
    clipboard: ?platform.Clipboard = null,
    /// Who would take what is dragged from another program now, and in which window.
    aimed: ?core.DropTarget = null,
    aimed_window: WindowIndex = .main,
    /// That window closed, and who is aimed at has to hear that nothing is over it.
    is_aim_lost: bool = false,
    /// The windows that closed since the pointer was in them. Nobody says that it left those.
    lost_pointers: std.StaticBitSet(windows_max) = .empty,
    /// The one on the screen, and what it is doing.
    finger: Finger = .{},
    /// Who hears how hard the trackpad is pressed, until it is not.
    is_running: bool = false,
    pushed: ?core.ElementId = null,
    /// What an input method is writing, until all of it came.
    written: Written = .{},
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

    const NoticeListener = struct {
        /// Zero when nobody uses this one.
        ticket: u32 = 0,
        /// The one that shows it, which a press on the notice brings to the front.
        window: WindowIndex = .main,
        handler: core.HandlerOf(stdx.NoticeNews) = undefined,
    };

    /// Reserves everything. Nothing is reserved later.
    pub fn init(allocator: std.mem.Allocator, options: Options) Error!Ui {
        const has_inspector = options.inspector != null and options.fonts != null;
        const kinds = try std.mem.concat(allocator, core.Kind, &.{
            options.entities,
            if (has_inspector) &.{Inspector.kind} else &.{},
        });
        // The store keeps what it needs of them.
        defer allocator.free(kinds);
        var store: core.Store = try .init(allocator, kinds);
        errdefer store.deinit(allocator);
        try store.reserve_shortcuts(allocator, options.shortcuts_max);
        store.shortcuts = options.shortcuts;
        var limits = options.limits;
        limits.entities = 0;
        for (kinds) |kind| limits.entities += kind.entities_max;
        assert(options.windows >= 1);
        assert(options.windows <= windows_max);
        var pages: platform.SmallPages = .{ .inner = allocator };
        const small = pages.allocator();
        const windows = try allocator.alloc(AppWindow, options.windows);
        errdefer allocator.free(windows);
        var windows_ready: usize = 0;
        errdefer for (windows[0..windows_ready]) |*window| window.deinit(allocator);
        for (windows) |*window| {
            window.* = try .init(small, limits);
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
        allocator.free(ui.windows);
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
    fn window_at(ui: *Ui, window: WindowIndex) *AppWindow {
        assert(window.index() < ui.windows.len);
        return &ui.windows[window.index()];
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

    /// The one where the person writes, wherever the mouse is. The first one when it closed.
    fn window_of_keys(ui: *Ui) WindowIndex {
        const window = ui.focus_window;
        return if (ui.window_at(window).now.is_shown) window else .main;
    }

    /// Input, and what is described, is of this window from here on.
    fn turn_to(ui: *Ui, window: WindowIndex) void {
        ui.at = window;
        ui.store.window_state = ui.window_here().now.state;
    }

    /// The window that shows a view: the one that is being handled, when several do. That one too
    /// when none does yet, as for a list that just opened there: it keeps the wish until it does.
    fn window_showing(ui: *Ui, view_handle: stdx.Handle) WindowIndex {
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

    fn frame_showing(ui: *Ui, view_handle: stdx.Handle) *core.Frame {
        return ui.frame_of(ui.window_showing(view_handle));
    }

    /// Whoever closed it, another one may open in its place.
    fn forget_window(ui: *Ui, window: WindowIndex) void {
        assert(window != .main);
        // Who is dragged there hears it while it is still there.
        if (ui.at == window) {
            ui.gesture.hold_nothing(ui);
            ui.turn_to(.main);
        }
        ui.window_at(window).close();
        ui.lost_pointers.set(window.index());
        if (ui.aimed != null and ui.aimed_window == window) ui.is_aim_lost = true;
        // A notice stays when its window is gone. The next one there did not show it.
        for (&ui.notice_listeners) |*one| if (one.window == window) {
            one.window = .main;
        };
        if (ui.on_secret) |*asked| if (asked.window == window) {
            asked.window = .main;
        };
        for (&ui.on_screens) |*one| if (one.*) |*asked| if (asked.window == window) {
            asked.window = .main;
        };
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
        ui.colors_listener = handler;
    }

    /// `handler` is told `true` when the computer is about to sleep, and `false` when it woke up.
    /// To save something before, or to ask a server again after. The computer waits for nobody.
    pub fn hear_sleep(ui: *Ui, handler: core.HandlerOf(bool)) void {
        if (ui.sources.desktop == null) @panic("`Ui.Options.sources.desktop` is null");
        ui.sleep_listener = handler;
    }

    /// `handler` is told when the app is given something to open, and then `Context.told_links` has
    /// it. A Mac does it by itself, and on Linux what `give_to_first` was called with comes so.
    pub fn hear_links(ui: *Ui, handler: core.Handler) void {
        if (ui.sources.desktop == null) @panic("`Ui.Options.sources.desktop` is null");
        ui.links_listener = handler;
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
        ui.menus = menus;
        ui.show_menus();
    }

    fn show_menus(ui: *Ui) void {
        ui.shortcuts_shown = ui.store.shortcuts_change;
        const menus = ui.menus orelse return;
        const opener = ui.opener orelse return;
        const set = opener.set_menus orelse return;
        set(opener.context, .{
            .menus = menus,
            .shortcuts = ui.store.shortcuts,
            .context = ui,
            .can_do = &can_do,
        });
    }

    fn can_do(context: *anyopaque, action: core.Action) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return !ui.is_stopped() and ui.frame_of(ui.window_of_keys()).answer(action) != null;
    }

    /// `handler` is told which of ctrl, shift, alt and super are held, each time that one goes down
    /// or up while a window of the app has the focus, and that none is when it loses it. For what
    /// shows something else while a key is held. A click reads `Context.modifiers` instead.
    pub fn hear_modifiers(ui: *Ui, handler: core.HandlerOf(stdx.Modifiers)) void {
        ui.modifiers_listener = handler;
    }

    /// For `App.run`. The interface must not move meanwhile.
    pub fn view(ui: *Ui) View {
        return .{
            .context = ui,
            .draw = &draw,
            .input = &receive,
            .sources = &ui.sources,
            .message = &hear_message,
            .time_of_day = &tell_time,
            .desktop = &hear_desktop,
            .runs = &runs,
            .is_in_window = &is_in_window,
            .timers = .{ .deadline = &deadline, .pass = &pass_time },
            .clipboard = &hear_clipboard,
            .drop = &hear_drop,
            .start = &start,
            .outcome = &hear,
            .is_private = &is_private,
            .composed = &hear_composed,
            .writing = &writing,
            .pointer_shape = &pointer_shape,
            .floats = &floats,
            .native_views = &native_views_in,
            .changed = &changed,
            .closed = &closed,
            .asks_to_close = &asks_to_close,
            .asks_to_quit = &asks_to_quit,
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
    }

    fn take_opener(context: *anyopaque, opener: loop_zig.Opener) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.opener = opener;
        ui.store.windows = .{ .context = ui, .do_now = &open_and_close_now };
        ui.window_at(.main).now.title = .of(opener.title);
        ui.show_menus();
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
        if (!seen.now.is_shown) return null;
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
        // From here on the window may change, and what was read of it is over.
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
    fn is_news(ui: *Ui) void {
        if (ui.reader) |*reader| reader.is_late = true;
    }

    /// What the app asked of its windows. One that cannot open is told as if it closed, and the
    /// others go on.
    fn open_and_close(ui: *Ui) void {
        for (ui.store.take_window_wishes()) |wish| switch (wish) {
            .open => |open| {
                const window = open.window;
                assert(window.index() < windows_max);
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
            .raise => |window| if (ui.opener) |opener| {
                const desktop = if (ui.sources.desktop) |*some| some else null;
                const word = if (desktop) |some| some.take_token() else null;
                opener.raise(opener.context, window, word orelse "");
            },
            .command => |command| ui.control(command.window orelse ui.at, command.what),
        };
    }

    /// Where it cannot be done, the person still finds the window in the desktop.
    fn put_away(ui: *Ui, window: WindowIndex) void {
        const opener = ui.opener orelse return;
        if (opener.hide) |hide| return hide(opener.context, window);
        ui.control(window, .minimize);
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
        assert(window.index() < windows_max);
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
            break :is_late try ui.paint_pieces(drawn, window, scale, target);
        };
        if (ui.is_inspected(drawn.window)) {
            is_late = try ui.inspect(drawn, scale, target) or is_late;
        }
        ui.tell_left_out(window, capacity);
        tell_full_atlas(window, drawn.glyphs);
        tell_full_letters(window, drawn.glyphs);
        tell_letter_left_out(window, drawn.glyphs);
        if (window.now.draws_too_much and !drew_too_much) {
            ui.tell_full(window, .drawing_sheet, ui.drawings.raster.sheet.len);
        }
        // Soon, the letters that did not arrive will be there.
        return if (is_late) .incomplete else if (ui.wants_frame(frame)) .animate else .rest;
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

    /// How much is seen of an image may be up to who uses the app, so this never stops it.
    fn tell_full_atlas(window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        if (window.now.was_atlas_full or !glyphs.has_too_many_pictures()) return;
        window.now.was_atlas_full = true;
        const format = "the images that are seen at once do not fit in an atlas of {d} by {d} " ++
            "pixels, and parts of them are missing. Its size is `pictures_side`";
        const side = glyphs.limits.pictures_side;
        stdx.log.warn(format, .{ side, side });
    }

    /// The same for letters, whose number is also up to the text.
    fn tell_full_letters(window: *AppWindow, glyphs: *const gpu.Glyphs) void {
        if (window.now.was_letters_full or !glyphs.has_too_many_letters()) return;
        window.now.was_letters_full = true;
        const format = "the letters and drawings that are seen at once do not fit in an atlas " ++
            "of {d} by {d} pixels, and some are missing. Its size is `letters_side`, of " ++
            "`limits.glyphs` for the first window and of `other_glyphs` for the others";
        const side = glyphs.limits.letters_side;
        stdx.log.warn(format, .{ side, side });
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
        scale: f32,
        target: *scene.Scene,
    ) error{SceneFull}!bool {
        const frame = &window.frame;
        const items = frame.scene.items();
        // In pieces, because letters that are not there yet are left out: each float starts where
        // the target is when its piece starts.
        const floats_in_scene = frame.floats_in_scene();
        window.now.float_count = @intCast(floats_in_scene.len);
        const kept = &window.kept_ink;
        kept.start(drawn.glyphs, items, scale);
        kept.has_only_boxes = ui.has_only_boxes(frame, items);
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

    fn is_inspected(ui: *const Ui, window: WindowIndex) bool {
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
        const items = inspector.build(ui.frame_of(drawn.window), &ui.store);
        inspector.kept_ink.start(drawn.glyphs, items, scale);
        inspector.kept_ink.has_only_boxes = ui.has_only_boxes(&inspector.frame, items);
        return ui.paint(drawn, &inspector.frame, &inspector.kept_ink, items, 0, target);
    }

    /// Null when the app gets the input.
    fn inspector_hears(ui: *Ui, event: InputEvent) ?Reaction {
        const inspector = ui.inspector orelse return null;
        const app = ui.here();
        const input = event.input;
        const before = inspector.keeps();
        const heard = inspector.hear(event.window, input, event.state, app, &ui.store);
        if (inspector.keeps().is_more_than(before)) {
            // The app will not hear that they are let go.
            ui.held_keys.let_all_go(ui);
            ui.gesture.hold_nothing(ui);
            ui.finger = .{};
        }
        switch (heard) {
            .not_mine => return null,
            .mine => {},
            .open => {
                const said = inspector.report;
                if (said.file.len > 0) {
                    const is_copied = copy(ui, said.place);
                    if (inspector.on_open) |on_open| on_open(said.file, said.line);
                    if (is_copied) inspector.say_copied(&ui.store);
                }
            },
        }
        ui.changed_windows = loop_zig.bit(event.window);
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
        ui.clipboard = clipboard;
        ui.store.clipboard = .{
            .context = ui,
            .copy = &copy,
            .ask = &ask,
            .drag = &start_drag,
            .keep_search = &keep_search,
        };
        ui.store.images = .{
            .context = ui,
            .load = &load_for_view,
            .load_pixels = &load_pixels,
            .forget = &forget_image,
            .show_video = &show_video_for_view,
            .show_native_view = &show_native_view_for_view,
            .copy = &copy_image,
        };
        if (ui.sources.desktop != null) ui.store.desktop = .{
            .context = ui,
            .choose_files = &choose_files,
            .ask_secret = &ask_secret,
            .show_screen = &show_screen,
            .stop_screen = &stop_screen,
            .open_link = &open_link,
            .open_file = &open_file,
            .show_in_folder = &show_in_folder,
            .tell_file = &tell_file,
            .show_notice = &show_notice,
            .close_notice = &close_notice,
            .show_tray = &show_tray,
            .hide_tray = &hide_tray,
            .ask_global_shortcuts = &ask_global_shortcuts,
        };
        ui.store.measure = .{
            .context = ui,
            .size_of = &size_of,
            .scroll_of = &scroll_of,
            .row_place = &row_place,
            .focus = &focus,
        };
        // Who hears that what they held is over may ask for any of these.
        ui.forget_run();
    }

    /// What was of another app that showed the same and ended: its windows, what was held in them
    /// and its clock. What the views have, and who has the focus, stays.
    fn forget_run(ui: *Ui) void {
        // It says so when it starts to run.
        ui.opener = null;
        ui.held_keys.let_all_go(ui);
        ui.gesture.hold_nothing(ui);
        ui.gesture = .{};
        ui.finger = .{};
        ui.written.forget();
        ui.make_active(null);
        ui.focus_window = .main;
        ui.turn_to(.main);
        ui.aim(null);
        ui.window_at(.main).leave_screen();
        for (1..ui.windows.len) |window| ui.forget_window(.of(window));
    }

    fn size_of(context: *anyopaque, id: core.ElementId) ?[2]f32 {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const bounds = ui.frame_showing(id.view).bounds(id) orelse return null;
        return .{ bounds.width, bounds.height };
    }

    /// As it was painted, which is what somebody pressed.
    fn scroll_of(context: *anyopaque, id: core.ElementId) ?[2]f64 {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const entry = ui.frame_showing(id.view).tree.scrolls.find(id) orelse return null;
        return entry.distance();
    }

    fn row_place(context: *anyopaque, id: core.ElementId) ?core.RowPlace {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.frame_showing(id.view).tell_place(id);
    }

    fn focus(context: *anyopaque) ?core.ElementId {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.here().focus.current;
    }

    fn copy(context: *anyopaque, bytes: []const u8) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // It may be a password, so the message says nothing of it.
        ui.clipboard.?.write(.clipboard, bytes) catch |failure| {
            stdx.log.warn("nothing was copied: {t}", .{failure});
            return false;
        };
        return true;
    }

    fn ask(context: *anyopaque, kind: core.PasteKind) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // If another answer is on its way, it is the one that will be pasted.
        _ = switch (kind) {
            .text => ui.clipboard.?.read(.clipboard),
            .picture => ui.clipboard.?.read_picture(),
            .search => ui.clipboard.?.read(.search),
        };
    }

    fn keep_search(context: *anyopaque, bytes: []const u8) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.clipboard.?.write(.search, bytes) catch return false;
        return true;
    }

    fn start_drag(context: *anyopaque, what: stdx.Dragging) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.clipboard.?.drag(ui.at, what) catch |failure| {
            stdx.log.warn("nothing is dragged: {t}", .{failure});
            return false;
        };
        return true;
    }

    fn load_for_view(context: *anyopaque, bytes: []const u8) core.ImageError!core.LoadedImage {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.images.load_with_size(bytes);
    }

    fn load_pixels(context: *anyopaque, pixels: core.Pixels) core.PixelsError!core.Image {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.images.load_rgba(pixels.rgba, pixels.width, pixels.height);
    }

    /// Null shows nothing. The windows that show this one get a frame when the handler ends.
    pub fn show_video(
        ui: *Ui,
        index: stdx.VideoIndex,
        frame: ?stdx.VideoFrame,
    ) stdx.VideoFrame.Error!void {
        try ui.videos.show(index, frame);
        ui.videos_changed |= gpu.video_bit(index);
    }

    /// Null takes it away. It is kept until then.
    pub fn show_native_view(ui: *Ui, index: stdx.NativeViewIndex, object: ?*anyopaque) void {
        ui.native_views.show(index, object);
        ui.native_views_changed = true;
    }

    fn show_native_view_for_view(
        context: *anyopaque,
        index: stdx.NativeViewIndex,
        object: ?*anyopaque,
    ) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.show_native_view(index, object);
    }

    fn show_video_for_view(
        context: *anyopaque,
        index: stdx.VideoIndex,
        frame: ?stdx.VideoFrame,
    ) stdx.VideoFrame.Error!void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        try ui.show_video(index, frame);
    }

    fn forget_image(context: *anyopaque, image: core.Image) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        _ = ui.images.forget(image);
    }

    fn copy_image(context: *anyopaque, image: core.Image) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const file = ui.images.encode(image) orelse return false;
        ui.clipboard.?.write_picture(file) catch |failure| {
            stdx.log.warn("no picture was copied: {t}", .{failure});
            return false;
        };
        return true;
    }

    /// What the desktop calls the window whose input is being answered.
    fn name_here(ui: *Ui) []const u8 {
        const opener = ui.opener orelse return "";
        return opener.name(opener.context, ui.at);
    }

    fn choose_files(
        context: *anyopaque,
        asked: stdx.FilesAsked,
        listener: core.HandlerOf(stdx.FilesAnswer),
    ) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const desktop = &ui.sources.desktop.?;
        if (!desktop.choose_files(ui.at, ui.name_here(), asked)) {
            stdx.log.warn("window {d} waits for the files of another dialog", .{ui.at});
            return;
        }
        ui.window_here().on_files = listener;
    }

    fn ask_secret(
        context: *anyopaque,
        asked: stdx.SecretAsked,
        listener: core.HandlerOf(stdx.SecretAnswer),
    ) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.sources.desktop.?.ask_secret(asked)) {
            stdx.log.warn("the app waits for the answer about another secret", .{});
            return;
        }
        ui.on_secret = .{ .handler = listener, .window = ui.at };
    }

    fn show_screen(
        context: *anyopaque,
        asked: stdx.ScreenAsked,
        listener: core.HandlerOf(stdx.ScreenNews),
    ) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.sources.desktop.?.show_screen(ui.name_here(), asked)) {
            stdx.log.warn("video {d} shows a screen already", .{asked.video});
            return;
        }
        ui.on_screens[asked.video] = .{ .handler = listener, .window = ui.at };
    }

    fn stop_screen(context: *anyopaque, video: stdx.VideoIndex) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (ui.on_screens[video] == null) return;
        ui.on_screens[video] = null;
        ui.sources.desktop.?.stop_screen(video);
        ui.show_video(video, null) catch unreachable;
    }

    /// Hears every picture of a screen that the app sees, to send it or to keep it. Its bytes are
    /// gone when `hear` returns. It runs in the thread of the app, so it should be short.
    pub fn hear_screens(ui: *Ui, hearer: ?ScreenHearer) void {
        ui.screen_hearer = hearer;
    }

    fn open_link(context: *anyopaque, link: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.open_link(ui.name_here(), link);
    }

    fn open_file(context: *anyopaque, path: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.open_file(ui.name_here(), path);
    }

    fn show_in_folder(context: *anyopaque, path: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.show_in_folder(ui.name_here(), path);
    }

    fn tell_file(context: *anyopaque, wish: stdx.FileWish, path: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.tell_file(ui.name_here(), wish, path);
    }

    fn show_notice(
        context: *anyopaque,
        notice: stdx.Notice,
        listener: core.HandlerOf(stdx.NoticeNews),
    ) u32 {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const ticket = ui.sources.desktop.?.show_notice(notice);
        // The same one that the desktop forgets when there are too many.
        var free = &ui.notice_listeners[0];
        for (&ui.notice_listeners) |*one| if (one.ticket < free.ticket) {
            free = one;
        };
        free.* = .{ .ticket = ticket, .window = ui.at, .handler = listener };
        return ticket;
    }

    fn close_notice(context: *anyopaque, ticket: u32) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.close_notice(ticket);
    }

    fn show_tray(
        context: *anyopaque,
        shown: stdx.Tray,
        listener: core.HandlerOf(stdx.TrayNews),
    ) error{TrayFull}!void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.everywhere.show_tray(&ui.sources, shown, listener);
    }

    fn hide_tray(context: *anyopaque) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.everywhere.hide_tray(&ui.sources);
    }

    fn ask_global_shortcuts(
        context: *anyopaque,
        asked: []const stdx.GlobalShortcut,
        listener: core.HandlerOf(stdx.GlobalShortcutNews),
    ) error{ShortcutsFull}!void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.everywhere.ask_global_shortcuts(&ui.sources, asked, listener);
    }

    fn hear_desktop(context: *anyopaque, news: platform.DesktopNews) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        switch (news) {
            .color_scheme => |scheme| {
                ui.store.color_scheme = scheme;
                ui.store.wake_desktop_readers();
                if (ui.is_stopped()) return ui.look();
                const listener = ui.colors_listener orelse return ui.look();
                _ = ui.store.dispatch(listener.with(scheme));
            },
            .reduces_motion => |reduces| {
                ui.store.reduces_motion = reduces;
                ui.store.wake_desktop_readers();
            },
            .text_scale => |scale| {
                ui.store.text_scale = scale;
                ui.store.wake_desktop_readers();
            },
            .title_buttons => |buttons| {
                ui.store.title_buttons = buttons;
                ui.store.wake_desktop_readers();
            },
            .saves_power => |saves| {
                ui.store.saves_power = saves;
                ui.store.wake_desktop_readers();
            },
            .heat => |heat| {
                ui.store.heat = heat;
                ui.store.wake_desktop_readers();
            },
            .sleeps => |sleeps| {
                if (ui.is_stopped()) return .same;
                const listener = ui.sleep_listener orelse return .same;
                _ = ui.store.dispatch(listener.with(sleeps));
            },
            .menu => |action| {
                if (ui.is_stopped()) return .same;
                // The mouse crosses other windows on its way to the menu.
                ui.turn_to(ui.window_of_keys());
                // Whoever answered when the menu opened may be gone.
                _ = ui.store.dispatch(ui.here().answer(action) orelse return .same);
            },
            .links => |links| ui.hear_given(links),
            .keyboard_layout => |name| {
                ui.store.keyboard_layout = .of(name);
                ui.store.wake_desktop_readers();
            },
            .display => |display| {
                ui.store.displays[display.number] = .parse(display.told);
                ui.store.wake_desktop_readers();
            },
            .secret => |secret| ui.hear_secret(secret.answer, secret.told),
            .screen => |screen| ui.hear_screen(screen),
            .files => |files| {
                if (ui.is_stopped()) return .same;
                const window = ui.window_at(files.window);
                const listener = window.on_files orelse return .same;
                window.on_files = null;
                // It may have closed meanwhile.
                ui.turn_to(if (window.now.is_shown) files.window else .main);
                _ = ui.store.dispatch_told(listener.with(files.answer), files.paths);
            },
            .notice => |notice| if (!ui.is_stopped()) ui.hear_notice(notice),
            .tray, .global_shortcut => if (!ui.is_stopped()) ui.hear_everywhere(news),
        }
        return ui.look();
    }

    fn hear_everywhere(ui: *Ui, news: platform.DesktopNews) void {
        ui.turn_to(ui.window_of_keys());
        ui.everywhere.hear(&ui.store, news);
    }

    fn hear_secret(ui: *Ui, answer: stdx.SecretAnswer, told: []const u8) void {
        // The one that hears it may ask for the next one, which goes where this one was.
        var room: [stdx.secret_told_max]u8 = undefined;
        @memcpy(room[0..told.len], told);
        defer std.crypto.secureZero(u8, room[0..told.len]);
        ui.sources.desktop.?.close_secret();
        const listener = ui.on_secret orelse return;
        ui.on_secret = null;
        if (ui.is_stopped()) return;
        // It may have closed meanwhile.
        ui.turn_to(if (ui.window_at(listener.window).now.is_shown) listener.window else .main);
        _ = ui.store.dispatch_told(listener.handler.with(answer), room[0..told.len]);
    }

    fn hear_screen(ui: *Ui, news: stdx.ScreenNews) void {
        const video: stdx.VideoIndex = @intCast(news.video);
        const listener = if (ui.on_screens[video]) |*one| one else return;
        var told = news;
        if (news.what == .shown) {
            const size = [2]u16{ news.width, news.height };
            if (ui.show_picture(video, size)) {
                if (std.meta.eql(listener.size, size)) return;
                listener.size = size;
            } else {
                ui.sources.desktop.?.stop_screen(video);
                told = .{ .what = .too_large, .video = video };
            }
        }
        const heard = listener.*;
        if (told.what != .shown) {
            ui.show_video(video, null) catch unreachable;
            ui.on_screens[video] = null;
        }
        if (ui.is_stopped()) return;
        // It may have closed meanwhile.
        ui.turn_to(if (ui.window_at(heard.window).now.is_shown) heard.window else .main);
        _ = ui.store.dispatch(heard.handler.with(told));
    }

    /// False when it does not fit. A recording only has its size.
    fn show_picture(ui: *Ui, video: stdx.VideoIndex, size: [2]u16) bool {
        if (!ui.videos.fits_screen(video, size[0], size[1])) return false;
        const frame = ui.sources.desktop.?.screen_frame(video) orelse return true;
        if (ui.screen_hearer) |hearer| hearer.hear(hearer.context, video, &frame);
        ui.show_video(video, frame) catch return false;
        return true;
    }

    /// Also when nothing was given: then the person only wants to see the app.
    fn hear_given(ui: *Ui, links: []const u8) void {
        if (ui.sources.desktop) |*desktop| if (desktop.take_token()) |token| {
            if (ui.opener) |opener| opener.raise(opener.context, .main, token);
        };
        if (ui.is_stopped()) return;
        _ = ui.store.dispatch_told(ui.links_listener orelse return, links);
    }

    fn hear_notice(ui: *Ui, news: stdx.NoticeNews) void {
        const listener = for (&ui.notice_listeners) |*one| {
            if (one.ticket == news.ticket) break one;
        } else return;
        ui.turn_to(listener.window);
        if (news.what == .opened) if (ui.sources.desktop.?.take_token()) |token| {
            if (ui.opener) |opener| opener.raise(opener.context, ui.at, token);
        };
        const handler = listener.handler.with(news);
        if (news.what == .closed) listener.* = .{};
        _ = ui.store.dispatch(handler);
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
        ui.store.paste(kind, said, switch (answer.result) {
            .text, .picture => |bytes| bytes,
            else => "",
        });
        return ui.look();
    }

    /// Something from another program is over a window, or was let go in it.
    fn hear_drop(context: *anyopaque, window: WindowIndex, news: platform.DropNews) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.window_at(window).now.is_shown or ui.is_stopped()) return .same;
        ui.turn_to(window);
        switch (news) {
            .over => |over| {
                ui.aim(ui.here().drop_target(over.at.x, over.at.y, over.kinds));
            },
            .left => ui.aim(null),
            .dropped => |dropped| {
                const kinds: stdx.DropKinds = switch (dropped.kind) {
                    .files => .{ .files = true },
                    .text => .{ .text = true },
                };
                const target = ui.here().drop_target(dropped.at.x, dropped.at.y, kinds);
                ui.aim(null);
                // It took a while to arrive, and there may be something else there now.
                if (target) |some| _ = ui.store.dispatch_told(some.handler, dropped.bytes);
            },
        }
        return ui.look();
    }

    /// Who would take what is being dragged. The other program is told only when that changes.
    fn aim(ui: *Ui, target: ?core.DropTarget) void {
        const before = ui.aimed;
        const is_same = if (before) |old|
            if (target) |new| std.meta.eql(old.id, new.id) and old.kind == new.kind else false
        else
            target == null;
        ui.aimed = target;
        ui.aimed_window = ui.at;
        if (is_same) return;
        if (before) |old| if (old.told(false)) |handler| {
            _ = ui.store.dispatch(handler);
        };
        if (target) |new| if (new.told(true)) |handler| {
            _ = ui.store.dispatch(handler);
        };
        ui.control(ui.at, .{ .take_drop = if (target) |new| new.kind else null });
    }

    /// The window under what is dragged closed. The other program has nobody to hear it from, and
    /// would say it late or never.
    fn lose_aim(ui: *Ui) void {
        if (!ui.is_aim_lost) return;
        ui.is_aim_lost = false;
        const old = ui.aimed orelse return;
        ui.aimed = null;
        if (old.told(false)) |handler| _ = ui.store.dispatch(handler);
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
        // The focus may be somewhere else now.
        return ui.look();
    }

    /// Somebody looks at another moment of the app, which does not hear anything meanwhile.
    fn is_stopped(ui: *const Ui) bool {
        return if (ui.inspector) |inspector| inspector.is_in_the_past() else false;
    }

    /// After something ran. Whether a window has to change, and in `changed_windows` which ones.
    fn look(ui: *Ui) Reaction {
        // Who hears that a window did not open may ask for another one, but not for ever.
        for (0..windows_max) |_| {
            ui.do_wishes();
            if (!ui.has_unheard()) break;
        }
        ui.take_marks();
        ui.changed_windows = 0;
        for (ui.windows, 0..) |*some, window| {
            const shows_new = some.now.videos_named & ui.videos_changed != 0;
            // They are placed after a frame, and changing one is rare.
            const has_changed = some.frame.has_changed or shows_new or ui.native_views_changed;
            if (has_changed) ui.changed_windows |= loop_zig.bit(.of(window));
        }
        ui.videos_changed = 0;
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
        for (ui.windows) |*some| ui.tell_hover(&some.frame);
        if (ui.shortcuts_shown != ui.store.shortcuts_change) ui.show_menus();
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
        if (ui.is_aim_lost) return true;
        for (ui.windows) |*some| {
            if (some.is_unheard) return true;
        }
        return false;
    }

    /// An app that is stopped hears of its windows when it goes on.
    fn tell_closed(ui: *Ui) void {
        if (ui.is_stopped()) return;
        ui.lose_aim();
        for (ui.windows) |*some| {
            if (!some.is_unheard) continue;
            some.is_unheard = false;
            _ = ui.store.dispatch(some.on_closed orelse continue);
        }
    }

    fn tell_hover(ui: *Ui, frame: *core.Frame) void {
        const news = frame.take_hover_news();
        if (news.gone) |handler| _ = ui.store.dispatch(handler);
        if (news.come) |handler| _ = ui.store.dispatch(handler);
        const insides = frame.take_inside_news();
        for (insides.items()) |handler| _ = ui.store.dispatch(handler);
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
        if (handler) |found| _ = ui.store.dispatch(found);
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
        if (ui.chord) |chord| first = @min(first orelse chord.due_ns, chord.due_ns);
        if (ui.gesture.turning) |turning| first = @min(first orelse turning.due_ns, turning.due_ns);
        for (ui.windows) |*some| {
            const due_ns = some.now.images_due_ns orelse continue;
            first = @min(first orelse due_ns, due_ns);
        }
        return first;
    }

    fn pass_time(context: *anyopaque, time_ns: u64) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const is_stopped_now = ui.is_stopped();
        // Nobody waits less because somebody looked at the past.
        if (is_stopped_now) ui.store.timers.move_to(time_ns);
        var has_run = false;
        while (!is_stopped_now) switch (ui.store.pass_time_until_asked(time_ns)) {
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
        if (ui.chord) |chord| if (chord.due_ns <= time_ns) {
            ui.end_chord();
            has_run = true;
        };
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
        // What cannot run is counted there.
        _ = ui.store.dispatch_told(listener.with(message.what), message.bytes);
        return ui.look();
    }

    fn tell_time(context: *anyopaque, seconds: u64) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (ui.is_stopped()) return .same;
        const listener = ui.time_listener orelse return .same;
        _ = ui.store.dispatch(listener.with(seconds));
        return ui.look();
    }

    /// The views that read whether their window is the active one are described again.
    fn make_active(ui: *Ui, active: ?WindowIndex) void {
        if (ui.active == active) return;
        ui.active = active;
        ui.is_news();
        for (ui.windows, 0..) |*window, index| {
            window.now.state.is_active = active == WindowIndex.of(index);
        }
        ui.store.wake_window_readers();
    }

    fn hear_caps_lock(ui: *Ui, is_on: bool) void {
        if (ui.store.has_caps_lock == is_on) return;
        ui.store.has_caps_lock = is_on;
        ui.store.wake_desktop_readers();
    }

    /// What was being written, or half of a shortcut.
    fn forget_keys(ui: *Ui) void {
        ui.forget_chord();
        ui.here().end_composition();
        ui.written.forget();
    }

    /// The state says where the pointer is in the whole app, and each window only cares when it is
    /// in that one: a key goes to where one writes, and the mouse may be over another window.
    fn place_pointer(ui: *Ui, event: InputEvent) void {
        const state = event.state;
        switch (event.input) {
            .pointer_entered, .pointer_moved, .button_pressed, .button_released => {
                ui.lost_pointers.unset(event.window.index());
            },
            .scrolled, .pinched, .pushed => ui.lost_pointers.unset(event.window.index()),
            // What was lost may be that it left another window, or that a button went up there.
            .reset => return for (ui.windows, 0..) |*window, index| {
                window.frame.hover(ui.pointer_in(.of(index), state));
                window.frame.hold(false);
            },
            else => {},
        }
        ui.here().hover(ui.pointer_in(event.window, state));
    }

    fn pointer_in(
        ui: *const Ui,
        window: WindowIndex,
        state: *const platform.InputState,
    ) MaybePointer {
        const at = state.pointer orelse return null;
        if (state.pointer_window != window) return null;
        if (ui.lost_pointers.isSet(window.index())) return null;
        return .{ .x = at.x, .y = at.y };
    }

    fn receive(context: *anyopaque, event: InputEvent) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.focus_window = event.state.focus_window;
        ui.make_active(if (event.state.focused) event.state.focus_window else null);
        ui.hear_caps_lock(event.state.caps_lock);
        ui.turn_to(event.window);
        ui.store.modifiers = event.state.modifiers;
        defer ui.store.modifiers = .{};
        if (ui.inspector_hears(event)) |reaction| return reaction;
        ui.place_pointer(event);
        ui.held_keys.hear(ui, event);
        // There is only one thing to hold, and it is of who came first.
        const is_of_finger = ui.finger.is_holding(&ui.gesture);
        switch (event.input) {
            .button_pressed => |button| if (ui.hear_button(button, event, is_of_finger)) {
                return ui.look();
            },
            .button_released => |button| {
                if (button == .left) ui.here().hold(false);
                if (button == .left and !is_of_finger) ui.gesture.let_go(ui, event.state);
            },
            .pointer_entered => |point| ui.move_over(point),
            .pointer_moved => |point| {
                if (!is_of_finger) ui.gesture.move(ui, point, event.time_ns);
                ui.move_over(point);
            },
            .pointer_left => {
                ui.here().hold(false);
                if (!is_of_finger) ui.gesture.hold_nothing(ui);
            },
            .reset => {
                ui.push_nothing(null);
                ui.gesture.hold_nothing(ui);
                ui.forget_keys();
            },
            .finger_pressed, .finger_moved => ui.finger.hear(ui, event),
            .finger_released, .finger_cancelled => ui.finger.hear(ui, event),
            .focus_lost => {
                ui.forget_keys();
                // As a press in another app: what floats closes.
                const every = ui.here().every_float();
                for (every.handlers[0..every.count]) |handler| _ = ui.store.dispatch(handler);
            },
            .text_written => |piece| {
                // That letter was written before.
                ui.end_chord();
                if (ui.written.add(&piece)) |text| _ = ui.write(text, .input_method);
            },
            .key_pressed => |press| ui.press_in_chord(press, event.time_ns),
            // The first key of a shortcut of two is held while the second one is looked for.
            .key_repeated => |press| if (ui.chord == null) ui.press_key(press, .held),
            .scrolled => |distance| ui.wheel(distance, event.state),
            .pinched => |change| if (event.state.pointer) |point| ui.pinch(point, change),
            .pushed => |force| ui.hear_push(force, event.state.pointer),
            else => {},
        }
        if (ui.hides_pointer) ui.hide_pointer(event.input);
        ui.tell_modifiers(event.state.modifiers);
        return ui.look();
    }

    /// Whether something that floats took it, which a press outside only closes.
    fn hear_button(
        ui: *Ui,
        button: platform.Button,
        event: InputEvent,
        is_of_finger: bool,
    ) bool {
        ui.forget_chord();
        if (button == .left) ui.here().hold(true);
        if (ui.here().hush_hover()) |handler| _ = ui.store.dispatch(handler);
        if (ui.close_floats(event.state)) return true;
        if (button != .left) {
            ui.press_other(button, event.state);
        } else if (!is_of_finger) {
            // From here on it is of the mouse, whatever the finger was about to do.
            ui.finger = .{};
            ui.gesture.press(ui, event);
        }
        return false;
    }

    fn hide_pointer(ui: *Ui, input: platform.Input) void {
        switch (input) {
            .text_written => ui.is_pointer_hidden = ui.here().is_writing(),
            .key_pressed => |press| if (press.text.size > 0 and ui.here().is_writing()) {
                ui.is_pointer_hidden = true;
            },
            .pointer_moved, .pointer_entered, .pointer_left => ui.is_pointer_hidden = false,
            .button_pressed, .scrolled, .focus_lost, .reset => ui.is_pointer_hidden = false,
            else => {},
        }
    }

    /// Only when they are others. A reset and the end of the focus change them too.
    fn tell_modifiers(ui: *Ui, held: stdx.Modifiers) void {
        const listener = ui.modifiers_listener orelse return;
        if (ui.modifiers_told == held) return;
        ui.modifiers_told = held;
        _ = ui.store.dispatch(listener.with(held));
    }

    fn wheel(ui: *Ui, distance: platform.Point, state: *const platform.InputState) void {
        const point = state.pointer orelse return;
        const held = state.modifiers;
        // As everywhere: a wheel that only goes up and down goes sideways with shift.
        const is_turned = held.shift and distance.x == 0;
        const handler = ui.here().wheel(point.x, point.y, if (is_turned)
            .{ .x = distance.y }
        else
            .{ .x = distance.x, .y = distance.y }, held) orelse return;
        _ = ui.store.dispatch(handler);
    }

    fn move_over(ui: *Ui, point: platform.Point) void {
        if (ui.here().move_over(point.x, point.y)) |handler| _ = ui.store.dispatch(handler);
    }

    fn pinch(ui: *Ui, point: platform.Point, pinched: platform.Pinch) void {
        const what: core.Pinched.What = switch (pinched.what) {
            inline else => |what| @field(core.Pinched.What, @tagName(what)),
        };
        const handler = ui.here().pinch(point.x, point.y, what, pinched.scale) orelse return;
        _ = ui.store.dispatch(handler);
    }

    fn hear_push(ui: *Ui, force: platform.Push, pointer: ?platform.Point) void {
        if (force.depth == .none) return ui.push_nothing(pointer);
        if (pointer) |point| ui.push(point, force);
    }

    fn push(ui: *Ui, point: platform.Point, pushed: platform.Push) void {
        const depth: core.Pushed.Depth = switch (pushed.depth) {
            inline else => |depth| @field(core.Pushed.Depth, @tagName(depth)),
        };
        const under = ui.here().pushed_at(point.x, point.y) orelse return;
        // It goes on with who heard it start, and only there.
        const id = ui.pushed orelse under;
        if (!std.meta.eql(id, under)) return;
        ui.pushed = id;
        const at: [2]f32 = .{ point.x, point.y };
        const handler = ui.here().push(id, at, depth, pushed.amount) orelse return;
        // It was the second click that somebody heard, so letting go is not also the first one.
        if (depth == .deep) ui.gesture.pressed = null;
        _ = ui.store.dispatch(handler);
    }

    /// Who heard that it is pressed hears that it is not, wherever the pointer is now.
    fn push_nothing(ui: *Ui, pointer: ?platform.Point) void {
        const id = ui.pushed orelse return;
        ui.pushed = null;
        const point: platform.Point = pointer orelse .{ .x = 0, .y = 0 };
        const at: [2]f32 = .{ point.x, point.y };
        const handler = ui.frame_showing(id.view).push(id, at, .none, 0) orelse return;
        _ = ui.store.dispatch(handler);
    }

    fn press_other(ui: *Ui, button: platform.Button, state: *const platform.InputState) void {
        const point = state.pointer orelse return;
        // The kernel calls `side` what every desktop uses to go back.
        const what: core.Pressed.Button = switch (button) {
            .right => .right,
            .middle => .middle,
            .side, .back => .back,
            .extra, .forward => .forward,
            else => .other,
        };
        const handler = ui.here().press(point.x, point.y, what) orelse {
            if (what != .right or !ui.here().moves_window(point.x, point.y)) return;
            return ui.control(ui.at, .{ .show_menu = .{ whole(point.x), whole(point.y) } });
        };
        _ = ui.store.dispatch(handler);
    }

    /// The first key of a shortcut of two only waits. If the second one is none that goes with it,
    /// or takes too long, it does what it does alone (ADR 0109).
    fn press_in_chord(ui: *Ui, press: platform.KeyPress, time_ns: u64) void {
        // A modifier alone, which the second key may need.
        const stroke = press.stroke orelse {
            if (press.text.size > 0) ui.end_chord();
            return ui.press_key(press, .first);
        };
        if (ui.chord) |chord| {
            if (ui.try_shortcuts(ui.store.shortcuts, chord.press.stroke.?, stroke)) {
                ui.chord = null;
                return;
            }
            ui.end_chord();
        }
        const starts = for (ui.store.shortcuts) |shortcut| {
            if (shortcut.then == null or !std.meta.eql(shortcut.stroke, stroke)) continue;
            if (ui.here().answer(shortcut.action) != null) break true;
        } else false;
        if (!starts) return ui.press_key(press, .first);
        ui.chord = .{
            .press = press,
            .window = ui.at,
            .due_ns = time_ns + Chord.wait_ns,
        };
    }

    fn end_chord(ui: *Ui) void {
        const chord = ui.chord orelse return;
        ui.chord = null;
        const before = ui.at;
        ui.turn_to(chord.window);
        defer ui.turn_to(before);
        ui.press_key(chord.press, .first);
    }

    /// Nobody waits for the second key any more, and the first one does nothing. But a letter that
    /// somebody wrote is still written.
    fn forget_chord(ui: *Ui) void {
        const chord = ui.chord orelse return;
        ui.chord = null;
        const before = ui.at;
        ui.turn_to(chord.window);
        defer ui.turn_to(before);
        _ = ui.write(chord.press.text.slice(), .key);
    }

    /// Shortcuts go first, then what every window does, and what is left is writing (ADR 0020).
    fn press_key(ui: *Ui, press: platform.KeyPress, time: enum { first, held }) void {
        if (press.stroke) |stroke| {
            // The app may give other keys to the fields, or use theirs for something else.
            if (ui.try_shortcuts(ui.store.shortcuts, stroke, null)) return;
            // Or the person left it without anything to do, and then it only writes.
            if (ui.does_nothing(stroke)) {
                _ = ui.write(press.text.slice(), .key);
                return;
            }
            const lists = [_][]const core.Shortcut{
                elements.menu_shortcuts,
                elements.text_shortcuts,
                elements.area_shortcuts,
                elements.control_shortcuts,
            };
            for (lists) |list| {
                if (ui.try_shortcuts(list, stroke, null)) return;
            }
            if (stroke.symbol == .tab) {
                const modifiers = stroke.modifiers;
                const is_back = std.meta.eql(modifiers, .{ .shift = true });
                if (is_back or std.meta.eql(modifiers, .{})) return ui.move_focus(is_back);
            }
        }
        if (ui.write(press.text.slice(), .key)) return;
        // Holding it is one click, or what it runs would run again and again.
        if (time == .held) return;
        const stroke = press.stroke orelse return;
        // As a click on what has the focus. If it writes, these are letters like any other.
        const space: stdx.Symbol = .of(' ');
        const is_press = stroke.symbol == .enter or stroke.symbol == space;
        if (!is_press or !std.meta.eql(stroke.modifiers, .{})) return;
        if (ui.here().click_focus()) |handler| _ = ui.store.dispatch(handler);
    }

    fn does_nothing(ui: *const Ui, stroke: stdx.Stroke) bool {
        for (ui.store.shortcuts) |shortcut| {
            if (shortcut.then != null or !std.meta.eql(shortcut.stroke, stroke)) continue;
            if (std.meta.eql(shortcut.action, .nothing)) return true;
        }
        return false;
    }

    /// What an element floats closes when the focus leaves it.
    fn move_focus(ui: *Ui, is_back: bool) void {
        const frame = ui.here();
        // It may have opened after the last frame. A refused one is told, and the focus moves.
        if (frame.has_changed) _ = ui.lay_out(ui.at);
        const before = frame.focus.current;
        frame.move_focus(if (is_back) .backward else .forward);
        const left = frame.left_floats(before orelse return);
        for (left.handlers[0..left.count]) |handler| _ = ui.store.dispatch(handler);
    }

    /// False when nobody answers.
    fn try_shortcuts(
        ui: *Ui,
        list: []const core.Shortcut,
        stroke: stdx.Stroke,
        then: ?stdx.Stroke,
    ) bool {
        for (list) |shortcut| {
            if (!std.meta.eql(shortcut.stroke, stroke)) continue;
            if (!std.meta.eql(shortcut.then, then)) continue;
            const handler = ui.here().answer(shortcut.action) orelse continue;
            _ = ui.store.dispatch(handler);
            return true;
        }
        return false;
    }

    /// False when nobody writes.
    fn write(ui: *Ui, text: []const u8, by: enum { key, input_method }) bool {
        if (text.len > 0 and ui.here().takes_whole()) {
            const typed: core.Typed = switch (by) {
                .key => .of(text[0..core.Typed.fitting(text)]),
                .input_method => .by_input_method,
            };
            const handler = ui.here().write(typed) orelse return false;
            _ = ui.store.dispatch_told(handler, text);
            return true;
        }
        var rest = text;
        while (rest.len > 0) {
            const size = core.Typed.fitting(rest);
            const handler = ui.here().write(.of(rest[0..size])) orelse return false;
            _ = ui.store.dispatch(handler);
            rest = rest[size..];
        }
        return text.len > 0;
    }

    /// Whether the press was outside of the views that float, which were told.
    pub fn close_floats(ui: *Ui, state: *const platform.InputState) bool {
        const point = state.pointer orelse return false;
        const outside = ui.here().outside_floats(point.x, point.y);
        for (outside.handlers[0..outside.count]) |handler| _ = ui.store.dispatch(handler);
        return outside.count > 0;
    }

    pub fn handler_at(ui: *Ui, state: *const platform.InputState) ?core.Handler {
        const point = state.pointer orelse return null;
        return ui.here().resolve(point.x, point.y);
    }
};

/// Far away is as good as outside of the window.
fn whole(length: f32) i32 {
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
