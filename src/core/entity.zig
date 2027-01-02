//! Where the state of an app lives (ADR 0005, ADR 0012). Entities of one type share a block of
//! memory reserved at the start, so an entity never moves while it lives.
//!
//! While the inspector remembers the past, `deinit` may run long after the entity was destroyed,
//! and another one may have its place by then (ADR 0066). `data` may point into itself all the
//! same: it is back in its place when `deinit` runs. What somebody else writes in, such as a
//! thread, may not be inside of the entity.
//!
//! An entity is a struct with a `state` without pointers and, if it needs memory of its own, `data`
//! with a `deinit`. With a public `describe` it is also a view. Its public functions of the shape
//! `fn (*T, *Context(T)) void`, with one argument more at most, can be handlers.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Action = @import("shortcuts.zig").Action;
const Answers = @import("keys.zig").Answers;
const ArgumentOf = @import("handler.zig").ArgumentOf;
const Image = @import("element.zig").Image;
const Builder = @import("element.zig").Builder;
const Function = @import("handler.zig").Function;
const ElementId = @import("keys.zig").ElementId;
const Handler = @import("handler.zig").Handler;
const HandlerOf = @import("handler.zig").HandlerOf;
const Dragged = @import("keys.zig").Dragged;
const Hovered = @import("keys.zig").Hovered;
const Pressed = @import("keys.zig").Pressed;
const Pointed = @import("keys.zig").Pointed;
const Typed = @import("keys.zig").Typed;
const Reveals = @import("frame.zig").Reveals;
const RowPlace = @import("measured.zig").RowPlace;
const RowMove = @import("frame.zig").RowMove;
const RowTarget = @import("frame.zig").RowTarget;
const Fingerprint = @import("texts.zig").Fingerprint;
const Telling = @import("telling.zig").Telling;

/// Up or down from a place in a text, by rows as they are seen, or to an end of the one it is in.
pub const RowsAsked = struct {
    to: RowTarget = .rows,
    /// Down when more than zero. Only for `.rows`.
    rows: i32 = 0,
    extends: bool,
    from: u32,
    bytes: []const u8,
    /// Something else moved the caret since the last time, so the column starts where it is now.
    /// Without it, a caret that went away and came back goes to the column of before.
    is_new_column: bool = false,
    /// Said as `Pointed.tag`, to know this answer from a press. Null for the one of the element.
    tag: ?u28 = null,
};

/// How another window of the app looks when it opens (ADR 0041).
pub const WindowAsked = struct {
    /// It is copied, and cut after 255 bytes.
    title: [:0]const u8,
    /// In units of the app, and no side is zero. The desktop may choose another. Nobody looks at it
    /// when `linux.layer` is there, which has its own.
    size: stdx.Size,
    /// It asks something of the first window, which is its parent: the desktop keeps it over it
    /// and of this size, instead of placing it as another window.
    is_dialog: bool = false,
    title_bar: stdx.TitleBarBy = .desktop,
    /// In units of the app. Zero for no limit. A dialog has one size only.
    size_min: stdx.Size = .{ .width = 0, .height = 0 },
    /// Whether it hears the pointer, as `WindowCommand.takes_input`.
    takes_input: bool = true,
    /// Null for the ones of the app. A panel that is clear around what it paints has a transparent
    /// `background` and a `backdrop` that is `.clear`, also when the first window is solid.
    background: ?scene.Color = null,
    backdrop: ?stdx.Backdrop = null,
    /// The screen that it opens in, as `WindowCommand.display`. Null for the one that the desktop
    /// chooses.
    display: ?stdx.DisplayIndex = null,
    linux: Linux = .{},

    /// Only there.
    pub const Linux = struct {
        /// It is a part of the desktop, such as a panel, and has the size that this says. Where a
        /// desktop has none it does not open, and `hear_closed` is told.
        layer: ?stdx.Layer = null,
    };
};

/// Each window may open and close in the same turn, and sixteen is the most an app has.
const window_wishes_max = 32;

/// What the app asked of its windows since the last time somebody looked.
pub const WindowWish = union(enum) {
    open: struct { window: WindowIndex, root: stdx.Handle, asked: WindowAsked },
    close: WindowIndex,
    /// It was asked to close, and stays.
    keep: WindowIndex,
    /// Off the screen, and open.
    hide: WindowIndex,
    /// On the screen again, in front of the others and with the focus.
    raise: WindowIndex,
    /// Into a picture, for whoever asked last.
    paint: struct { window: WindowIndex, handler: HandlerOf(stdx.WindowPicture) },
    /// Null for the window whose input is being answered.
    command: struct { window: ?WindowIndex, what: stdx.WindowCommand },
};
const Source = @import("element.zig").Source;
const Timers = @import("timers.zig").Timers;
const History = @import("history.zig").History;
const TypeId = @import("entity_kind.zig").TypeId;
const alignment_max = @import("entity_kind.zig").alignment_max;
const encode = @import("handler.zig").encode;
const group_of = @import("shortcuts.zig").group_of;
const is_view = @import("entity_kind.zig").is_view;
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

pub const Kind = @import("entity_kind.zig").Kind;

/// More types of entity than this in one app is a mistake.
pub const kinds_max = 256;

/// Names an entity that may be gone. It can be copied and kept anywhere, also in a `state`.
pub fn Entity(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const Target = T;

        handle: stdx.Handle,

        /// For the field `view` of an element.
        pub fn view(entity: Self) stdx.Handle {
            comptime require_view(T);
            return entity.handle;
        }

        /// Calls the public function `name` of the entity. What the function takes besides the
        /// context is what the field has to give: nothing for `on_click`, a `Typed` for `on_text`.
        pub fn on(
            entity: Self,
            comptime name: @EnumLiteral(),
        ) HandlerOf(ArgumentOf(T, @tagName(name))) {
            return .{ .function = .of(T, @tagName(name)), .entity = entity.handle };
        }

        /// With what the function takes said now, for where nothing is given, such as `on_click`.
        pub fn on_with(
            entity: Self,
            comptime name: @EnumLiteral(),
            argument: ArgumentOf(T, @tagName(name)),
        ) Handler {
            return entity.on(name).with(argument);
        }

        /// For the pointer that comes and goes, with a function that takes a `Hovered`. `tag` is
        /// for the app, to tell its elements apart.
        pub fn on_hover(
            entity: Self,
            comptime name: @EnumLiteral(),
            tag: u32,
        ) HandlerOf(Hovered) {
            var handler: HandlerOf(Hovered) = entity.on(name);
            handler.argument = @bitCast(Hovered{ .tag = tag, .is_over = false });
            return handler;
        }

        /// For a press over a text, with a function that takes a `Pointed`. `tag` is for the app,
        /// to tell its texts apart.
        pub fn on_point(
            entity: Self,
            comptime name: @EnumLiteral(),
            tag: u28,
        ) HandlerOf(Pointed) {
            var handler: HandlerOf(Pointed) = entity.on(name);
            const pointed: Pointed = .{ .offset = 0, .what = .press, .extends = false, .tag = tag };
            handler.argument = @bitCast(pointed);
            return handler;
        }

        /// For some actions of an enum, with a function that takes a value of it.
        pub fn answers(
            entity: Self,
            comptime Actions: type,
            comptime actions: []const Actions,
            comptime name: @EnumLiteral(),
        ) Answers {
            const bits = comptime bits: {
                var bits: u64 = 0;
                for (actions) |action| bits |= 1 << Action.of(action).value;
                break :bits bits;
            };
            return .{
                .group = comptime group_of(Actions),
                .actions = bits,
                .handler = @as(HandlerOf(Actions), entity.on(name)).with_number(0),
            };
        }
    };
}

fn require_view(comptime T: type) void {
    if (is_view(T)) return;
    @compileError(@typeName(T) ++ " is not a view: it has no public `describe`");
}

