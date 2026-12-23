//! An app made of entities: joins the store, the retained tree and the loop.
//!
//! A click is resolved against the frame that the user is looking at, which is the last one that
//! the compositor took (A3). What its handler changes is described again in the next frame, and
//! when nothing changed there is no frame (A4).

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const platform = @import("platform");
const elements = @import("elements");
const AppFonts = @import("app_fonts.zig").AppFonts;
const FontOptions = @import("app_fonts.zig").Options;
const ink = @import("ink.zig");
const KeptInk = @import("kept_ink.zig").KeptInk;
const Finger = @import("finger.zig").Finger;
const loop_zig = @import("loop.zig");
const ScreenReader = @import("screen_reader.zig").ScreenReader;
const Seen = @import("atspi/answers.zig").Seen;
const Drawings = @import("drawings.zig").Drawings;
const Images = @import("images.zig").Images;
const Inspector = @import("inspector.zig").Inspector;
const Reload = @import("reload.zig").Reload;
const Written = @import("written.zig").Written;
const InputEvent = loop_zig.InputEvent;
const Reaction = loop_zig.Reaction;
const View = loop_zig.View;
const Wish = loop_zig.Wish;
const assert = stdx.assert;

const windows_max = platform.windows_max;

pub const Ui = struct {
    store: core.Store,
    /// Of the first window, which is the app.
    frame: core.Frame,
    /// Of the other windows that the app may open, reserved in `init` (ADR 0041).
    others: [windows_max - 1]?core.Frame = @splat(null),
    /// What each window painted last, for those that `Options.windows` reserved.
    kept_inks: [windows_max]?KeptInk,
    /// Null in an app that writes nothing.
    fonts: ?*AppFonts,
    images: Images,
    /// For who writes the app. Null in a build that did not ask for it.
    inspector: ?*Inspector = null,
    /// The library whose code takes the place of the one that runs. Null without it.
    reload: ?Reload = null,
    /// When an image that is seen in each window changes.
    images_due_ns: [windows_max]?u64 = @splat(null),
    drawings: Drawings,
    shortcuts: []const core.Shortcut,
    on_refusal: *const fn (core.FrameRefusal) void,
    /// Given to the compositor, which has not taken it yet, for each window.
    on_its_way: [windows_max]?core.FrameNumber = @splat(null),
    /// The window of what is being handled now.
    at: u8 = 0,
    /// The window with the focus, as the last input said.
    focus_window: u8 = 0,
    /// Which windows the last reaction changed, one bit each.
    changed_windows: u8 = 0,
    /// Who hears that a window other than the first one was closed by the user.
    close_listeners: [windows_max]?core.Handler = @splat(null),
    /// A bit for each window that was closed, until its listener hears of it.
    closed_unheard: u8 = 0,
    /// What opens and closes the other windows, from whoever runs the app.
    opener: ?loop_zig.Opener = null,
    /// What the app hears besides its window. Its functions open and close the channels here.
    sources: platform.Sources,
    /// Who hears each channel and the time of day.
    listeners: [platform.channels_max]?core.HandlerOf(platform.ChannelNews) = @splat(null),
    time_listener: ?core.HandlerOf(u64) = null,
    colors_listener: ?core.HandlerOf(stdx.ColorScheme) = null,
    /// Who hears what was chosen, for each window.
    file_listeners: [windows_max]?core.HandlerOf(stdx.FilesAnswer) = @splat(null),
    notice_listeners: [platform.notices_max]NoticeListener = @splat(.{}),
    /// What the button went down on. Letting it go somewhere else is not a click.
    pressed: ?core.Handler = null,
    /// The text where the button went down, while it is held.
    pointing: ?core.ElementId = null,
    /// What hears the pointer while the button is held, such as a slider.
    dragging: ?core.ElementId = null,
    /// The bar of something that scrolls, while the button holds it.
    thumb: ?core.GrabbedThumb = null,
    /// Where the button went down on a title bar, until the pointer moves enough to pull it.
    grip: ?platform.Point = null,
    /// How the desktop shows each window, as it was drawn last.
    window_states: [windows_max]stdx.WindowState = @splat(.{}),
    /// Where the floats of the last scene of each window are in what it drew, for the popups
    /// (ADR 0038).
    float_ranges: [windows_max][platform.popups_max]loop_zig.Float = undefined,
    float_counts: [windows_max]u32 = @splat(0),
    last_press: LastPress = .{},
    clipboard: ?platform.Clipboard = null,
    /// Where the left button went down over something that can be dragged out, and who hears it.
    pulling: ?struct { from: platform.Point, handler: core.Handler } = null,
    /// Who would take what is dragged from another program now.
    aimed: ?core.DropTarget = null,
    /// The one on the screen, and what it is doing.
    finger: Finger = .{},
    /// What an input method is writing, until all of it came.
    written: Written = .{},
    /// Null when no screen reader may read the app.
    reader: ?ScreenReader,
    /// Of the windows, for who does not see them.
    titles: [windows_max]stdx.WindowTitle = @splat(.{}),
    /// Drawn since it opened.
    is_shown: [windows_max]bool = @splat(false),
    /// Whether the last frame of each one was without some image or drawing, for lack of room.
    leaves_out: [windows_max]bool = @splat(false),
    /// The window that has the focus now, if one of them has it.
    active: ?u8 = null,

    pub const Options = struct {
        /// Every type of entity with how many may live at the same time.
        entities: []const core.Kind,
        /// How many entities there may be comes from the list above.
        limits: core.FrameLimits = .{},
        /// Null for an app without texts, which then starts faster.
        fonts: ?FontOptions = .{},
        /// How many images, and how large, `load_image` may keep. None by default.
        images: Images.Limits = .{},
        /// For what is drawn with `Builder.open_drawing`.
        drawings: Drawings.Limits = .{},
        /// The time of day and other programs, for an app that asks for them.
        sources: platform.Sources.Options = .{},
        /// From `core.shortcuts`. When several have the same keys, the first one that somebody
        /// answers.
        shortcuts: []const core.Shortcut = &.{},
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
        window: u8 = 0,
        handler: core.HandlerOf(stdx.NoticeNews) = undefined,
    };

    /// To tell two presses that are one gesture.
    const LastPress = struct {
        time_ns: u64 = 0,
        x: f32 = 0,
        y: f32 = 0,
        count: u32 = 0,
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
        var limits = options.limits;
        limits.entities = 0;
        for (kinds) |kind| limits.entities += kind.entities_max;
        assert(options.windows >= 1);
        assert(options.windows <= windows_max);
        // The window says its size before the first frame.
        var pages: platform.SmallPages = .{ .inner = allocator };
        const small = pages.allocator();
        var frame: core.Frame = try .init(small, limits, .{ .width = 0, .height = 0 });
        errdefer frame.deinit(allocator);
        var others: [windows_max - 1]?core.Frame = @splat(null);
        errdefer for (&others) |*other| if (other.*) |*some| some.deinit(allocator);
        for (others[0 .. options.windows - 1]) |*other| {
            other.* = try .init(small, limits, .{ .width = 0, .height = 0 });
        }
        var kept_inks: [windows_max]?KeptInk = @splat(null);
        errdefer for (&kept_inks) |*kept| if (kept.*) |*some| some.deinit(allocator);
        for (kept_inks[0..options.windows]) |*kept| {
            kept.* = try .init(small, limits.primitives);
        }
        const reload = wanted_reload(&options);
        var sources = try create_sources(allocator, &options, reload != null);
        errdefer sources.deinit(allocator);
        var images: Images = try .init(allocator, options.images);
        errdefer images.deinit(allocator);
        var drawings: Drawings = try .init(allocator, options.drawings);
        errdefer drawings.deinit(allocator);
        var reader: ?ScreenReader = if (sources.voice != null) try .init(allocator) else null;
        errdefer if (reader) |*some| some.deinit(allocator);
        const fonts = if (options.fonts) |wanted| try create_fonts(allocator, wanted) else null;
        if (fonts) |some| {
            frame.text_maker = some.text_maker();
            for (&others) |*other| if (other.*) |*made| {
                made.text_maker = some.text_maker();
            };
        }
        const inspector: ?*Inspector = if (has_inspector)
            try .make(allocator, options.inspector.?, &store, limits)
        else
            null;
        return .{
            .inspector = inspector,
            .reload = reload,
            .store = store,
            .frame = frame,
            .others = others,
            .kept_inks = kept_inks,
            .fonts = fonts,
            .images = images,
            .drawings = drawings,
            .sources = sources,
            .reader = reader,
            .shortcuts = options.shortcuts,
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
        const channel: u8 = @intCast(options.sources.channels.len);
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
        ui.frame.deinit(allocator);
        for (&ui.others) |*other| if (other.*) |*some| some.deinit(allocator);
        for (&ui.kept_inks) |*kept| if (kept.*) |*some| some.deinit(allocator);
        ui.images.deinit(allocator);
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
        ui.frame.set_root(root.view());
    }

    /// Fills another window with this entity, before the platform opens it.
    pub fn show_in(ui: *Ui, window: u8, root: anytype) void {
        ui.frame_of(window).set_root(root.view());
    }

    /// The frame of a window, which `Options.windows` reserved.
    pub fn frame_of(ui: *Ui, window: u8) *core.Frame {
        assert(window < windows_max);
        if (window == 0) return &ui.frame;
        return if (ui.others[window - 1]) |*other| other else unreachable;
    }

    /// `handler` hears that the user closed this window. It is not the first one, whose closing
    /// ends the app.
    pub fn hear_closed(ui: *Ui, window: u8, handler: core.Handler) void {
        assert(window > 0);
        ui.close_listeners[window] = handler;
    }

    /// The frame of the window that is being handled now.
    pub fn here(ui: *Ui) *core.Frame {
        return ui.frame_of(ui.at);
    }

    /// Input, and what is described, is of this window from here on.
    fn turn_to(ui: *Ui, window: u8) void {
        ui.at = window;
        ui.store.window_state = ui.window_states[window];
    }

    /// The window that shows a view: the one that is being handled, when several do. Or the first
    /// one, which keeps the wish until it shows it.
    fn window_showing(ui: *Ui, view_handle: stdx.Handle) u8 {
        if (ui.shows(ui.at, view_handle)) return ui.at;
        for (1..windows_max) |window| {
            if (ui.shows(@intCast(window), view_handle)) return @intCast(window);
        }
        return 0;
    }

    fn shows(ui: *Ui, window: u8, view_handle: stdx.Handle) bool {
        if (!ui.is_shown[window]) return false;
        return ui.frame_of(window).tree.find_shown(view_handle) != null;
    }

    fn frame_showing(ui: *Ui, view_handle: stdx.Handle) *core.Frame {
        return ui.frame_of(ui.window_showing(view_handle));
    }

    /// Whoever closed it. Its frame is reserved for another one that opens in its place.
    fn forget_window(ui: *Ui, window: u8) void {
        assert(window > 0);
        ui.forget_frame(window);
        ui.frame_of(window).leave();
        ui.float_counts[window] = 0;
        ui.is_shown[window] = false;
        ui.window_states[window] = .{};
        ui.images_due_ns[window] = null;
        if (ui.sources.desktop) |*desktop| desktop.forget(window);
        if (ui.at == window) {
            ui.hold_nothing();
            ui.turn_to(0);
        }
        ui.is_news();
    }

    fn build(ui: *Ui, window: u8) core.FrameResult {
        const before = ui.store.window_state;
        defer ui.store.window_state = before;
        ui.store.window_state = ui.window_states[window];
        return ui.frame_of(window).build(ui.store.source());
    }

    /// `handler` hears what arrives from this channel. The line is in `context.told()`.
    pub fn listen(ui: *Ui, channel: u8, handler: core.HandlerOf(platform.ChannelNews)) void {
        if (channel >= ui.sources.channels.count) @panic("this channel is not in " ++
            "`Ui.Options.sources.channels`");
        ui.listeners[channel] = handler;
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
            .changed = &changed,
            .closed = &closed,
            .windows = &take_opener,
            .speak = &speak,
            .asked = &do_asked,
            .window_count = ui.window_count(),
            .primitives_max = ui.primitives_max(),
        };
    }

    /// The inspector paints over what the first window has.
    fn primitives_max(ui: *const Ui) u32 {
        var count = ui.frame.scene.primitives.len;
        if (ui.inspector) |inspector| count += inspector.frame.scene.primitives.len;
        return @intCast(count);
    }

    fn window_count(ui: *const Ui) u8 {
        var count: u8 = 1;
        for (&ui.others) |*other| count += @intFromBool(other.* != null);
        return count;
    }

    fn take_opener(context: *anyopaque, opener: loop_zig.Opener) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.opener = opener;
        ui.titles[0] = .of(opener.title);
        // A test that wants to be heard says where.
        if (ui.sources.voice) |*voice| {
            if (opener.is_on_desktop or voice.address != null) voice.start();
        }
    }

    fn speak(context: *anyopaque, queue: *platform.EventQueue) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const reader = if (ui.reader) |*some| some else return;
        const voice = &ui.sources.voice.?;
        reader.speak(voice, .{
            .name = if (voice.name.len > 0) voice.name else ui.titles[0].slice(),
            .active = ui.active,
            .context = ui,
            .see = &see,
        }, queue);
    }

    /// A window as it is now, also when what changed was not drawn yet: then it is laid out in a
    /// frame that nobody sees, and the next one shows it.
    fn see(context: *anyopaque, window: u8) ?Seen {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.is_shown[window]) return null;
        const frame = ui.frame_of(window);
        if (frame.root == null or frame.tree.root == layout.none) return null;
        const reading = ui.read(window) orelse laid_out: {
            if (!ui.lay_out(window)) return null;
            break :laid_out ui.read(window) orelse return null;
        };
        // One without a title is the app.
        const title = ui.titles[window].slice();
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
        // From here on the window may change, and what was read of it is over.
        if (asked.what != .click and takes_focus) ui.here().ask_focus(id.?);
        switch (asked.what) {
            .click => if (click) |handler| {
                _ = ui.store.dispatch(handler);
            },
            .focus => {},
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

    /// What the app asked of its windows. A window that cannot open is told as a warning, and the
    /// others go on.
    fn open_and_close(ui: *Ui) void {
        for (ui.store.take_window_wishes()) |wish| switch (wish) {
            .open => |open| {
                const window = open.window;
                assert(window < windows_max);
                assert(ui.others[window - 1] != null);
                ui.frame_of(window).set_root(open.root);
                ui.titles[window] = .of(open.asked.title);
                const opener = ui.opener orelse continue;
                const asked = open.asked;
                const size = asked.size;
                const options: loop_zig.WindowOptions = .{
                    .title = asked.title,
                    .size = size,
                    .dialog = asked.is_dialog,
                    .title_bar = asked.title_bar,
                    .size_min = asked.size_min,
                };
                opener.open(opener.context, window, options) catch |failure| {
                    std.log.warn("window {d} did not open: {t}", .{ window, failure });
                };
            },
            .close => |window| {
                ui.forget_window(window);
                const opener = ui.opener orelse continue;
                opener.close(opener.context, window);
            },
            .command => |command| ui.control(command.window orelse ui.at, command.what),
        };
    }

    fn control(ui: *Ui, window: u8, command: stdx.WindowCommand) void {
        assert(window < windows_max);
        if (command == .title) {
            ui.titles[window] = .of(command.title);
            ui.is_news();
        }
        const opener = ui.opener orelse return;
        opener.control(opener.context, window, command);
    }

    fn changed(context: *anyopaque) u8 {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        return ui.changed_windows;
    }

    fn closed(context: *anyopaque, window: u8) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.forget_window(window);
        ui.closed_unheard |= @as(u8, 1) << @intCast(window);
        return ui.look();
    }

    fn floats(context: *anyopaque, window: u8, written: *[platform.popups_max]loop_zig.Float) u32 {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        // In the window, where what is painted over them can be seen.
        const count = if (ui.is_inspected(window)) 0 else ui.float_counts[window];
        for (ui.float_ranges[window][0..count], written[0..count]) |range, *float| {
            float.* = range;
        }
        return count;
    }

    fn pointer_shape(context: *anyopaque, window: u8) stdx.PointerShape {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const frame = ui.frame_of(window);
        if (frame.pointer) |at| if (ui.edge_at(window, at.x, at.y)) |edge| return switch (edge) {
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

    fn writing(context: *anyopaque, window: u8) ?platform.Writing {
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
        const window = drawn.window;
        ui.is_shown[window] = true;
        ui.is_news();
        const frame = ui.frame_of(window);
        const scale = scale_of(drawn.geometry);
        frame.pixels_per_unit = scale;
        frame.resize(.{
            .width = @as(f32, @floatFromInt(drawn.geometry.size.width)) / scale,
            .height = @as(f32, @floatFromInt(drawn.geometry.size.height)) / scale,
        });
        ui.store.wake_moving();
        const state = drawn.geometry.state;
        if (!std.meta.eql(ui.window_states[window], state)) {
            ui.window_states[window] = state;
            ui.store.wake_window_readers();
        }
        ui.take_marks();
        var result = ui.build(window);
        if (result == .refused) {
            ui.on_refusal(result.refused);
            // A frame that was lost before may still be owed.
            result = ui.build(window);
        }
        switch (result) {
            .prepared => |number| {
                assert(ui.on_its_way[window] == null);
                frame.submit(number);
                ui.on_its_way[window] = number;
            },
            // The window needs its content again, for example after losing the graphics device.
            .nothing => {},
            .refused => unreachable,
        }
        if (frame.take_endless_list()) |endless| {
            const format = "a list of {s} is as tall as its rows, so it needs a height of its own";
            const name = ui.store.name_of(endless);
            if (builtin.mode == .debug) std.debug.panic(format, .{name});
            std.log.warn(format ++ ". It shows only the first ones", .{name});
        }
        if (frame.take_restless_list()) |restless| {
            const format = "the rows of a list of {s} are lower than it says, " ++
                "or one is over another, so there are never enough of them";
            const name = ui.store.name_of(restless);
            if (builtin.mode == .debug) std.debug.panic(format, .{name});
            std.log.warn(format ++ ". Some are missing", .{name});
        }
        if (core.take_left_over(&frame.update.builder)) |bytes| platform.give_back(bytes);
        defer ui.images_due_ns[window] = ui.images.take_due();
        var is_late = try ui.paint_pieces(drawn, frame, scale, target);
        if (ui.is_inspected(window)) is_late = try ui.inspect(drawn, scale, target) or is_late;
        ui.tell_left_out(window, target.primitives.len);
        // Soon, the letters that did not arrive will be there. What moves wants the next frame.
        const wants_more = is_late or frame.has_changed or ui.store.moving.count > 0;
        return if (wants_more) .animate else .rest;
    }

    /// Images and drawings that did not fit at the scale of this screen, once until they fit.
    fn tell_left_out(ui: *Ui, window: u8, capacity: usize) void {
        const is_short = ui.kept_inks[window].?.left_out_count > 0;
        defer ui.leaves_out[window] = is_short;
        if (!is_short or ui.leaves_out[window]) return;
        ui.on_refusal(.{ .view = ui.frame_of(window).root.?, .cause = .{ .full = .{
            .pool = .primitives,
            .capacity = @intCast(capacity),
            .requested = @intCast(capacity + 1),
        } } });
    }

    /// The scene of a window, and where each of its floats is in `target`. Returns whether letters,
    /// images or drawings are missing.
    fn paint_pieces(
        ui: *Ui,
        drawn: loop_zig.Frame,
        frame: *const core.Frame,
        scale: f32,
        target: *scene.Scene,
    ) error{SceneFull}!bool {
        const window = drawn.window;
        const items = frame.scene.items();
        // In pieces, because letters that are not there yet are left out: each float starts where
        // the target is when its piece starts.
        const floats_in_scene = frame.floats_in_scene();
        ui.float_counts[window] = @intCast(floats_in_scene.len);
        const kept = &ui.kept_inks[window].?;
        kept.start(drawn.glyphs, items, scale);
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
            const box = floats_in_scene[index - 1].box;
            ui.float_ranges[window][index - 1] = .{
                .box = .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height },
                .first = first,
                .count = target.count - first,
            };
        }
        return is_late;
    }

    fn is_inspected(ui: *const Ui, window: u8) bool {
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
        return ui.paint(drawn, &inspector.frame, &inspector.kept_ink, items, 0, target);
    }

    /// Null when the app gets the input.
    fn inspector_hears(ui: *Ui, event: InputEvent) ?Reaction {
        const inspector = ui.inspector orelse return null;
        const app = ui.here();
        const input = event.input;
        switch (inspector.hear(event.window, input, event.state, app, &ui.store)) {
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
        ui.changed_windows = @as(u8, 1) << @intCast(event.window);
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
        if (ui.fonts == null and ui.images.count == 0 and drawn.used_count == 0) {
            // Boxes alone cost less than finding out which ones changed.
            try target.add_scaled(items, kept.scale);
            kept.forget();
            return false;
        }
        return ink.paint(.{
            .fonts = if (ui.fonts) |fonts| &fonts.composer.fonts else null,
            .images = &ui.images,
            .drawings = &ui.drawings,
            .drawn = drawn,
            .now_ns = drawn_in.time_ns,
        }, drawn_in.glyphs, kept, items, first, target);
    }

    /// What is in a window, for who does not see it. Null until its next frame if something in it
    /// is about to change. It lasts until that frame.
    pub fn read(ui: *Ui, window: u8) ?core.Reading {
        ui.take_marks();
        const before = ui.store.window_state;
        defer ui.store.window_state = before;
        ui.store.window_state = ui.window_states[window];
        return ui.frame_of(window).read(ui.store.source());
    }

    fn take_marks(ui: *Ui) void {
        var views = ui.store.dirty_views();
        while (views.next()) |marked| {
            ui.frame.mark(marked);
            for (&ui.others) |*other| if (other.*) |*frame| frame.mark(marked);
            // Also when it is not open: whoever opens it will ask for its content anyway.
            const was_marked = ui.store.take_dirty(marked);
            assert(was_marked);
        }
    }

    /// The interface stays in its place from here on, so others may point to it.
    fn start(context: *anyopaque, clipboard: platform.Clipboard) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // Those of another app that showed the same and ended.
        for (0..windows_max) |window| ui.forget_frame(window);
        if (ui.reload) |*reload| reload.start(&ui.sources.channels);
        ui.clipboard = clipboard;
        ui.store.clipboard = .{ .context = ui, .copy = &copy, .ask = &ask, .drag = &start_drag };
        ui.store.images = .{
            .context = ui,
            .load = &load_for_view,
            .load_pixels = &load_pixels,
            .forget = &forget_image,
            .copy = &copy_image,
        };
        if (ui.sources.desktop != null) ui.store.desktop = .{
            .context = ui,
            .choose_files = &choose_files,
            .open_link = &open_link,
            .show_notice = &show_notice,
            .close_notice = &close_notice,
        };
        ui.store.measure = .{
            .context = ui,
            .size_of = &size_of,
            .scroll_of = &scroll_of,
            .row_place = &row_place,
            .focus = &focus,
        };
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
        return ui.frame_showing(id.view).row_place(id);
    }

    fn focus(context: *anyopaque) ?core.ElementId {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.here().focus.current;
    }

    fn copy(context: *anyopaque, bytes: []const u8) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // It may be a password, so the message says nothing of it.
        ui.clipboard.?.write(.clipboard, bytes) catch |failure| {
            std.log.warn("nothing was copied: {t}", .{failure});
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
        };
    }

    fn start_drag(context: *anyopaque, what: stdx.Dragging) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.clipboard.?.drag(ui.at, what) catch |failure| {
            std.log.warn("nothing is dragged: {t}", .{failure});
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

    fn forget_image(context: *anyopaque, image: core.Image) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        _ = ui.images.forget(image);
    }

    fn copy_image(context: *anyopaque, image: core.Image) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const file = ui.images.encode(image) orelse return false;
        ui.clipboard.?.write_picture(file) catch |failure| {
            std.log.warn("no picture was copied: {t}", .{failure});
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
            std.log.warn("window {d} waits for the files of another dialog", .{ui.at});
            return;
        }
        ui.file_listeners[ui.at] = listener;
    }

    fn open_link(context: *anyopaque, link: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.open_link(ui.name_here(), link);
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

    fn hear_desktop(context: *anyopaque, news: platform.DesktopNews) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        switch (news) {
            .color_scheme => |scheme| {
                ui.store.color_scheme = scheme;
                ui.store.wake_window_readers();
                if (ui.is_stopped()) return ui.look();
                const listener = ui.colors_listener orelse return ui.look();
                _ = ui.store.dispatch(listener.with(scheme));
            },
            .files => |files| {
                if (ui.is_stopped()) return .same;
                const listener = ui.file_listeners[files.window] orelse return .same;
                ui.file_listeners[files.window] = null;
                // It may have closed meanwhile.
                ui.turn_to(if (ui.is_shown[files.window]) files.window else 0);
                _ = ui.store.dispatch_told(listener.with(files.answer), files.paths);
            },
            .notice => |notice| if (!ui.is_stopped()) ui.hear_notice(notice),
        }
        return ui.look();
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
            .text => .text,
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
    fn hear_drop(context: *anyopaque, window: u8, news: platform.DropNews) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.is_shown[window] or ui.is_stopped()) return .same;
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
        if (is_same) return;
        if (before) |old| if (old.told(false)) |handler| {
            _ = ui.store.dispatch(handler);
        };
        if (target) |new| if (new.told(true)) |handler| {
            _ = ui.store.dispatch(handler);
        };
        ui.control(ui.at, .{ .take_drop = if (target) |new| new.kind else null });
    }

    fn hear(context: *anyopaque, window: u8, outcome: loop_zig.Outcome) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // Drawn with nothing new, so what it shows has a number already.
        const number = ui.on_its_way[window] orelse return .same;
        ui.on_its_way[window] = null;
        const frame = ui.frame_of(window);
        const is_known = switch (outcome) {
            .taken => frame.present(number),
            .lost, .replaced => frame.discard(number),
        };
        assert(is_known);
        // The focus may be somewhere else now.
        return ui.look();
    }

    /// The frame on its way of a surface that is gone: nobody will say what became of it. The next
    /// one shows its content again.
    fn forget_frame(ui: *Ui, window: usize) void {
        const number = ui.on_its_way[window] orelse return;
        ui.on_its_way[window] = null;
        const was_known = ui.frame_of(@intCast(window)).discard(number);
        assert(was_known);
    }

    /// Somebody looks at another moment of the app, which does not hear anything meanwhile.
    fn is_stopped(ui: *const Ui) bool {
        return if (ui.inspector) |inspector| inspector.is_in_the_past() else false;
    }

    /// After something ran. Whether a window has to change, and in `changed_windows` which ones.
    fn look(ui: *Ui) Reaction {
        ui.tell_closed();
        if (ui.store.take_full_kind()) |name| {
            const format = "there is no room for one more {s}: `Ui.Options.entities` says how many";
            std.log.warn(format, .{name});
        }
        if (ui.inspector) |inspector| inspector.remember(&ui.store);
        ui.tell_hover(&ui.frame);
        for (&ui.others) |*other| if (other.*) |*frame| ui.tell_hover(frame);
        if (ui.store.take_focus_wish()) |id| ui.frame_showing(id.view).ask_focus(id);
        if (ui.store.take_reveal_wish()) |wish| ui.frame_showing(wish.list.view).reveal_row(wish);
        if (ui.store.take_row_move()) |wish| ui.move_rows(wish);
        ui.open_and_close();
        ui.take_marks();
        ui.changed_windows = @intFromBool(ui.frame.has_changed);
        for (ui.others, 1..) |other, window| {
            const frame = other orelse continue;
            if (frame.has_changed) ui.changed_windows |= @as(u8, 1) << @intCast(window);
        }
        return if (ui.changed_windows != 0) .changed else .same;
    }

    /// An app that is stopped hears of its windows when it goes on.
    fn tell_closed(ui: *Ui) void {
        if (ui.closed_unheard == 0 or ui.is_stopped()) return;
        const unheard = ui.closed_unheard;
        ui.closed_unheard = 0;
        for (ui.close_listeners, 0..) |listener, window| {
            if (unheard >> @intCast(window) & 1 == 0) continue;
            _ = ui.store.dispatch(listener orelse continue);
        }
    }

    fn tell_hover(ui: *Ui, frame: *core.Frame) void {
        const news = frame.take_hover_news();
        if (news.gone) |handler| _ = ui.store.dispatch(handler);
        if (news.come) |handler| _ = ui.store.dispatch(handler);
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
    pub fn lay_out(ui: *Ui, window: u8) bool {
        ui.take_marks();
        switch (ui.build(window)) {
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
        for (ui.images_due_ns) |due| if (due) |due_ns| {
            first = @min(first orelse due_ns, due_ns);
        };
        return first;
    }

    fn pass_time(context: *anyopaque, time_ns: u64) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const is_stopped_now = ui.is_stopped();
        // Nobody waits less because somebody looked at the past.
        if (is_stopped_now) ui.store.timers.move_to(time_ns);
        const has_run = if (is_stopped_now) false else ui.store.pass_time(time_ns);
        var reaction: Reaction = if (has_run) ui.look() else .same;
        if (reaction == .same) ui.changed_windows = 0;
        for (&ui.images_due_ns, 0..) |*due, window| {
            if (due.* == null or due.*.? > time_ns) continue;
            // Painting it says when the next one is. If nobody does, it is not seen.
            due.* = null;
            ui.changed_windows |= @as(u8, 1) << @intCast(window);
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
        const listener = ui.listeners[message.channel] orelse return .same;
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

    fn receive(context: *anyopaque, event: InputEvent) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.turn_to(event.window);
        ui.focus_window = event.state.focus_window;
        const active: ?u8 = if (event.state.focused) event.state.focus_window else null;
        if (ui.active != active) ui.is_news();
        ui.active = active;
        ui.store.modifiers = event.state.modifiers;
        ui.store.window_state = ui.window_states[event.window];
        defer ui.store.modifiers = .{};
        if (ui.inspector_hears(event)) |reaction| return reaction;
        ui.here().hover(if (event.state.pointer) |at| .{ .x = at.x, .y = at.y } else null);
        switch (event.input) {
            .button_pressed => |button| {
                if (ui.here().hush_hover()) |handler| _ = ui.store.dispatch(handler);
                // A press outside of what floats only closes it, with any button.
                if (ui.close_floats(event.state)) return ui.look();
                if (button == .left) ui.press_left(event) else ui.press_other(button, event.state);
            },
            .button_released => |button| if (button == .left) ui.let_go(event.state),
            .pointer_moved => |point| ui.move_held(point),
            // What was held is cancelled, not finished.
            .pointer_left, .reset => {
                ui.hold_nothing();
                if (event.input == .reset) {
                    ui.here().end_composition();
                    ui.written.forget();
                }
            },
            .finger_pressed, .finger_moved => ui.finger.hear(ui, event),
            .finger_released, .finger_cancelled => ui.finger.hear(ui, event),
            .focus_lost => {
                ui.here().end_composition();
                ui.written.forget();
                // As a press in another app: what floats closes.
                const every = ui.here().every_float();
                for (every.handlers[0..every.count]) |handler| _ = ui.store.dispatch(handler);
            },
            .text_written => |piece| if (ui.written.add(&piece)) |text| {
                _ = ui.write(text, .input_method);
            },
            .key_pressed, .key_repeated => |press| ui.press_key(press),
            .scrolled => |distance| if (event.state.pointer) |point| {
                // As everywhere: a wheel that only goes up and down goes sideways with shift.
                const is_turned = event.state.modifiers.shift and distance.x == 0;
                ui.here().scroll(point.x, point.y, if (is_turned)
                    .{ .x = distance.y }
                else
                    .{ .x = distance.x, .y = distance.y });
            },
            else => {},
        }
        return ui.look();
    }

    pub fn press_left(ui: *Ui, event: InputEvent) void {
        ui.pressed = null;
        const point = event.state.pointer orelse return;
        // Over whatever is painted there, or the window could not be pulled from that side.
        if (ui.edge_at(ui.at, point.x, point.y)) |edge| {
            return ui.control(ui.at, .{ .pull = edge });
        }
        ui.pressed = ui.handler_at(event.state);
        // It is of the window, so the focus stays where it was.
        ui.thumb = ui.here().thumb_at(point.x, point.y);
        if (ui.thumb != null) return;
        ui.here().press_focus(point.x, point.y);
        ui.press_text(point, event);
        // Text that is pointed at is not dragged as well.
        ui.dragging = null;
        if (ui.pointing == null) ui.dragging = ui.here().dragged_at(point.x, point.y);
        ui.drag(point, .press);
        ui.pulling = null;
        if (ui.pointing == null and ui.dragging == null) {
            const handler = ui.here().drag_out_at(point.x, point.y);
            if (handler) |some| ui.pulling = .{ .from = point, .handler = some };
        }
        const is_taken = ui.pressed != null or ui.pointing != null or ui.dragging != null or
            ui.pulling != null;
        ui.grip = null;
        if (is_taken or !ui.here().moves_window(point.x, point.y)) return;
        if (ui.last_press.count == 2) {
            ui.control(ui.at, .{ .maximize = !ui.window_states[ui.at].is_maximized });
        } else {
            // Not yet: a window that starts to move takes the second press of a double one.
            ui.grip = point;
        }
    }

    /// The edge or the corner of the window that is at a point, when pulling it is up to the app.
    fn edge_at(ui: *Ui, window: u8, x: f32, y: f32) ?stdx.WindowEdge {
        if (!ui.window_states[window].has_own_edges) return null;
        const size = ui.frame_of(window).window;
        const thickness = 5;
        // Corners reach further along the edges, or nobody would hit one.
        const corner = 14;
        const is_near = x < thickness or y < thickness or
            x >= size.width - thickness or y >= size.height - thickness;
        if (!is_near) return null;
        const is_left = x < corner;
        const is_right = x >= size.width - corner;
        if (y < corner) return if (is_left) .top_left else if (is_right) .top_right else top: {
            break :top if (y < thickness) .top else null;
        };
        if (y >= size.height - corner) {
            if (is_left) return .bottom_left;
            if (is_right) return .bottom_right;
            return if (y >= size.height - thickness) .bottom else null;
        }
        return if (x < thickness) .left else .right;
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

    /// Shortcuts go first, then what every window does, and what is left is writing (ADR 0020).
    fn press_key(ui: *Ui, press: platform.KeyPress) void {
        if (press.stroke) |stroke| {
            // The app may give other keys to the fields, or use theirs for something else.
            const lists = [_][]const core.Shortcut{
                ui.shortcuts,
                elements.menu_shortcuts,
                elements.text_shortcuts,
                elements.area_shortcuts,
                elements.control_shortcuts,
            };
            for (lists) |list| {
                if (ui.try_shortcuts(list, stroke)) return;
            }
            if (stroke.symbol == .tab) {
                const modifiers = stroke.modifiers;
                if (std.meta.eql(modifiers, .{})) return ui.here().move_focus(.forward);
                if (std.meta.eql(modifiers, .{ .shift = true })) {
                    return ui.here().move_focus(.backward);
                }
            }
        }
        if (ui.write(press.text.slice(), .key)) return;
        const stroke = press.stroke orelse return;
        // As a click on what has the focus. If it writes, these are letters like any other.
        const space: stdx.Symbol = .of(' ');
        const is_press = stroke.symbol == .enter or stroke.symbol == space;
        if (!is_press or !std.meta.eql(stroke.modifiers, .{})) return;
        if (ui.here().click_focus()) |handler| _ = ui.store.dispatch(handler);
    }

    /// False when nobody answers.
    fn try_shortcuts(ui: *Ui, list: []const core.Shortcut, stroke: stdx.Stroke) bool {
        for (list) |shortcut| {
            if (!std.meta.eql(shortcut.stroke, stroke)) continue;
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

    /// Two presses in the same place are a double one, and a third one a triple one.
    fn press_text(ui: *Ui, point: platform.Point, event: InputEvent) void {
        const between_ns = 400 * std.time.ns_per_ms;
        const last = &ui.last_press;
        const is_same = event.time_ns - last.time_ns <= between_ns and
            @abs(point.x - last.x) <= 4 and @abs(point.y - last.y) <= 4;
        const count = if (is_same) last.count % 3 + 1 else 1;
        last.* = .{ .time_ns = event.time_ns, .x = point.x, .y = point.y, .count = count };
        ui.pointing = ui.here().pointed_at(point.x, point.y);
        const id = ui.pointing orelse return;
        const near: core.Near = if (count == 1) .caret else .letter;
        const found = ui.here().point(id, point.x, point.y, near) orelse {
            return ui.here().end_composition();
        };
        // The caret goes somewhere else.
        const pointed: core.Pointed = .{
            .offset = ui.without_composition(id, found.offset),
            .what = switch (count) {
                1 => .press,
                2 => .double_press,
                else => .triple_press,
            },
            .extends = event.state.holds_shift(),
        };
        _ = ui.store.dispatch(pointed.told_to(found.handler));
    }

    /// Ends what an input method composes. A place in the text with it becomes the same place in
    /// the text without it, where what was selected is back.
    fn without_composition(ui: *Ui, id: core.ElementId, offset: u32) u32 {
        const frame = ui.here();
        const before = frame.laid_text(id);
        frame.end_composition();
        const with = before orelse return offset;
        if (with.start == with.end) return offset;
        if (!ui.lay_out(ui.at)) return @min(offset, with.start);
        const after = frame.laid_text(id) orelse return offset;
        const composed = with.end - with.start;
        const returned = (after.size + composed) -| with.size;
        if (offset >= with.end) return offset - composed + returned;
        return @min(offset, with.start);
    }

    /// The left button, or a finger, moved while it is down.
    pub fn move_held(ui: *Ui, point: platform.Point) void {
        if (ui.thumb) |thumb| ui.here().drag_thumb(thumb, point.x, point.y);
        if (ui.grip) |grip| {
            const is_pull = @abs(point.x - grip.x) > pull_min or
                @abs(point.y - grip.y) > pull_min;
            if (is_pull) {
                ui.grip = null;
                ui.control(ui.at, .move);
            }
        }
        if (ui.pointing) |id| ui.drag_text(id, point);
        if (ui.pulling) |pulling| {
            const is_out = @abs(point.x - pulling.from.x) > pull_min or
                @abs(point.y - pulling.from.y) > pull_min;
            if (is_out) {
                ui.pulling = null;
                ui.pressed = null;
                _ = ui.store.dispatch(pulling.handler);
            }
        }
        ui.drag(point, .drag);
    }

    pub fn let_go(ui: *Ui, state: *const platform.InputState) void {
        ui.pointing = null;
        ui.thumb = null;
        ui.grip = null;
        ui.pulling = null;
        if (state.pointer) |point| ui.drag(point, .release);
        ui.dragging = null;
        ui.release(state);
    }

    pub fn hold_nothing(ui: *Ui) void {
        ui.pressed = null;
        ui.pointing = null;
        ui.dragging = null;
        ui.thumb = null;
        ui.grip = null;
        ui.pulling = null;
    }

    /// Whether a finger there takes hold of something at once, and does not scroll.
    pub fn takes_hold(ui: *Ui, point: platform.Point) bool {
        if (ui.edge_at(ui.at, point.x, point.y) != null) return true;
        const frame = ui.here();
        return frame.thumb_at(point.x, point.y) != null or
            frame.dragged_at(point.x, point.y) != null or frame.moves_window(point.x, point.y);
    }

    fn drag_text(ui: *Ui, id: core.ElementId, point: platform.Point) void {
        // After a double press it goes by words, and then what counts is the letter.
        const near: core.Near = if (ui.last_press.count > 1) .letter else .caret;
        const found = ui.here().point(id, point.x, point.y, near) orelse return;
        const dragged: core.Pointed = .{ .offset = found.offset, .what = .drag, .extends = true };
        _ = ui.store.dispatch(dragged.told_to(found.handler));
    }

    /// Whether the press was outside of the views that float, which were told.
    pub fn close_floats(ui: *Ui, state: *const platform.InputState) bool {
        const point = state.pointer orelse return false;
        const outside = ui.here().outside_floats(point.x, point.y);
        for (outside.handlers[0..outside.count]) |handler| _ = ui.store.dispatch(handler);
        return outside.count > 0;
    }

    fn drag(ui: *Ui, point: platform.Point, what: core.Dragged.What) void {
        const id = ui.dragging orelse return;
        const handler = ui.here().drag(id, point.x, point.y, what) orelse return;
        _ = ui.store.dispatch(handler);
    }

    fn release(ui: *Ui, state: *const platform.InputState) void {
        const pressed = ui.pressed orelse return;
        ui.pressed = null;
        const under = ui.handler_at(state) orelse return;
        if (!std.meta.eql(pressed, under)) return;
        // What cannot run is counted there, and the window will show why soon.
        _ = ui.store.dispatch(pressed);
    }

    fn handler_at(ui: *Ui, state: *const platform.InputState) ?core.Handler {
        const point = state.pointer orelse return null;
        return ui.here().resolve(point.x, point.y);
    }
};

/// How far a title bar is pulled before the window moves with it.
const pull_min = 4;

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
    std.log.warn(format ++ ". The window does not show it", values);
}
