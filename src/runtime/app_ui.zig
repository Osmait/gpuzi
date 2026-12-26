//! The interface of an app, as the app sees it: its entities, its windows and what it hears.
//!
//! What it is made of is in `inner`, which is not for apps: any version may change it. So the rest
//! of the framework grows without breaking who uses it (ADR 0075).

const std = @import("std");
const stdx = @import("stdx");
const core = @import("core");
const platform = @import("platform");
const Images = @import("images.zig").Images;
const InnerUi = @import("ui.zig").Ui;
const ScreenHearer = @import("ui.zig").ScreenHearer;
const View = @import("loop.zig").View;
const WindowIndex = stdx.WindowIndex;
const ChannelIndex = platform.ChannelIndex;

pub const Ui = struct {
    inner: InnerUi,

    pub const Options = InnerUi.Options;
    pub const Error = InnerUi.Error;

    /// Reserves everything. Nothing is reserved later.
    pub fn init(allocator: std.mem.Allocator, options: Options) Error!Ui {
        return .{ .inner = try .init(allocator, options) };
    }

    pub fn deinit(ui: *Ui, allocator: std.mem.Allocator) void {
        ui.inner.deinit(allocator);
        ui.* = undefined;
    }

    /// Makes an entity, of one of the types in `Options.entities`. The first ones are made here,
    /// and the rest with `Context.create`.
    pub fn create(ui: *Ui, comptime T: type, value: T) error{EntitiesFull}!core.Entity(T) {
        return ui.inner.store.create(T, value);
    }

    /// To change an entity before the app runs, such as to tie two that name each other. Null when
    /// it is gone. `release` gives it back.
    pub fn lease(ui: *Ui, entity: anytype) ?core.Lease(@TypeOf(entity).Target) {
        return ui.inner.store.lease(entity);
    }

    /// Null when it is gone.
    pub fn read(ui: *const Ui, entity: anytype) ?*const @TypeOf(entity).Target {
        return ui.inner.store.read(entity);
    }

    pub fn destroy(ui: *Ui, entity: anytype) bool {
        return ui.inner.store.destroy(entity);
    }

    /// The element of that view with that key gets the focus, as soon as it is on the screen.
    pub fn ask_focus(ui: *Ui, entity: anytype, key: u64) void {
        ui.inner.store.ask_focus(entity, key);
    }

    /// Fills the first window with this entity.
    pub fn show(ui: *Ui, root: anytype) void {
        ui.inner.show(root);
    }

    /// Fills another window with this entity, before it opens. `Context.open_window` opens one and
    /// fills it.
    pub fn show_in(ui: *Ui, window: WindowIndex, root: anytype) void {
        ui.inner.show_in(window, root);
    }

    /// Keeps the image of a file of any kind that the guide names, for `Element.image`, until
    /// a view forgets it. The file may come from anywhere: a wrong one is an error. One that moves
    /// does so while it is seen. An SVG is drawn again for every size, and one that asks for more
    /// than shapes and gradients is `error.Unsupported`.
    pub fn load_image(ui: *Ui, bytes: []const u8) core.ImageError!core.LoadedImage {
        return ui.inner.images.load_with_size(bytes);
    }

    /// The same for pixels that the app made, such as icons of a few pixels, which a `tint` may
    /// color.
    pub fn load_pixels(ui: *Ui, pixels: core.Pixels) core.PixelsError!core.Image {
        return ui.inner.images.load_rgba(pixels.rgba, pixels.width, pixels.height);
    }

    /// What every element with `Image.video(index)` shows from now on, or nothing. A view does it
    /// with `Context.show_video`.
    pub fn show_video(
        ui: *Ui,
        index: stdx.VideoIndex,
        frame: ?stdx.VideoFrame,
    ) stdx.VideoFrame.Error!void {
        return ui.inner.show_video(index, frame);
    }

    /// Puts an `NSView` of a Mac where the element with `Image.native_view(index)` is. A view does
    /// it with `Context.show_native_view`.
    pub fn show_native_view(ui: *Ui, index: stdx.NativeViewIndex, object: ?*anyopaque) void {
        ui.inner.show_native_view(index, object);
    }

    /// The icon of the app in the tray, from before it runs. A view does it, and changes it, with
    /// `Context.show_tray`, which says the rest.
    pub fn show_tray(
        ui: *Ui,
        tray: stdx.Tray,
        handler: core.HandlerOf(stdx.TrayNews),
    ) error{TrayFull}!void {
        return ui.inner.desktop.everywhere.show_tray(&ui.inner.sources, tray, handler);
    }

    /// The shortcuts that the app hears while any other has the focus, from before it runs. A view
    /// does it with `Context.ask_global_shortcuts`, which says the rest.
    pub fn ask_global_shortcuts(
        ui: *Ui,
        asked: []const stdx.GlobalShortcut,
        handler: core.HandlerOf(stdx.GlobalShortcutNews),
    ) error{ShortcutsFull}!void {
        return ui.inner.desktop.everywhere.ask_global_shortcuts(&ui.inner.sources, asked, handler);
    }

    /// Takes a window off the screen, as `Context.hide_window`. Before the app runs it is how it
    /// starts without one.
    pub fn hide_window(ui: *Ui, window: WindowIndex) void {
        ui.inner.store.wish_window(.{ .hide = window });
    }

    /// `handler` hears that the user closed this window, or that it could not open. It is not the
    /// first one, whose closing ends the app.
    pub fn hear_closed(ui: *Ui, window: WindowIndex, handler: core.Handler) void {
        ui.inner.hear_closed(window, handler);
    }

    /// `handler` is told when the user asks to close this window, which may be the first one, and
    /// the window stays. The app may ask first about what is not saved, and closes it with
    /// `Context.close_window`. Without a handler the window closes.
    pub fn hear_close(ui: *Ui, window: WindowIndex, handler: core.Handler) void {
        ui.inner.hear_close(window, handler);
    }

    /// `handler` hears what arrives from this channel, one of `Options.sources.channels`. The line
    /// is in `Context.told`.
    pub fn listen(
        ui: *Ui,
        channel: ChannelIndex,
        handler: core.HandlerOf(platform.ChannelNews),
    ) void {
        ui.inner.listen(channel, handler);
    }

    /// `handler` is told when the minute changes, and once at the start, with the seconds since
    /// 1970 where the user is. It needs `Options.sources.time_of_day`.
    pub fn hear_time(ui: *Ui, handler: core.HandlerOf(u64)) void {
        ui.inner.hear_time(handler);
    }

    /// `handler` is told whether the person prefers dark or light: when that changes, and at the
    /// start if the desktop says it. For what keeps colors, such as a `TextField`. A view that only
    /// paints with them reads `Context.color_scheme` instead. It needs `Options.sources.desktop`.
    pub fn hear_color_scheme(ui: *Ui, handler: core.HandlerOf(core.ColorScheme)) void {
        ui.inner.hear_color_scheme(handler);
    }

    /// Those of `Options.sources.channels`, for a view that opens and closes them. They stay where
    /// they are while the interface does.
    pub fn channels(ui: *Ui) *platform.Channels {
        return &ui.inner.sources.channels;
    }

    /// Opens a channel whose other end is returned, for a thread of the app that tells how its
    /// work goes. Whoever gets the end closes it. Null when the system gives none, and always in
    /// an app with a script.
    pub fn open_channel_pair(
        ui: *Ui,
        channel: ChannelIndex,
        framing: platform.Framing,
    ) ?platform.ChannelEnd {
        return ui.inner.sources.channels.open_pair(channel, framing);
    }

    /// `handler` is told `true` when the computer is about to sleep, and `false` when it woke up.
    /// To save something before, or to ask a server again after. The computer waits for nobody.
    pub fn hear_sleep(ui: *Ui, handler: core.HandlerOf(bool)) void {
        ui.inner.hear_sleep(handler);
    }

    /// `handler` is told when the app is given links or files to open, and then
    /// `Context.told_links` has them. A Mac gives them by itself. On Linux they are the ones of
    /// `give_to_first`, here or in a process that started later. There are none when somebody only
    /// wanted to see the app, whose first window comes to the front.
    pub fn hear_links(ui: *Ui, handler: core.Handler) void {
        ui.inner.hear_links(handler);
    }

    /// For an app that runs only once. `arguments` are the links and the files that this process
    /// was asked to open. True when another process of the app was there before: it has them now,
    /// so this one has to end. Otherwise it goes on, and hears them itself. Call it once, before
    /// `App.init`, with the `id` of the app in `sources.desktop`.
    ///
    /// It takes 16 KB of links, and an app where they do not fit gets `LinksRefused`.
    pub fn give_to_first(
        ui: *Ui,
        arguments: []const [:0]const u8,
    ) error{LinksRefused}!bool {
        return ui.inner.give_to_first(arguments);
    }

    /// Hears every picture of the screens that the app sees with `Context.show_screen`, to send
    /// them or to keep them. The bytes are gone when `hear` returns. It runs in the thread of the
    /// app, so it should be short.
    pub fn hear_screens(ui: *Ui, hearer: ?ScreenHearer) void {
        ui.inner.hear_screens(hearer);
    }

    /// As `Context.set_shortcuts`, for the ones that were read before the app opens.
    pub fn set_shortcuts(ui: *Ui, list: []const core.Shortcut) error{ShortcutsFull}!void {
        return ui.inner.set_shortcuts(list);
    }

    /// The menus at the top of the screen of a Mac, and the one of its Dock, in place of the ones
    /// before. They have to stay while the app runs. Again when a mark changes: whether something
    /// can be chosen is asked each time that a menu opens. Elsewhere nothing shows them.
    pub fn set_menus(ui: *Ui, menus: stdx.AppMenus) void {
        ui.inner.set_menus(menus);
    }

    /// `handler` is told which modifiers are held each time they change, with no key pressed.
    pub fn hear_modifiers(ui: *Ui, handler: core.HandlerOf(stdx.Modifiers)) void {
        ui.inner.hear_modifiers(handler);
    }

    /// A window as a screen reader finds it. Null when it is not on the screen, or changed since.
    pub fn reading(ui: *Ui, window: WindowIndex) ?core.Reading {
        return ui.inner.read(window);
    }

    /// For `App.init`. The interface must not move while the app runs.
    pub fn view(ui: *Ui) View {
        return ui.inner.view();
    }
};