/// What an entity may do while one of its functions runs. `describe` gets it as constant, and then
/// only what changes nothing is left.
pub fn Context(comptime T: type) type {
    return struct {
        const Self = @This();

        /// What the framework keeps. It is not for apps, and any version may change it.
        inner: *Store,
        entity: Entity(T),

        /// The view will be described again. Doing it twice is the same as once.
        pub fn notify(context: *Self) void {
            context.inner.notify(context.entity);
        }

        /// The time of the last event, which is the only clock of an app (ADR 0023).
        pub fn now_ns(context: *const Self) u64 {
            return context.inner.timers.now_ns;
        }

        /// Which of ctrl, shift, alt and super were held during the input that is being answered:
        /// a click with ctrl is a click that sees `.ctrl`. None outside of input.
        pub fn modifiers(context: *const Self) stdx.Modifiers {
            return context.inner.modifiers;
        }

        /// Whether the key that keeps the capitals on is on, while a window of the app has the
        /// focus. A view that reads it is described again when it changes. For a field with a
        /// password.
        pub fn has_caps_lock(context: *const Self) bool {
            return context.reads_desktop() and context.inner.has_caps_lock;
        }

        /// The first key of a shortcut of two, while the second one is waited for. A view that
        /// reads it is described again when it changes. To say that the app waits, and for what.
        pub fn first_key(context: *const Self) ?stdx.Stroke {
            return if (context.reads_desktop()) context.inner.first_key else null;
        }

        /// Describes this view again in the next frame, for something that moves (ADR 0039). It is
        /// asked while describing, for as long as it moves.
        pub fn next_frame(context: *const Self) void {
            context.inner.next_frame(context.entity);
        }

        /// The element of this view with that key gets the focus, as soon as it is on the screen.
        pub fn ask_focus(context: *Self, key: u64) void {
            context.inner.ask_focus(context.entity, key);
        }

        /// The same for an element of another view.
        pub fn ask_focus_of(context: *Self, entity: anytype, key: u64) void {
            context.inner.ask_focus(entity, key);
        }

        /// Who has the focus in the window that is described or answered now. A view that reads it
        /// is described again when the focus moves, also inside of another view.
        pub fn focus(context: *const Self) ?ElementId {
            const store = context.inner;
            store.focus_readers.add(store.live(context.entity.handle) orelse return null);
            if (store.described_window) |window| return window.focus;
            const measure = context.inner.measure orelse return null;
            return measure.focus(measure.context);
        }

        /// Gives the focus back to who had it, as `focus` said it.
        pub fn give_focus(context: *Self, id: ElementId) void {
            context.inner.focus_wish = id;
        }

        /// Window `window`, which is not the first one, opens showing `root`.
        pub fn open_window(
            context: *Self,
            window: WindowIndex,
            root: anytype,
            asked: WindowAsked,
        ) void {
            context.inner.open_window(window, root, asked);
        }

        /// At once, also when `Ui.hear_close` has a handler for it. The first one ends the app.
        pub fn close_window(context: *Self, window: WindowIndex) void {
            context.inner.close_window(window);
        }

        /// The answer of who heard `Ui.hear_close` and does not close, such as when the person
        /// says no to an app that asks whether to save. The end of the session of a Mac or of
        /// Windows, or the Quit of the Dock, waits for the first window, and hears here that it was
        /// cancelled. An app that is still asking says nothing yet. On Linux nobody waits, and it
        /// does nothing.
        pub fn keep_window(context: *Self, window: WindowIndex) void {
            context.inner.wish_window(.{ .keep = window });
        }

        /// Whether who asks wants all of the app to end, and not only its first window closed. Only
        /// for who hears `Ui.hear_close`, while it runs. An app that goes on without a window ends
        /// then, or its person could never end their session. On a Mac it is the Quit of the Dock
        /// and of the menus, and the end of the session, which Windows says too. On Linux nobody
        /// says it, and there the app offers a way to end, such as in the menu of its tray.
        pub fn is_quit_asked(context: *const Self) bool {
            return context.inner.is_quit_asked;
        }

        /// Takes a window off the screen without closing it, also the first one, which is how an
        /// app goes on without any: the rest of it does not notice. `raise_window` brings it back.
        /// The person needs another way to find the app, such as `show_tray`. Where a window cannot
        /// be put away it is minimized. `Ui.hide_window` is for an app that starts without one.
        pub fn hide_window(context: *Self, window: WindowIndex) void {
            context.inner.wish_window(.{ .hide = window });
        }

        /// Brings a window to the front and gives it the focus, also one that was hidden or
        /// minimized. For the answer to what the person did in the tray, or to a global shortcut:
        /// a desktop may refuse it to who asks without a reason.
        pub fn raise_window(context: *Self, window: WindowIndex) void {
            context.inner.wish_window(.{ .raise = window });
        }

        /// Paints what a window shows into a picture, with what floats over it, such as for a file
        /// or for the clipboard. `handler` hears its size after the next frame of the window, and
        /// `context.told()` has its pixels while it runs: red, green, blue and alpha, row after
        /// row, with the colors multiplied by the alpha. When there is none, because the window
        /// closed or the GPU had no room, `WindowPicture.is_painted` says no. A window that is not
        /// seen is painted when it is seen again. Whoever asks again before that is heard instead.
        pub fn paint_window(
            context: *Self,
            window: WindowIndex,
            handler: HandlerOf(stdx.WindowPicture),
        ) void {
            const wish: WindowWish = .{ .paint = .{ .window = window, .handler = handler } };
            context.inner.wish_window(wish);
        }

        /// How the desktop shows the window that is described or answered now. A view that reads it
        /// is described again when it changes.
        pub fn window_state(context: *const Self) stdx.WindowState {
            context.inner.window_readers.add(context.inner.live(context.entity.handle) orelse
                return .{});
            return context.inner.window_state;
        }

        /// Asks the desktop for something, for the window whose input is being answered.
        pub fn ask_window(context: *Self, command: stdx.WindowCommand) void {
            const wish: WindowWish = .{ .command = .{ .window = null, .what = command } };
            context.inner.wish_window(wish);
        }

        /// The same for any window, for what does not answer input.
        pub fn ask_window_in(
            context: *Self,
            window: WindowIndex,
            command: stdx.WindowCommand,
        ) void {
            const wish: WindowWish = .{ .command = .{ .window = window, .what = command } };
            context.inner.wish_window(wish);
        }

        /// The caret of the text of the element with that key goes up or down by rows, as they are
        /// seen, and its `on_point` hears where, as from a press.
        pub fn move_rows(context: *Self, key: u64, move: RowsAsked) void {
            context.inner.move_rows(context.entity, key, move);
        }

        /// The list of this view with that key moves as little as possible to show one row, now or
        /// in the first frame that has it. Up to eight lists can be asked in the same turn.
        pub fn reveal_row(context: *Self, key: u64, row: u32) void {
            context.inner.reveal_row(context.entity, key, row);
        }

        /// Whatever scrolls around the element of this view with that key moves as little as
        /// possible to show all of it, or its start if it does not fit. It waits for the next
        /// layout, so the element may be shown for the first time in this same turn. It shares the
        /// eight wishes of `reveal_row`.
        pub fn reveal(context: *Self, key: u64) void {
            context.inner.reveal(context.entity, key);
        }

        /// What scrolls in the element of this view with that key goes to that place, across and
        /// down from its start, as `scroll_of` says it, or as close as there is content. Now, or in
        /// the first frame that has it. A list with rows of any height has `reveal_row` for this,
        /// and stays where it is. So does everything when one of both is not a number.
        pub fn scroll_to(context: *Self, key: u64, offset: [2]f64) void {
            context.inner.scroll_to(context.entity, key, offset);
        }

        /// Runs a handler of another entity, or of this one, when this function has returned.
        pub fn tell(context: *Self, handler: Handler) void {
            context.inner.tell(handler);
        }

        /// For other programs too. An empty text changes nothing.
        pub fn copy(context: *Self, bytes: []const u8) void {
            _ = context.try_copy(bytes);
        }

        /// The same for a text that goes away once it is copied, as when somebody cuts it. False
        /// when it was not, such as one that does not fit in the limits of the app.
        pub fn try_copy(context: *Self, bytes: []const u8) bool {
            const clipboard = context.inner.clipboard orelse return false;
            return bytes.len > 0 and clipboard.copy(clipboard.context, bytes);
        }

        /// In the function of `on_drag_out`: from here on the person takes this to wherever they
        /// let the button go, also to another program, which gets a copy. False when it cannot be,
        /// such as with paths that do not fit in the limits of the app.
        pub fn start_drag(context: *Self, what: stdx.Dragging) bool {
            const clipboard = context.inner.clipboard orelse return false;
            return clipboard.drag(clipboard.context, what);
        }

        /// The files that came with the call, in the function of `on_drop` when it takes files and
        /// in the one of `choose_files`. They are gone when it returns.
        pub fn told_paths(context: *const Self) stdx.Paths {
            return .{ .rest = context.inner.told };
        }

        /// The links and the files that the system gave to open, in the function of
        /// `Ui.hear_links`. They are gone when it returns.
        pub fn told_links(context: *const Self) stdx.Links {
            return .{ .rest = context.inner.told };
        }

        /// What was looked for last. On a Mac every app has the same one, and elsewhere it is only
        /// of this app. Up to 4,096 bytes. False when it was not kept.
        pub fn keep_search(context: *Self, bytes: []const u8) bool {
            const clipboard = context.inner.clipboard orelse return false;
            return bytes.len > 0 and clipboard.keep_search(clipboard.context, bytes);
        }

        /// Asks for it, as `ask_paste`, whose answer it also takes the place of.
        pub fn ask_search(context: *Self, handler: HandlerOf(PasteAnswer)) void {
            context.inner.ask_paste(.{ .handler = handler, .kind = .search });
        }

        /// Asks for the text that was copied last. `handler` runs later with what became of it,
        /// and the text is in `told()`. Only the last one that asked is answered.
        pub fn ask_paste(context: *Self, handler: HandlerOf(PasteAnswer)) void {
            context.inner.ask_paste(.{ .handler = handler, .kind = .text });
        }

        /// The same for a picture. What is in `told()` is the file of a PNG, or so another program
        /// says: `load_image` finds out. The app says how large in its limits, or gets none.
        pub fn ask_paste_image(context: *Self, handler: HandlerOf(PasteAnswer)) void {
            context.inner.ask_paste(.{ .handler = handler, .kind = .picture });
        }

        /// For other programs too, as a PNG. False when there is no such image, or it does not
        /// fit, and then what was copied before stays.
        pub fn copy_image(context: *Self, image: Image) bool {
            const images = context.inner.images orelse return false;
            return images.copy(images.context, image);
        }

        /// Keeps the image of a file of any kind that the guide names, for `Element.image`.
        /// The file may come from anywhere: a wrong one is an error.
        pub fn load_image(context: *Self, bytes: []const u8) ImageError!LoadedImage {
            const images = context.inner.images orelse return error.ImagesFull;
            return images.load(images.context, bytes);
        }

        /// The same for pixels that the app made.
        pub fn load_pixels(context: *Self, pixels: Pixels) PixelsError!Image {
            const images = context.inner.images orelse return error.ImagesFull;
            return images.load_pixels(images.context, pixels);
        }

        /// Shows a frame in every element with `Image.video(index)`, without describing anything
        /// again. Null shows nothing. What another thread decoded has to arrive with a channel.
        pub fn show_video(
            context: *Self,
            index: stdx.VideoIndex,
            frame: ?stdx.VideoFrame,
        ) stdx.VideoFrame.Error!void {
            const images = context.inner.images orelse return error.NoRoomForVideo;
            return images.show_video(images.context, index, frame);
        }

        /// Puts an `NSView` of a Mac where the element with `Image.native_view(index)` is, over all
        /// that this window paints. It is kept until another one comes, or null. The system draws
        /// it and gives it its input. On Linux there is no such thing, and nothing is seen.
        pub fn show_native_view(
            context: *Self,
            index: stdx.NativeViewIndex,
            object: ?*anyopaque,
        ) void {
            const images = context.inner.images orelse return;
            images.show_native_view(images.context, index, object);
        }

        /// Gives its room to others. An element that still names it draws nothing new.
        pub fn forget_image(context: *Self, image: Image) void {
            const images = context.inner.images orelse return;
            images.forget(images.context, image);
        }

        /// Whether the person prefers light or dark in the whole desktop. A view that reads it is
        /// described again when it changes. The app says in `Sources.Options.desktop` that it
        /// wants to know, as it does for all the rest of the desktop.
        pub fn color_scheme(context: *const Self) stdx.ColorScheme {
            const store = context.inner;
            store.desktop_readers.add(store.live(context.entity.handle) orelse return .unknown);
            return store.color_scheme;
        }

        /// Whether the person asked the desktop for things that do not move. Then what slides or
        /// turns goes to its end at once. A view that reads it is described again when it changes.
        /// It needs what `color_scheme` needs.
        pub fn reduces_motion(context: *const Self) bool {
            const store = context.inner;
            store.desktop_readers.add(store.live(context.entity.handle) orelse return false);
            return store.reduces_motion;
        }

        /// How much larger than usual the person wants the texts of every app, such as 1.25. An app
        /// multiplies its sizes by it. As with the two above, a view that reads it is described
        /// again when it changes, and it is 1 where nobody says it.
        pub fn text_scale(context: *const Self) f32 {
            return if (context.reads_desktop()) context.inner.text_scale else 1;
        }

        /// The buttons that the person wants in a title bar and at which side, for an app that
        /// draws its own.
        pub fn title_buttons(context: *const Self) stdx.TitleButtons {
            return if (context.reads_desktop()) context.inner.title_buttons else .{};
        }

        /// Whether the computer spends as little as it can. What moves for no reason should stop.
        /// The app says in `Sources.DesktopOptions.hears_power` that it wants to know, as for
        /// `heat`.
        pub fn saves_power(context: *const Self) bool {
            return context.reads_desktop() and context.inner.saves_power;
        }

        /// How hot the computer is. Only a Mac says it.
        pub fn heat(context: *const Self) stdx.Heat {
            return if (context.reads_desktop()) context.inner.heat else .usual;
        }

        /// Whether the desktop shows the notices of the app, so that it can say when they do not
        /// arrive. The app says in `Sources.DesktopOptions.hears_notice_access` that it wants to
        /// know.
        pub fn notice_access(context: *const Self) stdx.NoticeAccess {
            return if (context.reads_desktop()) context.inner.notice_access else .unknown;
        }

        /// The name of what the keyboard writes with, such as "English (US)". Empty until a desktop
        /// says it.
        pub fn keyboard_layout(context: *const Self) []const u8 {
            return if (context.reads_desktop()) context.inner.keyboard_layout.slice() else "";
        }

        /// One of the screens of the computer, by its number: from zero to `gpuzi.displays_max`.
        /// Null when there is none with it. One keeps its number for as long as it is there.
        pub fn display(context: *const Self, number: stdx.DisplayIndex) ?stdx.Display {
            if (number >= stdx.displays_max or !context.reads_desktop()) return null;
            return context.inner.displays[number];
        }

        /// What the keys do from now on, in place of what they did: the ones of `read_shortcuts`,
        /// and those of another enum too if the app has them. They are copied. It fails with more
        /// than `Ui.Options.shortcuts_max`, and then nothing changes.
        pub fn set_shortcuts(
            context: *Self,
            list: []const stdx.Shortcut,
        ) error{ShortcutsFull}!void {
            return context.inner.set_shortcuts(list);
        }

        /// The ones that the app has now. A view that reads them is described again when they
        /// change.
        pub fn shortcuts(context: *const Self) []const stdx.Shortcut {
            return if (context.reads_desktop()) context.inner.shortcuts else &.{};
        }

        fn reads_desktop(context: *const Self) bool {
            const store = context.inner;
            store.desktop_readers.add(store.live(context.entity.handle) orelse return false);
            return true;
        }

        /// Shows the dialog of the desktop to choose files, over the window whose input is being
        /// answered. `handler` runs later with what became of it, and what was chosen is in
        /// `told_paths()`. A window has one dialog at a time: with one open already, nothing
        /// happens.
        pub fn choose_files(
            context: *Self,
            asked: stdx.FilesAsked,
            handler: HandlerOf(stdx.FilesAnswer),
        ) void {
            const desktop = context.desktop_for("dialog of files");
            desktop.choose_files(desktop.context, asked, handler);
        }

        /// Asks for the password that the desktop keeps for `place`, such as an address. It is in
        /// `told_secret()` when `handler` hears `done`. One question at a time in the whole app:
        /// another one before its answer hears `failed`. The person may be asked for a password of
        /// the desktop first.
        pub fn find_secret(
            context: *Self,
            place: []const u8,
            handler: HandlerOf(stdx.SecretAnswer),
        ) void {
            context.ask_secret(.{ .kind = .find, .place = place }, handler);
        }

        /// Keeps a password for `place`, instead of the one that it had. An app with two accounts
        /// in one place gives each one a place of its own.
        pub fn keep_secret(
            context: *Self,
            place: []const u8,
            what: stdx.Secret,
            handler: HandlerOf(stdx.SecretAnswer),
        ) void {
            context.ask_secret(.{
                .kind = .keep,
                .place = place,
                .account = what.account,
                .secret = what.secret,
            }, handler);
        }

        pub fn forget_secret(
            context: *Self,
            place: []const u8,
            handler: HandlerOf(stdx.SecretAnswer),
        ) void {
            context.ask_secret(.{ .kind = .forget, .place = place }, handler);
        }

        fn ask_secret(
            context: *Self,
            asked: stdx.SecretAsked,
            handler: HandlerOf(stdx.SecretAnswer),
        ) void {
            const desktop = context.desktop_for("secret");
            desktop.ask_secret(desktop.context, asked, handler);
        }

        /// Lets the person choose a screen or a window of another program, in a dialog of the
        /// desktop, and shows it in the elements with `Image.video(asked.video)` for as long as it
        /// is there. `handler` hears what becomes of it, and each time that its size changes. With
        /// one there already, `stop_screen` comes first.
        pub fn show_screen(
            context: *Self,
            asked: stdx.ScreenAsked,
            handler: HandlerOf(stdx.ScreenNews),
        ) void {
            const desktop = context.desktop_for("screen of another program");
            desktop.show_screen(desktop.context, asked, handler);
        }

        /// Nothing is seen or heard of it any more. It may be one that is not there.
        pub fn stop_screen(context: *Self, video: stdx.VideoIndex) void {
            const desktop = context.desktop_for("screen of another program");
            desktop.stop_screen(desktop.context, video);
        }

        /// What was found, in the function of `find_secret`. It is wiped when that returns.
        pub fn told_secret(context: *const Self) stdx.Secret {
            return .parse(context.inner.told);
        }

        /// In the browser of the person, or in whatever opens that kind of link.
        pub fn open_link(context: *Self, link: []const u8) void {
            const desktop = context.desktop_for("link");
            desktop.open_link(desktop.context, link);
        }

        /// In the program that the person opens such files with, or nowhere if it is not there. A
        /// file that is a program may be run: only give it paths that the person can trust.
        pub fn open_file(context: *Self, path: []const u8) void {
            const desktop = context.desktop_for("file to open");
            desktop.open_file(desktop.context, path);
        }

        /// In whatever shows the folders of the person, with the file chosen there.
        pub fn show_in_folder(context: *Self, path: []const u8) void {
            const desktop = context.desktop_for("folder to show");
            desktop.show_in_folder(desktop.context, path);
        }

        /// Among the files that the person opened last, which a Mac shows in the Dock.
        pub fn add_recent_file(context: *Self, path: []const u8) void {
            const desktop = context.desktop_for("recent file");
            desktop.tell_file(desktop.context, .recent, path);
        }

        /// Shows a file over the window without opening it, as a Mac does with the space bar. An
        /// empty path closes that. Other desktops do nothing.
        pub fn preview_file(context: *Self, path: []const u8) void {
            const desktop = context.desktop_for("preview");
            desktop.tell_file(desktop.context, .preview, path);
        }

        /// The file that the window shows, which a Mac lets the person drag from the title bar.
        /// Empty for none. `ask_window(.{ .edited = true })` says that it is not saved.
        pub fn tell_document(context: *Self, path: []const u8) void {
            const desktop = context.desktop_for("document");
            desktop.tell_file(desktop.context, .document, path);
        }

        /// Asks the desktop to show a count on the icon of the app. Zero takes it away.
        /// All windows share the count. A desktop without badges ignores it.
        pub fn set_badge(context: *Self, count: u32) void {
            const desktop = context.desktop_for("badge");
            desktop.set_badge(desktop.context, count);
        }

        /// Shows a notice of the desktop. `handler` hears what the person does with it. Pressing
        /// the notice itself also brings the window to the front, where the desktop allows it.
        /// Returns the number of the notice.
        pub fn show_notice(
            context: *Self,
            notice: stdx.Notice,
            handler: HandlerOf(stdx.NoticeNews),
        ) u32 {
            const desktop = context.desktop_for("notice");
            return desktop.show_notice(desktop.context, notice, handler);
        }

        /// Shows the icon of the app in the tray of the desktop, or changes the one that is there.
        /// `handler` hears whether there is a tray, what the person chooses in its menu, and the
        /// clicks. Nothing of `tray` has to stay. It needs `Ui.Options.sources.desktop.tray`, whose
        /// room it may not fit in: then what was there stays.
        pub fn show_tray(
            context: *Self,
            tray: stdx.Tray,
            handler: HandlerOf(stdx.TrayNews),
        ) error{TrayFull}!void {
            const desktop = context.desktop_for("tray");
            return desktop.show_tray(desktop.context, tray, handler);
        }

        /// Takes the icon away. Nothing else is heard of it.
        pub fn hide_tray(context: *Self) void {
            const desktop = context.inner.desktop orelse return;
            desktop.hide_tray(desktop.context);
        }

        /// Asks for shortcuts that are heard while any app has the focus, instead of the ones that
        /// were asked for before. `handler` hears what became of each one, which may be another
        /// day, and each press. With none in the list they are let go. There are as many as
        /// `Ui.Options.sources.desktop.global_shortcuts` says.
        pub fn ask_global_shortcuts(
            context: *Self,
            asked: []const stdx.GlobalShortcut,
            handler: HandlerOf(stdx.GlobalShortcutNews),
        ) error{ShortcutsFull}!void {
            const desktop = context.desktop_for("global shortcut");
            return desktop.ask_global_shortcuts(desktop.context, asked, handler);
        }

        /// Asking the desktop for something without saying that the app uses it is a mistake, and
        /// the first try finds it.
        fn desktop_for(context: *Self, comptime what: []const u8) DesktopAccess {
            return context.inner.desktop orelse @panic(@typeName(T) ++ " asked for a " ++ what ++
                ", and `Ui.Options.sources.desktop` is null");
        }

        /// Takes a notice away. Its function still hears that it closed.
        pub fn close_notice(context: *Self, ticket: u32) void {
            const desktop = context.inner.desktop orelse return;
            if (ticket != 0) desktop.close_notice(desktop.context, ticket);
        }

        /// Calls the public function `name` of this entity, as `Entity.on`.
        pub fn on(
            context: *const Self,
            comptime name: @EnumLiteral(),
        ) HandlerOf(ArgumentOf(T, @tagName(name))) {
            return context.entity.on(name);
        }

        /// With the argument that the function takes, checked while compiling.
        pub fn on_with(
            context: *const Self,
            comptime name: @EnumLiteral(),
            argument: ArgumentOf(T, @tagName(name)),
        ) Handler {
            return context.entity.on_with(name, argument);
        }

        /// For running a function later: `context.timers().after(context.on(.hide), delay_ns)`.
        pub fn timers(context: *Self) *Timers {
            return &context.inner.timers;
        }

        pub fn on_hover(
            context: *const Self,
            comptime name: @EnumLiteral(),
            tag: u32,
        ) HandlerOf(Hovered) {
            return context.entity.on_hover(name, tag);
        }

        pub fn on_point(
            context: *const Self,
            comptime name: @EnumLiteral(),
            tag: u28,
        ) HandlerOf(Pointed) {
            return context.entity.on_point(name, tag);
        }

        pub fn answers(
            context: *const Self,
            comptime Actions: type,
            comptime actions: []const Actions,
            comptime name: @EnumLiteral(),
        ) Answers {
            return context.entity.answers(Actions, actions, name);
        }

        /// The bytes that came with the call, such as a line from another program. They are gone
        /// when the function returns.
        pub fn told(context: *const Self) []const u8 {
            return context.inner.told;
        }

        pub fn read(context: *const Self, entity: anytype) ?*const @TypeOf(entity).Target {
            return context.inner.read(entity);
        }

        /// Width and height of the element of this view with that key, as the last layout gave
        /// them. Null before the first one, and when it was not there. Its `Keys.measures_size`
        /// describes the view again when they change.
        pub fn size_of(context: *const Self, key: u64) ?[2]f32 {
            const measure = context.inner.measure orelse return null;
            return measure.size_of(measure.context, .{ .view = context.entity.handle, .key = key });
        }

        /// How far the element of this view with that key is scrolled, across and down, in points.
        /// Null when it does not scroll, and in a list with rows of any height, which has
        /// `row_place`. With it, a list
        /// finds the row at a point: a press counts as leaving the row, so `on_hover` does not
        /// say it.
        pub fn scroll_of(context: *const Self, key: u64) ?[2]f64 {
            const measure = context.inner.measure orelse return null;
            const id: ElementId = .{ .view = context.entity.handle, .key = key };
            return measure.scroll_of(measure.context, id);
        }

        /// Which row of the list of this view with that key is the first one that is seen, and
        /// whether its end is. Null when it has no rows or was never shown. A list with rows of any
        /// height opens there again with `opens_at`. A view that reads it is described again when
        /// another row is the first one, or when its end comes or goes.
        pub fn row_place(context: *const Self, key: u64) ?RowPlace {
            const measure = context.inner.measure orelse return null;
            const id: ElementId = .{ .view = context.entity.handle, .key = key };
            return measure.row_place(measure.context, id);
        }

        pub fn lease(context: *Self, entity: anytype) ?Lease(@TypeOf(entity).Target) {
            return context.inner.lease(entity);
        }

        pub fn create(
            context: *Self,
            comptime Other: type,
            value: Other,
        ) error{EntitiesFull}!Entity(Other) {
            return context.inner.create(Other, value);
        }

        /// An entity may destroy itself: it is gone for everybody else at once, and its memory
        /// stays until the function that is running returns.
        pub fn destroy(context: *Self, entity: anytype) bool {
            return context.inner.destroy(entity);
        }
    };
}

/// The right to change one entity. Nobody else can lease it until `release`.
pub fn Lease(comptime T: type) type {
    return struct {
        value: *T,
        context: Context(T),

        pub fn release(lease: @This()) void {
            lease.context.inner.release(lease.context.entity.handle);
        }
    };
}

pub const Dispatched = enum {
    ran,
    entity_destroyed,
    function_unknown,
    /// Somebody looks at another moment of the app, which hears nothing meanwhile (ADR 0066).
    stopped,
};

const Slot = struct {
    leased: bool = false,
    /// Destroyed while leased. Nobody finds it, and whoever leased it still uses its memory.
    doomed: bool = false,
    /// Its `before_destroy` runs. It can still be read, and nobody else can change it any more.
    is_leaving: bool = false,
};

/// The entities of one type. Their handles start at `first`, so a handle tells its type.
const Storage = struct {
    kind: Kind,
    first: u32,
    slots: stdx.Pool(Slot),
    values: []align(alignment_max) u8,

    fn init(allocator: std.mem.Allocator, kind: Kind, first: u32) std.mem.Allocator.Error!Storage {
        const size = @as(u64, kind.size) * kind.entities_max;
        const values = try stdx.reserve_aligned(allocator, u8, .fromByteUnits(alignment_max), size);
        errdefer stdx.release(allocator, values);
        const slots = try stdx.Pool(Slot).init(allocator, kind.entities_max);
        return .{ .kind = kind, .first = first, .slots = slots, .values = values };
    }

    fn deinit(storage: *Storage, allocator: std.mem.Allocator) void {
        for (storage.slots.generations, 0..) |generation, local| {
            if (generation % 2 == 0) continue;
            assert(!storage.slots.values[local].leased);
            if (storage.kind.deinit) |deinit_value| deinit_value(storage.value_at(@intCast(local)));
        }
        storage.slots.deinit(allocator);
        stdx.release(allocator, storage.values);
        storage.* = undefined;
    }

    fn local_handle(storage: *const Storage, entity: stdx.Handle) stdx.Handle {
        assert(entity.index >= storage.first);
        return .{ .index = entity.index - storage.first, .generation = entity.generation };
    }

    /// Null once the entity is destroyed, even if somebody still has it leased.
    fn live_slot(storage: *const Storage, entity: stdx.Handle) ?*Slot {
        const slot = storage.slots.get(storage.local_handle(entity)) orelse return null;
        return if (slot.doomed) null else slot;
    }

    pub fn value_at(storage: *const Storage, local: u32) *anyopaque {
        assert(local < storage.kind.entities_max);
        return &storage.values.ptr[@as(u64, local) * storage.kind.size];
    }
};