test "ui: what the inner one offers is offered to apps, or is said here to be of the runtime" {
    const kept_inside = [_][]const u8{
        "close_floats",
        "control",
        "frame_of",
        "frame_showing",
        "clicked_at",
        "here",
        "inspector_hears",
        "is_inspected",
        "is_news",
        "is_stopped",
        "lay_out",
        "look",
        "press_title_bar_twice",
        "raise",
        "turn_to",
        "window_at",
        "window_here",
        "window_showing",
    };
    inline for (comptime std.meta.declarations(InnerUi)) |name| {
        const is_function = @typeInfo(@TypeOf(@field(InnerUi, name))) == .@"fn";
        const is_inside = for (kept_inside) |one| {
            if (std.mem.eql(u8, one, name)) break true;
        } else false;
        if (is_function and !is_inside and !@hasDecl(Ui, name)) {
            std.debug.print("`Ui.{s}` is not for apps yet\n", .{name});
            return error.NotOffered;
        }
    }
}

test "ui: an app gives the other end of a channel to a thread of its own, but not with a script" {
    const Page = struct {
        const Context = core.Context(@This());
        state: struct {} = .{},
        pub fn describe(_: *const @This(), _: *const Context, _: *core.Builder) !void {}
    };
    for ([_]bool{ false, true }) |is_scripted| {
        var ui: Ui = try .init(std.testing.allocator, .{
            .entities = &.{.of(Page, 1)},
            .fonts = null,
            .sources = .{ .channels = &.{16}, .is_scripted = is_scripted },
        });
        defer ui.deinit(std.testing.allocator);
        const end = ui.open_channel_pair(.of(0), .lines);
        try std.testing.expectEqual(!is_scripted, end != null);
        // The script speaks for the other end.
        try std.testing.expect(ui.channels().is_open(.of(0)));
        if (end) |some| {
            defer some.close();
            try std.testing.expect(some.send("half\n"));
        }
    }
}