/// What the last layout said of the size of an element, from whoever has the frames.
pub const Measure = struct {
    context: *anyopaque,
    size_of: *const fn (*anyopaque, ElementId) ?[2]f32,
    scroll_of: *const fn (*anyopaque, ElementId) ?[2]f64,
    row_place: *const fn (*anyopaque, ElementId) ?RowPlace,
    focus: *const fn (*anyopaque) ?ElementId,
};

/// How copying and pasting gets out of here. `ask` is answered later, with `Store.paste`.
pub const ClipboardAccess = struct {
    context: *anyopaque,
    /// False when nothing was copied.
    copy: *const fn (*anyopaque, []const u8) bool,
    ask: *const fn (*anyopaque, PasteKind) void,
    drag: *const fn (*anyopaque, stdx.Dragging) bool,
    /// False when it was not kept.
    keep_search: *const fn (*anyopaque, []const u8) bool,
};

pub const PasteKind = enum { text, picture, search };

const PasteListener = struct { handler: HandlerOf(PasteAnswer), kind: PasteKind };

/// What became of `Context.ask_paste`. New versions may add reasons, so a `switch` over it needs an
/// `else`.
pub const PasteAnswer = enum(u8) {
    /// It is in `told()`.
    pasted,
    /// Nobody copied anything, or it is not of the kind that was asked for.
    nothing,
    /// Longer than the limits of the app. It is refused whole.
    too_long,
    /// The other program did not finish, or the system refused.
    failed,
};

/// The images of the app, as who runs it keeps them.
pub const ImagesAccess = struct {
    context: *anyopaque,
    load: *const fn (*anyopaque, []const u8) ImageError!LoadedImage,
    load_pixels: *const fn (*anyopaque, Pixels) PixelsError!Image,
    forget: *const fn (*anyopaque, Image) void,
    show_video: *const ShowVideo,
    show_native_view: *const fn (*anyopaque, stdx.NativeViewIndex, ?*anyopaque) void,
    copy: *const fn (*anyopaque, Image) bool,
};

const ShowVideo = fn (
    *anyopaque,
    stdx.VideoIndex,
    ?stdx.VideoFrame,
) stdx.VideoFrame.Error!void;

/// With its own size, to give one to its element.
pub const LoadedImage = struct { image: Image, width: u32, height: u32 };

/// Why a file is not kept. New versions may add reasons, so a `switch` over it needs an `else`.
pub const ImageError = error{
    /// None of the kinds of file that can be read.
    NotAnImage,
    /// It is of one of them, and wrong inside or cut.
    Damaged,
    /// It is right, and uses something that is not done here.
    Unsupported,
    /// Larger than an image may be.
    TooLarge,
    /// The room of `Ui.Options.images`, or how many it says, was used up. By default there is none.
    ImagesFull,
};

/// Red, green, blue and alpha, row after row.
pub const Pixels = struct { rgba: []const u8, width: u32, height: u32 };

pub const PixelsError = error{
    ImagesFull,
    /// Not as many bytes as the width and the height say, or no pixels at all.
    WrongSize,
};

/// What an app asks of the desktop. Who runs the app keeps the handlers.
pub const DesktopAccess = struct {
    context: *anyopaque,
    choose_files: *const fn (*anyopaque, stdx.FilesAsked, HandlerOf(stdx.FilesAnswer)) void,
    ask_secret: *const fn (*anyopaque, stdx.SecretAsked, HandlerOf(stdx.SecretAnswer)) void,
    show_screen: *const fn (*anyopaque, stdx.ScreenAsked, HandlerOf(stdx.ScreenNews)) void,
    stop_screen: *const fn (*anyopaque, stdx.VideoIndex) void,
    open_link: *const fn (*anyopaque, []const u8) void,
    open_file: *const fn (*anyopaque, []const u8) void,
    show_in_folder: *const fn (*anyopaque, []const u8) void,
    tell_file: *const fn (*anyopaque, stdx.FileWish, []const u8) void,
    show_notice: *const fn (*anyopaque, stdx.Notice, HandlerOf(stdx.NoticeNews)) u32,
    set_badge: *const fn (*anyopaque, u32) void,
    close_notice: *const fn (*anyopaque, u32) void,
    show_tray: *const fn (
        *anyopaque,
        stdx.Tray,
        HandlerOf(stdx.TrayNews),
    ) error{TrayFull}!void,
    hide_tray: *const fn (*anyopaque) void,
    ask_global_shortcuts: *const fn (
        *anyopaque,
        []const stdx.GlobalShortcut,
        HandlerOf(stdx.GlobalShortcutNews),
    ) error{ShortcutsFull}!void,
};

/// Does what was asked of the windows without waiting for the end of the turn. False when it cannot
/// be done yet.
pub const WindowsAccess = struct {
    context: *anyopaque,
    do_now: *const fn (*anyopaque) bool,
};

/// One bit for every index of a handle.
const ViewSet = struct {
    words: []u64,
    count: u32 = 0,

    fn init(allocator: std.mem.Allocator, words: usize) std.mem.Allocator.Error!ViewSet {
        const set: ViewSet = .{ .words = try stdx.reserve(allocator, u64, words) };
        @memset(set.words, 0);
        return set;
    }

    fn deinit(set: ViewSet, allocator: std.mem.Allocator) void {
        stdx.release(allocator, set.words);
    }

    /// Whoever calls knows that it is alive. Twice is the same as once.
    fn add(set: *ViewSet, view: stdx.Handle) void {
        const word = &set.words[view.index / 64];
        const bit = @as(u64, 1) << @intCast(view.index % 64);
        const is_there = word.* & bit != 0;
        if (is_there) return;
        word.* |= bit;
        set.count += 1;
    }

    fn remove(set: *ViewSet, view: stdx.Handle) void {
        const word = &set.words[view.index / 64];
        const bit = @as(u64, 1) << @intCast(view.index % 64);
        if (word.* & bit == 0) return;
        assert(set.count > 0);
        word.* &= ~bit;
        set.count -= 1;
    }
};

pub const Store = struct {
    storages: []Storage,
    /// The storage of every possible index of a handle.
    storage_of: []u8,
    /// One bit for every index of a handle.
    dirty: []u64,
    dirty_count: u32 = 0,
    /// The views that asked to be described again in the next frame, because something in them
    /// moves (ADR 0039).
    moving: ViewSet,
    /// The ones that read `window_state` the last time that they were described.
    window_readers: ViewSet,
    /// Those that read what the desktop, the keyboard or the shortcuts are like. A step of a resize
    /// changes none of it.
    desktop_readers: ViewSet,
    /// The ones that read `focus` then.
    focus_readers: ViewSet,
    /// Of the window that is described or answered now, from whoever has the windows.
    window_state: stdx.WindowState = .{},
    /// Only while the views of a window are described, which may not be the one that is answered.
    described_window: ?struct { index: WindowIndex, focus: ?ElementId } = null,
    /// Grows whenever the code of the app may have changed something, also when it told no view.
    change_count: u64 = 0,
    color_scheme: stdx.ColorScheme = .unknown,
    reduces_motion: bool = false,
    text_scale: f32 = 1,
    title_buttons: stdx.TitleButtons = .{},
    saves_power: bool = false,
    heat: stdx.Heat = .usual,
    notice_access: stdx.NoticeAccess = .unknown,
    keyboard_layout: stdx.ShortName = .{},
    displays: [stdx.displays_max]?stdx.Display = @splat(null),
    /// Null for an app that asks the desktop for nothing.
    desktop: ?DesktopAccess = null,
    /// Null where nobody has windows, and then what is asked of them waits to be taken.
    windows: ?WindowsAccess = null,
    /// While who hears that the first window was asked to close runs.
    is_quit_asked: bool = false,
    focus_wish: ?ElementId = null,
    /// What the keys do, from the options of the app or in `shortcuts_room`.
    shortcuts: []const stdx.Shortcut = &.{},
    shortcuts_room: []stdx.Shortcut = &.{},
    /// Grows when they change.
    shortcuts_change: u32 = 0,
    reveals: Reveals = .{},
    row_move: ?RowMove = null,
    /// Held during the input that is being answered, as the window says.
    modifiers: stdx.Modifiers = .{},
    has_caps_lock: bool = false,
    first_key: ?stdx.Stroke = null,
    /// Of the windows after the first one, in the order asked. Few are asked at once.
    window_wishes: [window_wishes_max]WindowWish = undefined,
    /// What the wishes say of a title or the name of an icon, which may be gone when they are
    /// looked at.
    wish_titles: [window_wishes_max]stdx.WindowTitle = undefined,
    /// The same for the name of a screen.
    wish_outputs: [window_wishes_max]stdx.ShortName = undefined,
    window_wish_count: u8 = 0,
    /// Null where there is nothing to copy to, and then nothing is copied.
    clipboard: ?ClipboardAccess = null,
    images: ?ImagesAccess = null,
    measure: ?Measure = null,
    /// Who gets what was asked for last.
    paste_listener: ?PasteListener = null,
    /// Run right after the handler that runs now.
    telling: Telling,
    /// Grows with every `notify`, also of a view that was already marked. A frame that was refused
    /// is tried again when this has changed.
    notified_count: u64 = 0,
    /// Handlers that did not run because their entity was gone. It is normal, and worth a look when
    /// it grows fast.
    dropped_destroyed_count: u64 = 0,
    /// Handlers whose function is not in the code, which only happens after loading other code.
    dropped_unknown_count: u64 = 0,
    timers: Timers = .{},
    /// The moments that the app went through, when somebody wants to go back to them.
    history: ?*History = null,
    /// For the handler that runs now, beyond its argument.
    told: []const u8 = "",
    /// A view is describing itself. A pointer to the store is all that it needs to change anything,
    /// whatever its context says, so what changes something asks here.
    is_describing: bool = false,
    /// The type of the last entity that there was no room for, until somebody takes it. Who asked
    /// for it may do without, and then nobody else would know.
    full_kind: ?[]const u8 = null,

    /// Reserves everything. Each type appears once in `kinds`.
    pub fn init(allocator: std.mem.Allocator, kinds: []const Kind) std.mem.Allocator.Error!Store {
        assert(kinds.len > 0);
        assert(kinds.len <= kinds_max);
        const storages = try stdx.reserve(allocator, Storage, kinds.len);
        errdefer stdx.release(allocator, storages);
        var total: u32 = 0;
        var ready: u32 = 0;
        errdefer for (storages[0..ready]) |*storage| storage.deinit(allocator);
        for (kinds, storages) |kind, *storage| {
            for (storages[0..ready]) |other| if (other.kind.id == kind.id) {
                std.debug.panic("{s} is twice in the list of entities, or there are two equal " ++
                    "types in files of that name", .{kind.name});
            };
            assert(kind.entities_max <= std.math.maxInt(u32) - 64 - total);
            storage.* = try .init(allocator, kind, total);
            ready += 1;
            total += kind.entities_max;
        }
        const storage_of = try stdx.reserve(allocator, u8, total);
        errdefer stdx.release(allocator, storage_of);
        for (storages, 0..) |storage, position| {
            @memset(storage_of[storage.first..][0..storage.kind.entities_max], @intCast(position));
        }
        const dirty = try stdx.reserve(allocator, u64, (total + 63) / 64);
        errdefer stdx.release(allocator, dirty);
        @memset(dirty, 0);
        const moving: ViewSet = try .init(allocator, dirty.len);
        errdefer moving.deinit(allocator);
        const window_readers: ViewSet = try .init(allocator, dirty.len);
        errdefer window_readers.deinit(allocator);
        const desktop_readers: ViewSet = try .init(allocator, dirty.len);
        errdefer desktop_readers.deinit(allocator);
        const focus_readers: ViewSet = try .init(allocator, dirty.len);
        errdefer focus_readers.deinit(allocator);
        return .{
            .telling = try .init(allocator, total),
            .storages = storages,
            .storage_of = storage_of,
            .dirty = dirty,
            .moving = moving,
            .window_readers = window_readers,
            .desktop_readers = desktop_readers,
            .focus_readers = focus_readers,
        };
    }

    /// Also frees the data of the entities that are left.
    pub fn deinit(store: *Store, allocator: std.mem.Allocator) void {
        for (store.storages) |*storage| storage.deinit(allocator);
        stdx.release(allocator, store.storages);
        stdx.release(allocator, store.storage_of);
        store.moving.deinit(allocator);
        store.window_readers.deinit(allocator);
        store.desktop_readers.deinit(allocator);
        store.focus_readers.deinit(allocator);
        store.telling.deinit(allocator);
        stdx.release(allocator, store.shortcuts_room);
        stdx.release(allocator, store.dirty);
        store.* = undefined;
    }

    /// What describes itself would be reading what somebody frees or changes.
    fn expect_changes(store: *Store) void {
        store.change_count += 1;
        if (store.is_describing) @panic("nothing can change while a view describes itself");
    }

    /// When it fails, the data of `value` still belongs to the caller. A new view is dirty.
    pub fn create(store: *Store, comptime T: type, value: T) error{EntitiesFull}!Entity(T) {
        store.expect_changes();
        const storage = for (store.storages) |*storage| {
            if (storage.kind.id == TypeId.of(T)) break storage;
        } else @panic(@typeName(T) ++ " is not in the list of entities given to the store");
        assert(storage.kind.size == @sizeOf(T));
        const local = storage.slots.create(.{}) catch {
            store.full_kind = storage.kind.name;
            return error.EntitiesFull;
        };
        const typed: *T = @ptrCast(@alignCast(storage.value_at(local.index)));
        typed.* = value;
        const entity: Entity(T) = .{ .handle = .{
            .index = storage.first + local.index,
            .generation = local.generation,
        } };
        if (store.history) |history| history.note_created(entity.handle.index);
        if (comptime is_view(T)) store.notify(entity);
        return entity;
    }

    /// The address is good while the entity lives. Null when it does not.
    pub fn read(store: *const Store, entity: anytype) ?*const @TypeOf(entity).Target {
        const T = @TypeOf(entity).Target;
        const storage = store.storage_for(entity.handle);
        assert(storage.kind.id == TypeId.of(T));
        if (storage.live_slot(entity.handle) == null) return null;
        const value = storage.value_at(storage.local_handle(entity.handle).index);
        return @ptrCast(@alignCast(value));
    }

    /// Null when the entity is gone. Leasing one that is already leased ends the program: two
    /// functions would be changing it at the same time, and no answer would help (T18).
    pub fn lease(store: *Store, entity: anytype) ?Lease(@TypeOf(entity).Target) {
        store.expect_changes();
        const T = @TypeOf(entity).Target;
        const storage = store.storage_for(entity.handle);
        assert(storage.kind.id == TypeId.of(T));
        const value = take_lease(storage, entity.handle) orelse return null;
        return .{
            .value = @ptrCast(@alignCast(value)),
            .context = .{ .inner = store, .entity = entity },
        };
    }

    fn take_lease(storage: *Storage, entity: stdx.Handle) ?*anyopaque {
        const slot = storage.live_slot(entity) orelse return null;
        // Its `before_destroy` is changing it, and what it destroys may look for it.
        if (slot.is_leaving) return null;
        if (slot.leased) std.debug.panic(
            "{s} {d} is already leased: it was asked for again before one of its functions, " ++
                "or whoever leased it, had finished",
            .{ storage.kind.name, entity.index - storage.first },
        );
        slot.leased = true;
        return storage.value_at(entity.index - storage.first);
    }

    fn release(store: *Store, entity: stdx.Handle) void {
        const storage = store.storage_for(entity);
        const slot = storage.slots.get(storage.local_handle(entity));
        if (slot == null or !slot.?.leased) std.debug.panic(
            "{s} {d} was released twice",
            .{ storage.kind.name, entity.index - storage.first },
        );
        slot.?.leased = false;
        if (slot.?.doomed) store.bury(storage, entity);
    }

    /// False when the entity was already gone.
    pub fn destroy(store: *Store, entity: anytype) bool {
        store.expect_changes();
        const handle: stdx.Handle = entity.handle;
        const storage = store.storage_for(handle);
        assert(storage.kind.id == TypeId.of(@TypeOf(entity).Target));
        const slot = storage.live_slot(handle) orelse return false;
        // While it is still there, for what only it knows of.
        if (storage.kind.before_destroy) |before_destroy| {
            if (slot.is_leaving) return false;
            slot.is_leaving = true;
            before_destroy(storage.value_at(handle.index - storage.first), store, handle);
        }
        store.moving.remove(handle);
        store.window_readers.remove(handle);
        store.desktop_readers.remove(handle);
        store.focus_readers.remove(handle);
        _ = store.take_dirty(handle);
        slot.doomed = true;
        if (!slot.leased) store.bury(storage, handle);
        return true;
    }

    /// Frees the data first: afterwards the place may belong to another entity. Unless some moment
    /// of the history has it, which then frees it when it is forgotten.
    fn bury(store: *Store, storage: *Storage, entity: stdx.Handle) void {
        const local = storage.local_handle(entity);
        assert(storage.live_slot(entity) == null);
        if (storage.kind.deinit) |deinit_value| {
            const is_kept = if (store.history) |history|
                history.take_dead(store, entity)
            else
                false;
            if (!is_kept) deinit_value(storage.value_at(local.index));
        }
        const destroyed = storage.slots.destroy(local);
        assert(destroyed);
        if (store.history) |history| history.retire(store, entity.index);
    }

    /// An element of `entity` gets the focus, now or in the first frame that shows it. `key` is
    /// the one of the element.
    pub fn ask_focus(store: *Store, entity: anytype, key: u64) void {
        comptime require_view(@TypeOf(entity).Target);
        store.focus_wish = .{ .view = entity.handle, .key = key };
    }

    /// A row of a list of `entity` is scrolled to where it can be seen.
    pub fn reveal_row(store: *Store, entity: anytype, key: u64, row: u32) void {
        comptime require_view(@TypeOf(entity).Target);
        store.reveals.add(.{ .list = .{ .view = entity.handle, .key = key }, .row = row });
    }

    /// An element of `entity` is brought to where it can be seen.
    pub fn reveal(store: *Store, entity: anytype, key: u64) void {
        comptime require_view(@TypeOf(entity).Target);
        assert(key != 0);
        store.reveals.add(.{ .list = .{ .view = entity.handle, .key = key }, .is_whole = true });
    }

    /// An element of `entity` is scrolled that far, across and down. What is not a number, as what
    /// comes out of a division by nothing, is no place, and it stays where it is.
    pub fn scroll_to(store: *Store, entity: anytype, key: u64, offset: [2]f64) void {
        comptime require_view(@TypeOf(entity).Target);
        for (offset) |each| if (!std.math.isFinite(each)) return;
        store.reveals.add(.{ .list = .{ .view = entity.handle, .key = key }, .offset = offset });
    }

    /// The caret of the text of an element of `entity` goes up or down by rows, as they are seen,
    /// and its `on_point` hears where. `bytes` is the text that the view has now, and `from` its
    /// caret. The last wish counts.
    pub fn move_rows(store: *Store, entity: anytype, key: u64, move: RowsAsked) void {
        comptime require_view(@TypeOf(entity).Target);
        const size: u32 = @intCast(move.bytes.len);
        store.row_move = .{
            .id = .{ .view = entity.handle, .key = key },
            .to = move.to,
            .rows = move.rows,
            .extends = move.extends,
            .from = @min(move.from, size),
            .is_new_column = move.is_new_column,
            .tag = move.tag,
            .text_hash = Fingerprint.hash_of(move.bytes),
            .text_size = size,
        };
    }

    /// Window `window` shows `root`, an entity with a view, and opens. The first window is the app,
    /// so it is not one of them.
    pub fn open_window(store: *Store, window: WindowIndex, root: anytype, asked: WindowAsked) void {
        comptime require_view(@TypeOf(root).Target);
        assert(window != .main);
        store.wish_window(.{ .open = .{ .window = window, .root = root.handle, .asked = asked } });
    }

    pub fn close_window(store: *Store, window: WindowIndex) void {
        store.wish_window(.{ .close = window });
    }

    /// More than fit in one function is a mistake of the app.
    pub fn wish_window(store: *Store, wish: WindowWish) void {
        if (store.window_wish_count == window_wishes_max) std.debug.panic(
            "a function asked more than {d} things of the windows",
            .{window_wishes_max},
        );
        const title = &store.wish_titles[store.window_wish_count];
        const output = &store.wish_outputs[store.window_wish_count];
        const kept = &store.window_wishes[store.window_wish_count];
        store.window_wish_count += 1;
        kept.* = wish;
        switch (kept.*) {
            .open => |*open| {
                title.* = .of(open.asked.title);
                open.asked.title = title.slice();
                const layer = if (open.asked.linux.layer) |*some| some else return;
                output.* = .of(layer.output orelse return);
                layer.output = output.slice();
            },
            .command => |*command| switch (command.what) {
                .title => |given| {
                    title.* = .of(given);
                    command.what.title = title.slice();
                },
                .icon => |icon| switch (icon) {
                    .name => |name| {
                        title.* = .of(name);
                        command.what.icon.name = title.slice();
                    },
                    .pixels => store.give_pixels(),
                    .app => {},
                },
                else => {},
            },
            .close, .keep, .hide, .raise, .paint => {},
        }
    }

    /// They may be a megabyte, and gone when the function that has them returns, so the desktop
    /// copies them now.
    fn give_pixels(store: *Store) void {
        const windows = store.windows orelse return;
        if (windows.do_now(windows.context)) return;
        store.window_wish_count -= 1;
        stdx.log.warn("the icon of a window was asked for after closing the one in use, or " ++
            "before the app runs", .{});
    }

    /// All of them, once, in order.
    pub fn take_window_wishes(store: *Store) []const WindowWish {
        defer store.window_wish_count = 0;
        return store.window_wishes[0..store.window_wish_count];
    }

    pub fn take_row_move(store: *Store) ?RowMove {
        defer store.row_move = null;
        return store.row_move;
    }

    /// All of them, once. Before `take_dirty`, or nobody knows which rows they are about.
    pub fn take_reveals(store: *Store) Reveals {
        var taken = store.reveals.take();
        for (taken.all[0..taken.count]) |*wish| {
            const view = wish.list.view;
            const bit = @as(u64, 1) << @intCast(view.index % 64);
            wish.is_of_new_rows = store.dirty[view.index / 64] & bit != 0;
        }
        return taken;
    }

    /// The type that had no room for one more entity, once.
    pub fn take_full_kind(store: *Store) ?[]const u8 {
        defer store.full_kind = null;
        return store.full_kind;
    }

    /// The last wish, once.
    pub fn take_focus_wish(store: *Store) ?ElementId {
        defer store.focus_wish = null;
        return store.focus_wish;
    }

    /// Marks the view until `take_dirty`. Does nothing when it is gone.
    pub fn notify(store: *Store, entity: anytype) void {
        comptime require_view(@TypeOf(entity).Target);
        store.expect_changes();
        store.mark(entity.handle);
    }

    /// The view is described again in the next frame, and the window asks for that frame instead
    /// of waiting for an event. Asking twice is the same as once.
    pub fn next_frame(store: *Store, entity: anytype) void {
        comptime require_view(@TypeOf(entity).Target);
        store.moving.add(store.live(entity.handle) orelse return);
    }

    fn live(store: *Store, handle: stdx.Handle) ?stdx.Handle {
        return if (store.storage_for(handle).live_slot(handle) == null) null else handle;
    }

    /// The views that asked for this frame are marked, to be described in it with its time.
    pub fn wake_moving(store: *Store) void {
        store.wake(&store.moving);
    }

    /// Room for so many, for an app that changes them. Without it the ones that it starts with are
    /// all that it has.
    pub fn reserve_shortcuts(
        store: *Store,
        allocator: std.mem.Allocator,
        count: u32,
    ) std.mem.Allocator.Error!void {
        assert(store.shortcuts_room.len == 0);
        store.shortcuts_room = try stdx.reserve(allocator, stdx.Shortcut, count);
    }

    pub fn set_shortcuts(
        store: *Store,
        list: []const stdx.Shortcut,
    ) error{ShortcutsFull}!void {
        store.expect_changes();
        if (list.len > store.shortcuts_room.len) return error.ShortcutsFull;
        // The list may be a part of the one before.
        @memmove(store.shortcuts_room[0..list.len], list);
        store.shortcuts = store.shortcuts_room[0..list.len];
        store.shortcuts_change +%= 1;
        store.wake_desktop_readers();
    }

    /// The window that is about to be described is shown in another way than the last time.
    pub fn wake_window_readers(store: *Store) void {
        store.wake(&store.window_readers);
    }

    pub fn wake_desktop_readers(store: *Store) void {
        store.wake(&store.desktop_readers);
    }

    /// Another element has the focus, or none.
    pub fn wake_focus_readers(store: *Store) void {
        store.wake(&store.focus_readers);
    }

    /// Marks all of them and leaves the set empty. Being described puts them in it again.
    fn wake(store: *Store, views: *ViewSet) void {
        if (views.count == 0) return;
        for (views.words, 0..) |*word, position| {
            var bits = word.*;
            word.* = 0;
            while (bits != 0) : (bits &= bits - 1) {
                const index: u32 = @intCast(position * 64 + @ctz(bits));
                const storage = store.storage_for(.{ .index = index, .generation = 1 });
                const generation = storage.slots.generations[index - storage.first];
                // A destroyed view left the set then.
                assert(generation % 2 == 1);
                store.mark(.{ .index = index, .generation = generation });
            }
        }
        views.count = 0;
    }

    fn mark(store: *Store, handle: stdx.Handle) void {
        if (store.storage_for(handle).live_slot(handle) == null) return;
        store.notified_count += 1;
        const word = &store.dirty[handle.index / 64];
        const bit = @as(u64, 1) << @intCast(handle.index % 64);
        if (word.* & bit != 0) return;
        word.* |= bit;
        store.dirty_count += 1;
    }

    /// Removes the mark. False when there was none.
    pub fn take_dirty(store: *Store, view: stdx.Handle) bool {
        if (store.storage_for(view).live_slot(view) == null) return false;
        const word = &store.dirty[view.index / 64];
        const bit = @as(u64, 1) << @intCast(view.index % 64);
        if (word.* & bit == 0) return false;
        assert(store.dirty_count > 0);
        word.* &= ~bit;
        store.dirty_count -= 1;
        return true;
    }

    /// In the order of their places, which is the same in every run. Marks may be taken meanwhile.
    pub fn dirty_views(store: *const Store) DirtyViews {
        return .{ .store = store };
    }

    /// Runs what the handler names, with its entity leased. What cannot run is dropped and counted.
    pub fn dispatch(store: *Store, handler: Handler) Dispatched {
        store.expect_changes();
        // What was told during the last one is over.
        const telling = &store.telling;
        assert(telling.count == 0);
        const depth_before = telling.depth;
        defer {
            telling.count = 0;
            telling.depth = depth_before;
        }
        telling.depth = 0;
        const result = store.run(handler);
        var done: u32 = 0;
        // They may tell something too, at the end of the same list.
        while (done < telling.count) : (done += 1) _ = store.run(telling.start(done));
        return result;
    }

    /// Runs `handler` when the one that runs now has returned, so it may change what that one was
    /// changing. It is how a field says that its text is another one.
    pub fn tell(store: *Store, handler: Handler) void {
        const telling = &store.telling;
        telling.add(handler) catch |failure| switch (failure) {
            error.WithoutEnd => @panic("handlers tell each other without end"),
            error.Full => std.debug.panic(
                "a handler told more than {d} things, also through the ones that it told",
                .{telling.handlers.len},
            ),
            error.NobodyRuns => std.debug.panic(
                "something was told to {s} while no handler was running, so nothing would run it",
                .{store.name_of(handler.entity)},
            ),
        };
    }

    fn run(store: *Store, handler: Handler) Dispatched {
        const storage = store.storage_for(handler.entity);
        if (store.history) |history| if (history.stops(storage.kind.id)) return .stopped;
        const value = take_lease(storage, handler.entity) orelse {
            store.dropped_destroyed_count += 1;
            return .entity_destroyed;
        };
        defer store.release(handler.entity);
        if (storage.kind.find(handler.function)) |method| {
            const ran = method.call(value, store, handler.entity, handler.argument);
            if (ran) return .ran;
        }
        store.dropped_unknown_count += 1;
        return .function_unknown;
    }

    /// As `dispatch`, for a handler that also gets some bytes.
    pub fn dispatch_told(store: *Store, handler: Handler, bytes: []const u8) Dispatched {
        // One handler never runs inside another.
        assert(store.told.len == 0);
        store.told = bytes;
        defer store.told = "";
        return store.dispatch(handler);
    }

    /// Runs what is due at this time. A timer whose handler cannot run is over, and is counted as
    /// any other handler that was dropped. Says whether something ran.
    pub fn pass_time(store: *Store, time_ns: u64) bool {
        var ran = false;
        store.timers.advance(time_ns);
        while (true) switch (store.run_due_until_asked()) {
            .nothing => return ran,
            .ran => return true,
            .asked => ran = true,
        };
    }

    /// Runs what is due since `timers.advance`, and stops with `asked` after a timer that asked
    /// something of the windows: they do not know each other, and all of them together may ask more
    /// than there is room for. The rest goes on when it is called again. The time advances once
    /// before all of them, so what one of them starts waits for the next event.
    pub fn run_due_until_asked(store: *Store) enum { nothing, ran, asked } {
        const count_before = store.window_wish_count;
        var ran = false;
        while (store.timers.take_due()) |due| {
            switch (store.dispatch(due.handler)) {
                .ran => ran = true,
                .stopped => {},
                .entity_destroyed, .function_unknown => _ = store.timers.cancel(due.timer),
            }
            if (store.window_wish_count > count_before) return .asked;
        }
        return if (ran) .ran else .nothing;
    }

    fn ask_paste(store: *Store, listener: PasteListener) void {
        const clipboard = store.clipboard orelse return;
        store.paste_listener = listener;
        clipboard.ask(clipboard.context, listener.kind);
    }

    /// What was copied, for who asked for it last. There are bytes only with `pasted`.
    pub fn paste(store: *Store, kind: PasteKind, answer: PasteAnswer, copied: []const u8) void {
        assert(answer == .pasted or copied.len == 0);
        const listener = store.paste_listener orelse return;
        // It answers somebody who asked for the other kind before, and is not wanted any more.
        if (listener.kind != kind) return store.ask_paste(listener);
        store.paste_listener = null;
        _ = store.dispatch_told(listener.handler.with(answer), copied);
    }

    /// For the tree. A view that is gone is described as an empty box, so there is always one root.
    pub fn source(store: *Store) Source {
        return .{ .context = store, .describe = describe };
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const store: *Store = @ptrCast(@alignCast(context));
        assert(builder.depth == 0);
        const storage = store.storage_for(view);
        const slot = storage.live_slot(view) orelse return builder.leaf(.{});
        assert(!slot.leased);
        const name = storage.kind.name;
        const describe_value = storage.kind.describe orelse
            std.debug.panic("{s} is inside an element as a view, and has no `describe`", .{name});
        const count = builder.count;
        const value = storage.value_at(view.index - storage.first);
        assert(!store.is_describing);
        store.is_describing = true;
        defer store.is_describing = false;
        if (!describe_value(value, store, view, builder)) return error.DescriptionFull;
        if (builder.count == count) std.debug.panic("{s} described nothing", .{name});
        if (builder.depth != 0) std.debug.panic("{s} did not close all its elements", .{name});
    }

    pub const ReplaceError = error{
        /// There is a type that the store has no room for.
        NewType,
        /// The state or the data of a type is not in memory as it was.
        OtherShape,
    };

    /// From now on the entities run this code, and every view is described again. With an error
    /// nothing changes, and `culprit` is the name of the type. A type that is not in `kinds` keeps
    /// the code that it has. That code has to stay in memory: what it wrote may point into it.
    pub fn replace_code(
        store: *Store,
        kinds: []const Kind,
        culprit: *[]const u8,
    ) ReplaceError!void {
        for (kinds) |kind| {
            culprit.* = kind.name;
            const storage = for (store.storages) |*storage| {
                if (storage.kind.id == kind.id) break storage;
            } else for (store.storages) |*storage| {
                // With what it keeps in another way, it is known only by its name.
                if (std.mem.eql(u8, storage.kind.name, kind.name)) return error.OtherShape;
            } else return error.NewType;
            const is_same = storage.kind.shape == kind.shape and storage.kind.size == kind.size;
            if (!is_same) return error.OtherShape;
            // A view that is one no more would leave a hole in the window, and the other way
            // around nobody marked it.
            if ((storage.kind.describe == null) != (kind.describe == null)) {
                return error.OtherShape;
            }
        }
        culprit.* = "";
        for (kinds) |kind| for (store.storages) |*storage| {
            if (storage.kind.id != kind.id) continue;
            const entities_max = storage.kind.entities_max;
            storage.kind = kind;
            storage.kind.entities_max = entities_max;
        };
        store.mark_all();
    }

    /// Every view that lives. No handler may be running.
    fn mark_all(store: *Store) void {
        for (store.storages) |*storage| {
            if (storage.kind.describe == null) continue;
            for (storage.slots.generations, storage.first..) |generation, index| {
                if (generation % 2 == 0) continue;
                assert(!storage.slots.values[index - storage.first].leased);
                store.mark(.{ .index = @intCast(index), .generation = generation });
            }
        }
    }

    /// The entities are others, or as they were at another moment. Nothing that was asked before is
    /// about them, and every view is described again.
    pub fn start_again(store: *Store) void {
        @memset(store.dirty, 0);
        store.dirty_count = 0;
        for ([_]*ViewSet{
            &store.moving,          &store.window_readers,
            &store.desktop_readers, &store.focus_readers,
        }) |views| {
            @memset(views.words, 0);
            views.count = 0;
        }
        store.focus_wish = null;
        store.reveals.count = 0;
        store.row_move = null;
        store.window_wish_count = 0;
        store.paste_listener = null;
        store.telling.count = 0;
        store.mark_all();
    }

    /// The type of an entity, as Zig calls it. For who writes the app.
    pub fn name_of(store: *const Store, entity: stdx.Handle) []const u8 {
        return store.storage_for(entity).kind.name;
    }

    pub fn storage_for(store: *const Store, entity: stdx.Handle) *Storage {
        assert(entity.index < store.storage_of.len);
        return &store.storages[store.storage_of[entity.index]];
    }
};

pub const DirtyViews = struct {
    store: *const Store,
    /// The next index to look at.
    index: u32 = 0,

    pub fn next(views: *DirtyViews) ?stdx.Handle {
        const words = views.store.dirty;
        while (views.index < words.len * 64) {
            const rest = words[views.index / 64] >> @intCast(views.index % 64);
            if (rest == 0) {
                views.index = (views.index / 64 + 1) * 64;
                continue;
            }
            const index = views.index + @ctz(rest);
            views.index = index + 1;
            const storage = views.store.storage_for(.{ .index = index, .generation = 1 });
            const generation = storage.slots.generations[index - storage.first];
            assert(generation % 2 == 1);
            return .{ .index = index, .generation = generation };
        }
        return null;
    }
};
