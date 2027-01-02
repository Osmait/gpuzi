//! When to wait, when to draw and when to stop. Written once for every kind of window and target,
//! so the tests drive the same code as an app.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const Recording = @import("recording.zig").Recording;
const Shown = @import("recording.zig").Shown;
const ShownScene = @import("gpu").ShownScene;
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

/// While a frame waits for the GPU, its fences are asked again this often. They cannot wake up
/// `wait`.
const fence_interval_ms = 1;
/// With nothing to draw they are only asked whether the last frame got there. The next frame asks
/// them too, so while an app moves nobody wakes up for this.
const settle_interval_ms = 100;
/// Frames that change nothing do not wait for the screen, so nobody says when the next one is. An
/// app that hears a lot may draw this many of them in each of these intervals, and then it waits.
pub const same_max = 8;
pub const same_interval_ns = 16 * std.time.ns_per_ms;
/// More than an app gets between two frames, and few enough that handling them does not delay the
/// next one. What is left waits in the queue, and the next turn starts with it (A5).
pub const events_per_turn_max = 256;

pub const Frame = struct {
    /// When the last event arrived. The only clock an app has.
    time_ns: u64,
    geometry: platform.Geometry,
    /// Where the letters of this frame come from. `Ui` takes care of them.
    glyphs: *gpu.Glyphs,
    /// Which window of the app it is for (ADR 0041).
    window: WindowIndex = .main,
    /// The screen shows the last frame that this gave, and only what the app shows can ask for
    /// another one. Then the answer may be `Wish.same`.
    may_be_same: bool = false,
};

pub const Wish = enum {
    /// It would be the last one again, so nothing was drawn. Only when the frame may be the same.
    same,
    /// Draw again only when something changes.
    rest,
    /// Draw again as soon as the screen wants another frame.
    animate,
    /// Something that is seen did not arrive in time, such as a part of a photo. The rest of it
    /// comes at once, without waiting for the pace.
    incomplete,
};

pub const Reaction = enum {
    /// The app looks as before, so there is nothing to draw.
    same,
    /// Something that can be seen changed.
    changed,
};

/// One thing that happened, in the order in which it happened.
pub const InputEvent = struct {
    time_ns: u64,
    input: platform.Input,
    /// What is held after it.
    state: *const platform.InputState,
    /// The window that the pointer or the focus is in.
    window: WindowIndex = .main,
};

/// What became of a frame that was drawn.
pub const Outcome = enum {
    /// The compositor took it. From now on it is what the user is looking at.
    taken,
    /// Nobody will see it, and `draw` is called again.
    lost,
    /// A newer one is about to take its place, before the screen showed it.
    replaced,
};

/// What the app draws and how it reacts. `context` is whatever it needs to do so. Where a window
/// is given, it is which one of the app (ADR 0041).
pub const View = struct {
    context: *anyopaque,
    /// Also called to draw the last scene again when the graphics device was lost. When the scene
    /// has no more room, what fitted is shown.
    draw: *const fn (*anyopaque, Frame, *scene.Scene) error{SceneFull}!Wish,
    /// Null for an app that only shows something.
    input: ?*const fn (*anyopaque, InputEvent) Reaction = null,
    /// What the app wants to hear besides its window. It has to stay while the app runs.
    sources: ?*platform.Sources = null,
    /// Called for what other programs say.
    message: ?*const fn (*anyopaque, platform.Message) Reaction = null,
    /// Called when nobody can see that window any more, and nothing else of it changed. Then it is
    /// not drawn, unless this says that something changed. Null for an app that is drawn anyway.
    hidden: ?*const fn (*anyopaque, WindowIndex) Reaction = null,
    /// Called when the minute changes, with the seconds since 1970 where the user is.
    time_of_day: ?*const fn (*anyopaque, u64) Reaction = null,
    /// Called for what the desktop says to an app that asked for it.
    desktop: ?*const fn (*anyopaque, platform.DesktopNews) Reaction = null,
    /// Null for an app without timers.
    timers: ?Timers = null,
    /// Called with the answer to each `Clipboard.read`. A text in it stays until the next one.
    clipboard: ?*const fn (*anyopaque, platform.ClipboardAnswer) Reaction = null,
    /// Called for what is dragged over a window from another program, and let go in it. What of it
    /// the app takes there it says with `Opener.control`.
    drop: ?*const fn (*anyopaque, WindowIndex, platform.DropNews) Reaction = null,
    /// Called with what an input method is composing, each time that it changes.
    composed: ?*const fn (*anyopaque, stdx.Composed) Reaction = null,
    /// Where somebody writes now in the window with the focus, for the input method. Null when
    /// nobody does.
    writing: ?*const fn (*anyopaque, WindowIndex) ?platform.Writing = null,
    /// The floats of the last `draw` of a window, which a window with popups shows in them.
    /// Returns how many it wrote. Null when nothing floats.
    floats: ?*const fn (*anyopaque, WindowIndex, *[platform.popups_max]Float) u32 = null,
    /// Told after that how many of them are in popups: all, or none when the window has to show
    /// them itself.
    popups_shown: ?*const fn (*anyopaque, WindowIndex, u32) void = null,
    /// Where the last `draw` of a window left place for views of the system. Null when it has none.
    native_views: ?*const fn (*anyopaque, WindowIndex) stdx.NativeViewsShown = null,
    /// The shape of the pointer over what is under it now, in the window that it is in. Null for
    /// the arrow everywhere.
    pointer_shape: ?*const fn (*anyopaque, WindowIndex) stdx.PointerShape = null,
    /// Called before anything else when the app starts to run, with what copies and pastes.
    start: ?*const fn (*anyopaque, platform.Clipboard) void = null,
    /// Called once for each `draw` of a window, before its next one. Only the last frame before
    /// closing may go without it. For an app that has to know what is on the screen. That may
    /// change what it shows.
    outcome: ?*const fn (*anyopaque, WindowIndex, Outcome) Reaction = null,
    /// Whether what is written now goes to a field that nobody may record. Null when there is none.
    is_private: ?*const fn (*anyopaque) bool = null,
    /// Which windows the last reaction changed, one bit each. Null for all of them, which is what
    /// an app with one window needs.
    changed: ?*const fn (*anyopaque) WindowSet = null,
    /// A window that is not the first one was closed, because the user asked. Closing the first
    /// one ends `run`. Null when the app has one window.
    closed: ?*const fn (*anyopaque, WindowIndex) Reaction = null,
    /// Called before any window closes because the user asked, the first one too. Null when nobody
    /// has something to say about it, and then it closes. Else it stays until the app closes it.
    asks_to_close: ?*const fn (*anyopaque, WindowIndex) ?Reaction = null,
    /// The same when who asks wants all of the app to end. Null for what `asks_to_close` says of
    /// the first window.
    asks_to_quit: ?*const fn (*anyopaque) ?Reaction = null,
    /// Whether somebody would answer to that now, for a system that has to know it at once.
    hears_close: ?*const fn (*anyopaque) bool = null,
    /// Told when an app starts to run with it, and when that ends.
    runs: ?*const fn (*anyopaque, is_running: bool) void = null,
    /// Whether an app runs with it now. Then it cannot be painted into an image too, which would
    /// give its window another size. Null for what does not know.
    is_in_window: ?*const fn (*anyopaque) bool = null,
    /// The picture that `Opener.paint` asked for, only for as long as this runs. Null when it could
    /// not be painted.
    painted: ?*const fn (*anyopaque, WindowIndex, ?PaintedWindow) Reaction = null,
    /// Called when the app starts to run, with what opens, closes and controls its windows. Null
    /// for an app that does none of it.
    windows: ?*const fn (*anyopaque, Opener) void = null,
    /// Called at the end of each turn, for who does not see the windows: what changed is told, and
    /// what was asked is answered. What it asks to be done goes through the queue.
    speak: ?*const fn (*anyopaque, *platform.EventQueue) void = null,
    /// Does it.
    asked: ?*const fn (*anyopaque, platform.Asked) Reaction = null,
    /// How many windows it may have open at once, with the first one. The room of each one is
    /// reserved at the start (ADR 0041).
    window_count: u8 = 1,
    /// What the numbers of the colors that `draw` gives are.
    colors: stdx.Colors = .srgb,
    /// The most shapes that `draw` puts in a scene. 64 bytes each, three times: one in the scene
    /// and one for each frame in flight.
    primitives_max: u32 = 32_768,
};

/// What a window showed.
pub const PaintedWindow = struct {
    size: platform.Size,
    /// RGBA, row after row, with the colors multiplied by the alpha.
    pixels: []const u8,
    is_display_p3: bool,
};

/// Opens and closes the windows after the first one, for whoever runs the app (ADR 0041).
pub const Opener = struct {
    context: *anyopaque,
    /// The surface, its target and its part in the loop. The window says its size through the
    /// queue, and its first frame follows.
    open: *const fn (*anyopaque, WindowIndex, WindowOptions) OpenError!void,
    /// With the first one the app ends.
    close: *const fn (*anyopaque, WindowIndex) void,
    /// For any window, also the first one. What cannot be done is not.
    control: *const fn (*anyopaque, WindowIndex, stdx.WindowCommand) void,
    /// To the front and with the focus, with the word that the desktop gave for it.
    raise: *const fn (*anyopaque, WindowIndex, [:0]const u8) void,
    /// How other programs name a window, to put a dialog over it. Empty when they cannot.
    name: *const fn (*anyopaque, WindowIndex) []const u8,
    /// The menus of the system, instead of the ones that were there. Null where it shows none.
    set_menus: ?*const fn (*anyopaque, stdx.AppMenusAsked) void = null,
    /// A double press in the title bar of a window, where the person chooses what it does. Null
    /// where it maximizes the window, or gives it its size back.
    press_title_bar_twice: ?*const fn (*anyopaque, WindowIndex) void = null,
    /// The app heard that somebody wants a window closed, and it stays. Null where nobody waits to
    /// hear it.
    keep: ?*const fn (*anyopaque, WindowIndex) void = null,
    /// Off the screen without closing it, until `raise`. Also one that was not shown yet. Null
    /// where it cannot be done.
    hide: ?*const fn (*anyopaque, WindowIndex) void = null,
    /// Where a screen reader asks the windows and not a bus. Null elsewhere.
    hear: ?*const fn (*anyopaque, stdx.Hearing) void = null,
    /// What one asked for goes in the queue, as if it came from the desktop.
    ask: ?*const fn (*anyopaque, platform.Asked) void = null,
    /// What the window shows after its next frame goes to `View.painted`. False when it is not
    /// open. Null where nothing can be painted.
    paint: ?*const fn (*anyopaque, WindowIndex) bool = null,
    /// Of the first window. The others said theirs.
    title: []const u8 = "",
    /// Somebody may be looking at the windows, so a screen reader may be listening too.
    is_on_desktop: bool = false,
};

pub const WindowOptions = struct {
    /// It has to stay while the window is open.
    title: [:0]const u8,
    /// In units of the app. The desktop may choose another.
    size: platform.Size,
    /// Over the first window, as `core.WindowAsked.dialog` says.
    dialog: bool = false,
    title_bar: stdx.TitleBarBy = .desktop,
    size_min: platform.Size = .{ .width = 0, .height = 0 },
    takes_input: bool = true,
    /// A part of the desktop, on Linux.
    layer: ?stdx.Layer = null,
    /// Null for the ones of the app.
    background: ?scene.Color = null,
    backdrop: ?stdx.Backdrop = null,
    /// As `core.WindowAsked.display` says.
    display: ?stdx.DisplayIndex = null,
};

/// The window is not there, and the app goes on with the others.
pub const OpenError = error{ OpenFailed, WindowOpen };

/// Told when a window closes, so that its surface and its target go too.
pub const Closer = struct {
    context: *anyopaque,
    close: *const fn (*anyopaque, WindowIndex) void,
};

pub const Timers = struct {
    /// When the next one ends. Null when nothing waits.
    deadline: *const fn (*anyopaque) ?u64,
    /// Called with the time of each event, before the event itself. So what happens first runs
    /// first, also when the app was busy.
    pass: *const fn (*anyopaque, u64) Reaction,
    /// The time that the views know. A clock of one's own goes on from it, because theirs never
    /// goes back. Null for views that do not keep it.
    now: ?*const fn (*anyopaque) u64 = null,
};

pub const Times = struct { cpu_ns: u64, gpu_ns: ?u64 };

/// A view that floats in the last scene that `draw` wrote (ADR 0038).
pub const Float = struct {
    /// In units of the app.
    box: platform.PopupBox,
    /// Its primitives in the scene. The ones of the floats are after all the others.
    first: u32,
    count: u32,
};

/// How long there is at least from a frame of a window to its next one, for an app that spends less
/// when nobody would notice. What the person does in a window is always shown at once, and so is a
/// new size. The rest waits: what moves, a timer, a message. Zero is as often as the screen shows
/// one, and the longest of those that count now is the one that is used.
pub const Pace = struct {
    /// Of a window that has no focus, although it is seen. A bar of the desktop never has it.
    inactive_ns: u64 = 0,
    /// While the computer saves energy.
    saving_ns: u64 = 0,
    /// While it is so hot that it goes slower. Only a Mac says it.
    hot_ns: u64 = 0,

    /// 30 times in a second when it saves or has no focus, and 60 when it is hot.
    pub const calm: Pace = .{
        .inactive_ns = std.time.ns_per_s / 30,
        .saving_ns = std.time.ns_per_s / 30,
        .hot_ns = std.time.ns_per_s / 60,
    };

    fn hears_power(pace: *const Pace) bool {
        return pace.saving_ns > 0 or pace.hot_ns > 0;
    }
};

pub const windows_max = platform.windows_max;
/// Some of the windows, one bit for each.
pub const WindowSet = u16;
comptime {
    assert(@bitSizeOf(WindowSet) == windows_max);
}

pub fn Loop(comptime Window: type, comptime Target: type) type {
    return struct {
        const Self = @This();

        /// Every surface of the app, which its methods tell apart by the number of the window.
        window: *Window,
        queue: *platform.EventQueue,
        /// One for each window that is open. The first one is the app.
        parts: [windows_max]?Part = @splat(null),
        /// How many times each one was closed. Whoever hears something may close any of them, also
        /// the one that is being drawn, and open another in its place.
        closed_counts: [windows_max]u32 = @splat(0),
        /// For measuring. The clock is read only when this is set.
        on_frame: ?*const fn (Times) void = null,
        events_per_turn: u32 = events_per_turn_max,
        /// Gets all that the app hears, when somebody asked for it.
        recording: ?*Recording = null,
        pace: Pace = .{},
        /// What the desktop said last, for the pace.
        saves_power: bool = false,
        is_hot: bool = false,
        /// Frames that changed nothing, and that the screen never got.
        same_count: u32 = 0,
        now_ns: u64 = 0,
        /// The same for the buttons and the keys.
        input: platform.InputState = .{},
        closing: bool = false,
        /// The end of `run` is not the one of the app, as when a script has nothing more to say.
        runs_again: bool = false,
        /// Who ends the surface and the target of a window that closes.
        closer: ?Closer = null,

        /// What a window has of its own.
        pub const Part = struct {
            target: *Target,
            content: *ShownScene,
            background: scene.Color,
            backdrop: stdx.Backdrop = .solid,
            /// The last one taken from the queue, which the window may already have changed again.
            geometry: platform.Geometry,
            pending: Pending = .none,
            /// The compositor closed a popup by itself. Until nothing floats, floats stay in the
            /// window, instead of opening and closing again at each change (ADR 0038).
            popups_refused: bool = false,
            /// A key or a button changed something that no frame shows yet.
            owes_answer: bool = false,
            needs_frame: bool = true,
            /// It does not wait for the pace.
            is_urgent: bool = true,
            /// Its next frame is only for what the app shows, so it may turn out to be the one that
            /// is on the screen (ADR 0150).
            may_be_same: bool = false,
            /// Of the target when it showed the last one. A new device shows nothing yet.
            loss_count: u32 = 0,
            /// How many turned out to be so since then.
            same_count: u32 = 0,
            same_since_ns: u64 = 0,
            /// What floated over the last frame in windows of its own.
            float_count: u32 = 0,
            /// Somebody waits for a picture of it.
            is_picture_wanted: bool = false,
            /// When its last frame was drawn, or when it was due if it came on time.
            drawn_ns: u64 = 0,
            /// The app wanted to show more than its scene holds, and somebody was told.
            is_overfull: bool = false,
            /// What the view asked for when all of it fitted.
            last_wish: Wish = .rest,

            /// The frame on its way, from showing it until the compositor takes it.
            const Pending = enum {
                none,
                shown,
                /// It took the place of another, so it stays until it is shown (ADR 0032).
                replacing,
                /// The compositor also answers for a frame that was lost, and that is not news.
                lost,
            };

            fn ask_now(part: *@This()) void {
                part.needs_frame = true;
                part.is_urgent = true;
                part.may_be_same = false;
            }

            fn change_of(part: *@This(), count: u32, background: scene.Color) gpu.Damage {
                if (!part.may_be_same) return .everything;
                return part.content.change(count, background, &part.target.glyphs);
            }

            /// What a frame had that the target answered for.
            fn keep(part: *@This(), is_shown: bool, count: u32, float_count: u32) void {
                part.float_count = float_count;
                part.may_be_same = is_shown;
                part.loss_count = part.target.glyphs.loss_count;
                if (!is_shown) return part.content.forget();
                part.content.keep(count, part.background_shown(), &part.target.glyphs);
            }

            /// Nothing is behind a window that is solid, so what is clear there would be black.
            fn background_shown(part: *const @This()) scene.Color {
                var color = part.background;
                if (part.backdrop == .solid) color.alpha = 255;
                return color;
            }
        };

        pub const Options = struct {
            window: *Window,
            queue: *platform.EventQueue,
            target: *Target,
            content: *ShownScene,
            background: scene.Color,
            backdrop: stdx.Backdrop = .solid,
            geometry: platform.Geometry,
            on_frame: ?*const fn (Times) void = null,
            events_per_turn: u32 = events_per_turn_max,
            recording: ?*Recording = null,
            /// Without a value of its own, because an app that asked for one would not notice.
            pace: Pace,
        };

        /// With the first window.
        pub fn init(options: Options) Self {
            var loop: Self = .{
                .window = options.window,
                .queue = options.queue,
                .on_frame = options.on_frame,
                .events_per_turn = options.events_per_turn,
                .recording = options.recording,
                .pace = options.pace,
            };
            loop.parts[0] = .{
                .target = options.target,
                .content = options.content,
                .background = options.background,
                .backdrop = options.backdrop,
                .geometry = options.geometry,
            };
            return loop;
        }

        /// The first window, which is the app.
        pub fn first(loop: *Self) *Part {
            return &loop.parts[0].?;
        }

        /// Another window, which the platform has already opened with this number.
        pub fn open(loop: *Self, window: WindowIndex, part: Part) void {
            assert(window != .main);
            assert(window.index() < windows_max);
            assert(loop.parts[window.index()] == null);
            loop.parts[window.index()] = part;
        }

        /// Its frames end here, and whoever opened it closes its surface and its target.
        pub fn close(loop: *Self, window: WindowIndex) void {
            assert(window != .main);
            assert(loop.parts[window.index()] != null);
            loop.parts[window.index()] = null;
            loop.closed_counts[window.index()] +%= 1;
            // Not every system says it, and the next window with this number counts on it.
            loop.queue.forget_window(window);
            if (loop.closer) |closer| closer.close(closer.context, window);
        }

        /// What is behind a window changed while it is open. Its next frame does not wait.
        pub fn set_backdrop(loop: *Self, window: WindowIndex, backdrop: stdx.Backdrop) void {
            const part = &(loop.parts[window.index()] orelse return);
            part.backdrop = backdrop;
            part.ask_now();
        }

        /// Its next frame that has everything is painted into a picture too. False when it is not
        /// open.
        pub fn ask_picture(loop: *Self, window: WindowIndex) bool {
            const part = loop.part_of(window) orelse return false;
            part.is_picture_wanted = true;
            part.ask_now();
            return true;
        }

        pub fn is_open(loop: *const Self, window: WindowIndex) bool {
            return loop.parts[window.index()] != null;
        }

        pub fn run(loop: *Self, view: View) !void {
            if (loop.pace.hears_power()) {
                const hears = if (view.sources) |sources| sources.hears_power() else false;
                const format = "the pace asks for the power, and `hears_power` is not set";
                if (!hears) stdx.log.warn(format, .{});
            }
            if (view.sources) |sources| {
                var wanted = sources.wanted();
                // The windows were said when they opened.
                wanted.windows = loop.queue.wanted.windows;
                loop.queue.want(wanted);
                sources.channels.start_again();
            }
            if (loop.recording) |recording| recording.start(loop.first().geometry);
            if (view.runs) |say| say(view.context, true);
            defer if (view.runs) |say| say(view.context, false);
            while (!loop.closing) try loop.step(view);
            if (loop.runs_again) return;
            if (view.sources) |sources| sources.leave();
        }

        /// Waits for something to happen and reacts to it: a limited number of events, and then at
        /// most one frame for each window, also when there are events left.
        pub fn step(loop: *Self, view: View) !void {
            assert(loop.events_per_turn > 0);
            try loop.window.wait(loop.patience(view));
            try loop.after_wait(view);
        }

        /// A step without its wait. Also for a window whose system stays inside of `wait` while
        /// somebody pulls from its edge, and calls this from there.
        pub fn after_wait(loop: *Self, view: View) !void {
            const shown = try loop.turn(view);
            if (loop.recording) |recording| recording.end_turn(shown);
            if (view.speak) |speak| if (!loop.closing) speak(view.context, loop.queue);
            // What is left may say that another field has the focus.
            if (loop.closing or loop.queue.count > 0) return;
            const focused = loop.input.focus_window;
            const writing = if (view.writing) |ask| ask(view.context, focused) else null;
            loop.window.tell_writing(writing);
            const pointed = loop.input.pointer_window;
            const shape = if (view.pointer_shape) |ask| ask(view.context, pointed) else .default;
            loop.window.tell_pointer(shape);
        }

        /// What the first window showed, which is what a recording keeps.
        fn turn(loop: *Self, view: View) !Shown {
            for (0..loop.events_per_turn) |_| {
                const entry = loop.queue.pop() orelse break;
                assert(entry.time_ns >= loop.now_ns);
                loop.now_ns = entry.time_ns;
                // Before it is handled, so that the one that breaks the app is there too.
                if (loop.recording) |recording| {
                    const ask = view.is_private;
                    recording.add(entry, if (ask) |is_private| is_private(view.context) else false);
                }
                if (view.timers) |timers| loop.pass_timers(view, timers, entry.time_ns);
                loop.handle(view, entry);
                // What came after closing was for a window that is no longer there.
                if (loop.closing) return .nothing;
            }
            var shown: Shown = .nothing;
            for (&loop.parts, 0..) |*slot, index| {
                const part = &(slot.* orelse continue);
                const result = try loop.turn_window(view, .of(index), part);
                if (index == 0) shown = result;
            }
            return shown;
        }

        /// False for one that is hidden. What it has to show waits until it is seen again, and
        /// then the desktop says how large it is.
        fn takes_frames(loop: *const Self, window: WindowIndex) bool {
            return loop.window.takes_frames(window);
        }

        fn turn_window(loop: *Self, view: View, window: WindowIndex, part: *Part) !Shown {
            if (comptime @hasDecl(Target, "rest_deadline_ns")) {
                if (part.target.rest_deadline_ns()) |rest| if (loop.now_ns >= rest) {
                    if (!try part.target.check()) part.ask_now();
                };
            }
            if (!loop.takes_frames(window)) return .nothing;
            if (part.pending != .none and !loop.may_replace(part)) return .nothing;
            const waits = loop.due_ns(window, part) != null;
            if (part.needs_frame and !waits) return loop.draw(view, window, part);
            // Nobody else would notice that the last frame of a still window never got there.
            if (part.target.is_rendering() and !try part.target.check()) part.ask_now();
            return .nothing;
        }

        /// Until when the next frame of a window waits. Null when it does not.
        fn due_ns(loop: *const Self, window: WindowIndex, part: *const Part) ?u64 {
            if (!part.needs_frame) return null;
            if (part.may_be_same and part.same_count == same_max) {
                const due = part.same_since_ns +| same_interval_ns;
                if (loop.now_ns < due) return due;
            }
            if (part.is_urgent) return null;
            const due = part.drawn_ns +| loop.interval_ns(window);
            return if (loop.now_ns < due) due else null;
        }

        /// When a frame that is drawn now counts from. One that comes on time counts from when it
        /// was due. Else what each wait is late adds up, and now and then a frame of the screen is
        /// lost.
        fn drawn_at(loop: *const Self, window: WindowIndex, part: *const Part) u64 {
            const interval = loop.interval_ns(window);
            const due = part.drawn_ns +| interval;
            const is_on_time = loop.now_ns >= due and loop.now_ns - due < interval;
            return if (is_on_time) due else loop.now_ns;
        }

        fn interval_ns(loop: *const Self, window: WindowIndex) u64 {
            const is_active = loop.input.focused and loop.input.focus_window == window;
            return @max(
                if (is_active) 0 else loop.pace.inactive_ns,
                if (loop.saves_power) loop.pace.saving_ns else 0,
                if (loop.is_hot) loop.pace.hot_ns else 0,
            );
        }

        /// Who presses something gets the answer in the next refresh, also when a frame that does
        /// not have it is already waiting for that refresh. Once for each refresh, so that no
        /// input makes the app draw more than twice what the screen shows.
        fn may_replace(loop: *const Self, part: *const Part) bool {
            assert(part.pending != .none);
            if (!part.owes_answer or part.pending != .shown) return false;
            // What is left in the queue may say that the screen took the pending one.
            if (loop.queue.count > 0) return false;
            return part.target.can_replace();
        }

        fn patience(loop: *const Self, view: View) platform.Patience {
            var deadline = if (view.timers) |timers| timers.deadline(view.context) else null;
            for (&loop.parts, 0..) |*slot, index| {
                const part = &(slot.* orelse continue);
                if (comptime @hasDecl(Target, "rest_deadline_ns")) {
                    if (part.target.rest_deadline_ns()) |rest| {
                        deadline = @min(deadline orelse rest, rest);
                    }
                }
                if (part.pending != .none or !loop.takes_frames(.of(index))) continue;
                const due = loop.due_ns(.of(index), part) orelse continue;
                deadline = @min(deadline orelse due, due);
            }
            return .{
                .timeout_ms = loop.timeout_ms(),
                .deadline_ns = deadline,
                .sources = view.sources,
            };
        }

        /// Null when only something from outside can change anything.
        fn timeout_ms(loop: *const Self) ?u31 {
            if (loop.queue.count > 0) return 0;
            var result: ?u31 = null;
            for (&loop.parts, 0..) |*slot, index| {
                const part = &(slot.* orelse continue);
                if (part.pending != .none or !loop.takes_frames(.of(index))) continue;
                const is_due = part.needs_frame and loop.due_ns(.of(index), part) == null;
                if (is_due) return fence_interval_ms;
                if (part.target.is_rendering()) result = settle_interval_ms;
            }
            return result;
        }

        fn handle_geometry(
            loop: *Self,
            view: View,
            window: WindowIndex,
            geometry: platform.Geometry,
        ) void {
            const part = loop.part_of(window) orelse return;
            const is_only_hidden = part.geometry.is_only_hidden_in(geometry);
            part.geometry = geometry;
            if (is_only_hidden) if (view.hidden) |hear| {
                _ = loop.react(view, hear(view.context, window));
                return;
            };
            part.target.resize(to_pixels(geometry));
            part.ask_now();
        }

        fn handle(loop: *Self, view: View, entry: platform.Entry) void {
            const window = entry.window;
            switch (entry.event) {
                .geometry => |geometry| loop.handle_geometry(view, window, geometry),
                .frame_taken => {
                    const part = loop.part_of(window) orelse return;
                    // Nobody asked, so it is not about a frame of ours.
                    const taken = part.pending;
                    if (taken == .none) return;
                    part.pending = .none;
                    part.target.taken();
                    if (taken != .lost) _ = loop.tell(view, window, .taken);
                },
                .close_requested, .quit_requested => {
                    if (loop.part_of(window) == null) return;
                    if (ask_to_close(view, entry)) |reaction| {
                        _ = loop.react_now(view, reaction);
                        return;
                    }
                    if (window == .main) {
                        loop.closing = true;
                        return;
                    }
                    loop.close(window);
                    if (view.closed) |hear| _ = loop.react_now(view, hear(view.context, window));
                },
                .popups_changed => if (loop.part_of(window)) |part| {
                    part.ask_now();
                },
                .clipboard => |answer| {
                    const hear = view.clipboard orelse return;
                    _ = loop.react_now(view, hear(view.context, answer));
                },
                .drop => |news| if (view.drop) |hear| {
                    _ = loop.react_now(view, hear(view.context, window, news));
                },
                .composed => |composed| if (view.composed) |hear| {
                    _ = loop.react_now(view, hear(view.context, composed));
                },
                .input => |input| loop.handle_input(view, window, input),
                .message => |message| if (view.message) |hear| {
                    _ = loop.react(view, hear(view.context, message));
                },
                .time_of_day => |seconds| if (view.time_of_day) |hear| {
                    _ = loop.react(view, hear(view.context, seconds));
                },
                .desktop => |news| {
                    const sources = view.sources orelse return;
                    const desktop = if (sources.desktop) |*some| some else return;
                    if (!desktop.hears(news)) return;
                    switch (news) {
                        .saves_power => |saves| loop.saves_power = saves,
                        .heat => |heat| loop.is_hot = heat == .serious or heat == .critical,
                        else => {},
                    }
                    const hear = view.desktop orelse return;
                    _ = loop.react(view, hear(view.context, news));
                },
                .asked => |asked| if (view.asked) |hear| {
                    _ = loop.react_now(view, hear(view.context, asked));
                },
                .time_passed => {},
            }
        }

        /// Null when it closes.
        fn ask_to_close(view: View, entry: platform.Entry) ?Reaction {
            if (entry.event == .quit_requested) if (view.asks_to_quit) |ask| {
                return ask(view.context);
            };
            const ask = view.asks_to_close orelse return null;
            return ask(view.context, entry.window);
        }

        fn pass_timers(loop: *Self, view: View, timers: Timers, time_ns: u64) void {
            _ = loop.react(view, timers.pass(view.context, time_ns));
        }

        fn part_of(loop: *Self, window: WindowIndex) ?*Part {
            assert(window.index() < windows_max);
            return if (loop.parts[window.index()]) |*part| part else null;
        }

        /// Each window that the app says changed needs a frame. Returns which ones.
        fn react(loop: *Self, view: View, reaction: Reaction) WindowSet {
            if (reaction != .changed) return 0;
            const windows = if (view.changed) |which| which(view.context) else all_windows;
            for (&loop.parts, 0..) |*slot, index| {
                const part = &(slot.* orelse continue);
                if (windows & bit(.of(index)) != 0) part.needs_frame = true;
            }
            return windows;
        }

        /// The same for what a person did, who waits for the answer.
        fn react_now(loop: *Self, view: View, reaction: Reaction) WindowSet {
            const windows = loop.react(view, reaction);
            for (&loop.parts, 0..) |*slot, index| {
                const part = &(slot.* orelse continue);
                if (windows & bit(.of(index)) != 0) part.is_urgent = true;
            }
            return windows;
        }

        fn handle_input(loop: *Self, view: View, window: WindowIndex, input: platform.Input) void {
            loop.input.apply(input);
            // The queue said which window each one is in.
            switch (input) {
                .pointer_entered => loop.input.pointer_window = window,
                .focus_gained => loop.input.focus_window = window,
                .finger_pressed => loop.input.finger_window = window,
                else => {},
            }
            const receive = view.input orelse return;
            const reaction = receive(view.context, .{
                .time_ns = loop.now_ns,
                .input = input,
                .state = &loop.input,
                .window = window,
            });
            const windows = loop.react_now(view, reaction);
            if (!input.wants_answer()) return;
            for (&loop.parts, 0..) |*slot, index| {
                const part = &(slot.* orelse continue);
                if (windows & bit(.of(index)) != 0) part.owes_answer = true;
            }
        }

        fn draw(loop: *Self, view: View, window: WindowIndex, part: *Part) !Shown {
            var started = try start_target(part) orelse return .nothing;
            const begin_ns = loop.clock();
            if (part.pending != .none) {
                // The one that waits stays until there is something to put in its place.
                if (!try take_image(part, &started)) return .nothing;
                part.pending = .replacing;
                if (!loop.give_up_pending(view, window, part)) return .nothing;
            }
            part.owes_answer = false;
            part.drawn_ns = loop.drawn_at(window, part);
            part.content.start();
            const may_leave = may_be_left(part, started);
            const wish = loop.ask_draw(view, window, part, may_leave);
            assert(wish != .same or may_leave);
            const background = part.background_shown();
            if (wish == .same) return loop.leave_as_is(view, window, part);
            const change = part.change_of(part.content.now().count, background);
            if (wish == .rest and may_leave and is_same(view, window, part, change)) {
                return loop.leave_as_is(view, window, part);
            }
            // The first frame does not wait for the GPU until here (ADR 0083).
            if (!try loop.take_first_image(window, part, &started, background)) {
                part.ask_now();
                _ = loop.tell(view, window, .lost);
                return .lost;
            }
            const drawn = part.target.frame_size();
            const size: platform.Size = .{ .width = drawn.width, .height = drawn.height };
            try loop.window.prepare_commit(window, size);
            if (part.pending == .none) part.pending = .shown;
            const items = part.content.items();
            var floats: [platform.popups_max]Float = undefined;
            const float_count = try loop.place_floats(view, window, part, &floats);
            if (view.popups_shown) |hear| hear(view.context, window, float_count);
            const in_window = if (float_count > 0) floats[0].first else part.content.now().count;
            const change_there = if (float_count > 0)
                part.change_of(in_window, background)
            else
                change;
            const shown_items = items[0..in_window];
            const shown = try part.target.finish(started, background, shown_items, change_there);
            part.keep(shown, in_window, float_count);
            if (!shown) {
                part.pending = .lost;
                loop.window.commit(window);
            }
            if (comptime @hasDecl(Window, "place_native_views")) if (view.native_views) |ask| {
                loop.window.place_native_views(window, &ask(view.context, window));
            };
            // One that found no free image shows what it had, and nobody else would notice.
            const is_whole = shown and
                try loop.draw_popups(window, part, floats[0..float_count], items);
            part.needs_frame = wish != .rest or !is_whole;
            part.is_urgent = wish == .incomplete or !is_whole;
            if (loop.on_frame) |on_frame| on_frame(.{
                .cpu_ns = loop.clock() - begin_ns,
                .gpu_ns = part.target.take_duration_ns(),
            });
            if (shown) {
                // The last thing too, for the same reason.
                if (part.is_picture_wanted and wish != .incomplete) {
                    loop.paint(view, window, part, items);
                }
                return .shown;
            }
            // The last thing, because the window may close when the app hears it.
            _ = loop.tell(view, window, .lost);
            return .lost;
        }

        /// As `take_image`, and a window that waits for its graphics card shows meanwhile what is
        /// drawn without it.
        fn take_first_image(
            loop: *Self,
            window: WindowIndex,
            part: *Part,
            started: *Target.Started,
            background: scene.Color,
        ) !bool {
            loop.show_before_the_card(window, part, background);
            return take_image(part, started);
        }

        /// The first image of a window, drawn without the graphics card while that one opens (ADR
        /// 0159). The card draws the same frame over it.
        fn show_before_the_card(
            loop: *Self,
            window: WindowIndex,
            part: *Part,
            background: scene.Color,
        ) void {
            if (comptime !@hasDecl(Target, "paint_first")) return;
            if (comptime !@hasDecl(Window, "lend_image")) return;
            if (!part.target.is_opening()) return;
            const drawn = part.target.frame_size();
            const size: platform.Size = .{ .width = drawn.width, .height = drawn.height };
            const pixels = loop.window.lend_image(window, size) orelse return;
            if (!part.target.paint_first(pixels, background, part.content.items())) {
                return loop.window.drop_image(window);
            }
            loop.window.show_image(window, size);
        }

        fn start_target(part: *Part) !?Target.Started {
            const started = try part.target.start() orelse return null;
            // It may have found by itself that the device was lost.
            if (part.target.glyphs.loss_count != part.loss_count) part.may_be_same = false;
            return started;
        }

        /// Late, so that a frame that changes nothing takes none. False when none is free.
        fn take_image(part: *Part, started: *Target.Started) !bool {
            if (comptime !@hasDecl(Target, "take_image")) return true;
            return part.target.take_image(started);
        }

        /// Whether what is on the screen may stay instead of this frame, if it turns out to be the
        /// same. One that has its image has to be shown.
        fn may_be_left(part: *const Part, started: Target.Started) bool {
            if (comptime @hasDecl(Target, "has_image")) {
                if (part.target.has_image(started)) return false;
            }
            return part.may_be_same and part.pending == .none and part.float_count == 0;
        }

        /// Whether showing this frame would change nothing at all.
        fn is_same(
            view: View,
            window: WindowIndex,
            part: *const Part,
            change: gpu.Damage,
        ) bool {
            if (!std.meta.eql(change, .nothing)) return false;
            // Glyphs that no shape shows yet would be lost with it, and drawn again each time.
            if (part.target.glyphs.uploads().len > 0) return false;
            const floats_of = view.floats orelse return true;
            var floats: [platform.popups_max]Float = undefined;
            return floats_of(view.context, window, &floats) == 0;
        }

        /// For the app it is a frame that the screen took, because the screen shows it.
        fn leave_as_is(loop: *Self, view: View, window: WindowIndex, part: *Part) Shown {
            if (loop.now_ns - part.same_since_ns >= same_interval_ns) {
                part.same_since_ns = loop.now_ns;
                part.same_count = 0;
            }
            part.same_count += 1;
            loop.same_count +%= 1;
            part.content.leave();
            part.needs_frame = false;
            part.is_urgent = false;
            if (comptime @hasDecl(Window, "place_native_views")) if (view.native_views) |ask| {
                loop.window.place_native_views(window, &ask(view.context, window));
            };
            // The last thing, because the window may close when the app hears it.
            _ = loop.tell(view, window, .taken);
            return .same;
        }

        /// Right after a frame, whose glyphs are still there. The floats are in it, also those that
        /// have a popup of their own.
        fn paint(
            loop: *Self,
            view: View,
            window: WindowIndex,
            part: *Part,
            items: []const scene.Primitive,
        ) void {
            part.is_picture_wanted = false;
            const hear = view.painted orelse return;
            var picture = part.target.paint(part.background_shown(), items) catch |failure| {
                stdx.log.warn("window {d} could not be painted: {t}", .{ window, failure });
                _ = loop.react(view, hear(view.context, window, null));
                return;
            };
            defer picture.deinit();
            _ = loop.react(view, hear(view.context, window, .{
                .size = .{ .width = picture.size.width, .height = picture.size.height },
                .pixels = picture.bytes(),
                .is_display_p3 = picture.is_display_p3,
            }));
        }

        /// A scene without room for everything shows what fitted, and the app goes on.
        fn ask_draw(
            loop: *const Self,
            view: View,
            window: WindowIndex,
            part: *Part,
            may_leave: bool,
        ) Wish {
            const wish = view.draw(view.context, .{
                .time_ns = loop.now_ns,
                .geometry = part.geometry,
                .glyphs = &part.target.glyphs,
                .window = window,
                .may_be_same = may_leave,
            }, part.content.now()) catch |failure| switch (failure) {
                error.SceneFull => {
                    const capacity = part.content.now().primitives.len;
                    const format = "window {d} shows only {d} shapes: there is no more room";
                    if (!part.is_overfull) stdx.log.warn(format, .{ window, capacity });
                    part.is_overfull = true;
                    // The view could not say it. What was moving goes on, and nothing else starts.
                    return if (part.last_wish == .rest) .rest else .animate;
                },
            };
            part.is_overfull = false;
            part.last_wish = if (wish == .same) .rest else wish;
            return wish;
        }

        /// Asks the window for a popup for each float. Returns how many floats the popups take:
        /// all of them, or none, and then they are drawn in the window.
        fn place_floats(
            loop: *Self,
            view: View,
            window: WindowIndex,
            part: *Part,
            floats: *[platform.popups_max]Float,
        ) !u32 {
            if (comptime !@hasDecl(Window, "show_popups")) return 0;
            const floats_of = view.floats;
            const count = if (floats_of) |of| of(view.context, window, floats) else 0;
            assert(count <= platform.popups_max);
            if (count == 0) part.popups_refused = false;
            if (part.popups_refused) return 0;
            if (!part.target.can_show_popups()) {
                try loop.window.show_popups(window, &.{});
                return 0;
            }
            var boxes: [platform.popups_max]platform.PopupBox = undefined;
            for (floats[0..count], boxes[0..count]) |float, *box| box.* = float.box;
            try loop.window.show_popups(window, boxes[0..count]);
            for (0..count) |index| {
                if (loop.window.popup_state(window, @intCast(index)) != .none) continue;
                // The compositor closed one by itself, so none of them is shown in a popup.
                try loop.window.show_popups(window, &.{});
                part.popups_refused = true;
                return 0;
            }
            return count;
        }

        /// After the frame of the window. A popup that waits for the compositor shows nothing yet.
        /// False when one of the others could not be drawn.
        fn draw_popups(
            loop: *Self,
            window: WindowIndex,
            part: *Part,
            floats: []const Float,
            items: []const scene.Primitive,
        ) !bool {
            if (comptime !@hasDecl(Window, "show_popups")) return true;
            var is_whole = true;
            const scale_120 = part.geometry.scale_120;
            const scale = @as(f32, @floatFromInt(scale_120)) / 120;
            for (floats, 0..) |float, index| {
                const surface = switch (loop.window.popup_state(window, @intCast(index))) {
                    .ready => |surface| surface,
                    .waiting, .none => continue,
                };
                const corner = float.box.corner();
                const shown = shown_of(part.target, float.box.size(), scale_120);
                loop.window.prepare_popup(window, @intCast(index), shown);
                const is_drawn = try part.target.draw_popup(@intCast(index), .{
                    .surface = surface,
                    .size = .{ .width = shown.drawn.width, .height = shown.drawn.height },
                    .offset = .{
                        @round(@as(f32, @floatFromInt(corner[0])) * scale),
                        @round(@as(f32, @floatFromInt(corner[1])) * scale),
                    },
                    .primitives = items[float.first..][0..float.count],
                });
                is_whole = is_whole and is_drawn;
                // Only a compositor that waits for its first image has to know.
                if (comptime !@hasDecl(Window, "popup_drawn")) continue;
                if (is_drawn) loop.window.popup_drawn(window, @intCast(index));
            }
            return is_whole;
        }

        /// How much of a float its popup shows, in units of the app and in pixels. One that is too
        /// tall for an image of the device loses its end, as it would below the end of the screen.
        fn shown_of(
            target: *const Target,
            size: platform.Size,
            scale_120: u32,
        ) platform.PopupShown {
            const whole: gpu.Size = .{
                .width = platform.Geometry.pixels_of(size.width, scale_120),
                .height = platform.Geometry.pixels_of(size.height, scale_120),
            };
            const most = target.limited(whole);
            const width = units_within(size.width, most.width, scale_120);
            const height = units_within(size.height, most.height, scale_120);
            return .{ .size = .{ .width = width, .height = height }, .drawn = .{
                .width = @min(most.width, platform.Geometry.pixels_of(width, scale_120)),
                .height = @min(most.height, platform.Geometry.pixels_of(height, scale_120)),
            } };
        }

        /// A new frame takes the place of the one that waits, which no longer counts. False when
        /// the window closed meanwhile.
        fn give_up_pending(loop: *Self, view: View, window: WindowIndex, part: *Part) bool {
            part.target.replaced();
            return loop.tell(view, window, .replaced);
        }

        /// Returns whether the window is still the same one. The app may close it when it hears
        /// this, and then nothing of it may be used.
        fn tell(loop: *Self, view: View, window: WindowIndex, outcome: Outcome) bool {
            const hear = view.outcome orelse return true;
            const closed_count = loop.closed_counts[window.index()];
            if (hear(view.context, window, outcome) == .changed) {
                _ = loop.react(view, .changed);
            }
            return loop.closed_counts[window.index()] == closed_count;
        }

        fn clock(loop: *const Self) u64 {
            if (loop.on_frame == null) return 0;
            return platform.now_ns();
        }
    };
}

/// As many units of `length` as there are in some pixels. Whole ones, so that what is left is not
/// stretched.
fn units_within(length: u32, pixels: u32, scale_120: u32) u32 {
    // The largest number of pixels may also stand for more than that.
    const is_all = pixels == platform.Geometry.pixels_of(length, scale_120);
    if (is_all and pixels < platform.Geometry.side_max) return length;
    return @intCast(std.math.clamp(@as(u64, pixels) * 120 / scale_120, 1, length));
}

const all_windows: WindowSet = (1 << windows_max) - 1;

pub fn bit(window: WindowIndex) WindowSet {
    assert(window.index() < windows_max);
    return @as(WindowSet, 1) << @intCast(window.index());
}

pub fn to_pixels(geometry: platform.Geometry) gpu.Size {
    return .{ .width = geometry.size.width, .height = geometry.size.height };
}

const ns_per_ms = std.time.ns_per_ms;

const Harness = struct {
    queue: platform.EventQueue = undefined,
    window: platform.HeadlessWindow = undefined,
    target: gpu.Recorder = undefined,
    content: ShownScene = undefined,
    wish: Wish = .rest,
    draw_count: u32 = 0,
    shown_count: u32 = 0,
    last: ?Frame = null,
    trouble: gpu.Recorder.Trouble = .window_changes,
    trouble_count: u32 = 0,
    is_image_early: bool = false,
    recovery_count: u32 = 0,
    events_per_turn: u32 = events_per_turn_max,
    input_count: u32 = 0,
    taken_count: u32 = 0,
    lost_count: u32 = 0,
    /// How many events the app had seen when it drew each of its first frames.
    seen: [8]u32 = @splat(0),
    pace: Pace = .{},
    late_ns: u64 = 0,
    /// Something floats, and one of its images in this many is not there. Zero for none.
    popup_busy_every: ?u32 = null,
    /// What the app says when nobody sees its window. Null for one that does not hear it.
    when_hidden: ?Reaction = null,
    /// When each of the first frames was drawn, in milliseconds.
    drawn_ms: [256]u64 = @splat(0),

    /// A thread opens the device, and this is the room for an image without it.
    is_opening: bool = false,
    room_for_image: []u32 = &.{},

    const TestLoop = Loop(platform.HeadlessWindow, gpu.Recorder);

    fn run(harness: *Harness, script: []const platform.Moment) !void {
        const allocator = std.testing.allocator;
        const start = wide(10);
        harness.queue = try .init(allocator, 64);
        defer harness.queue.deinit(allocator);
        harness.content = try .init(allocator, 4);
        defer harness.content.deinit(allocator);
        harness.target = try .init(allocator, to_pixels(start), 4, .smallest);
        defer harness.target.deinit(allocator);
        harness.target.trouble = harness.trouble;
        harness.target.trouble_count = harness.trouble_count;
        harness.target.is_image_early = harness.is_image_early;
        harness.target.popup_busy_every = harness.popup_busy_every orelse 0;
        try harness.window.init(&harness.queue, .{
            .geometry = start,
            .script = script,
            .has_popups = harness.popup_busy_every != null,
        });
        harness.window.late_ns = harness.late_ns;
        harness.window.room_for_image = harness.room_for_image;
        harness.target.is_opening_first = harness.is_opening;
        var loop: TestLoop = .init(.{
            .window = &harness.window,
            .queue = &harness.queue,
            .target = &harness.target,
            .content = &harness.content,
            .background = .transparent,
            .geometry = start,
            .events_per_turn = harness.events_per_turn,
            .pace = harness.pace,
        });
        defer harness.shown_count = harness.target.frame_count;
        defer harness.recovery_count = harness.target.recovery_count;
        const view: View = .{
            .context = harness,
            .draw = &draw,
            .input = &receive,
            .outcome = &hear,
            .clipboard = &hear_clipboard,
            .drop = &hear_drop,
            .composed = &hear_composed,
            .asked = &hear_asked,
            .hidden = if (harness.when_hidden != null) &hear_hidden else null,
            .floats = if (harness.popup_busy_every != null) &float else null,
        };
        try loop.run(view);
        const heard = harness.taken_count + harness.lost_count;
        try std.testing.expect(harness.draw_count - heard <= 1);
        const last = harness.last orelse return error.NothingDrawn;
        // What was shown is what the app asked for, with the size it was told.
        try std.testing.expectEqual(1, harness.target.items().len);
        const width: f32 = @floatFromInt(last.geometry.size.width);
        try std.testing.expectEqual(width, harness.target.items()[0].bounds[2]);
        try std.testing.expectEqual(to_pixels(last.geometry), harness.target.size);
    }

    /// It has nothing inside, after the only shape of the window.
    fn float(_: *anyopaque, _: WindowIndex, floats: *[platform.popups_max]Float) u32 {
        const box: platform.PopupBox = .{ .x = 1, .y = 1, .width = 4, .height = 4 };
        floats[0] = .{ .box = box, .first = 1, .count = 0 };
        return 1;
    }

    fn draw(context: *anyopaque, frame: Frame, target: *scene.Scene) error{SceneFull}!Wish {
        const harness: *Harness = @ptrCast(@alignCast(context));
        if (harness.draw_count < harness.seen.len) {
            harness.seen[harness.draw_count] = harness.input_count;
        }
        if (harness.draw_count < harness.drawn_ms.len) {
            harness.drawn_ms[harness.draw_count] = frame.time_ns / std.time.ns_per_ms;
        }
        // The app knows what became of every earlier frame.
        assert(harness.draw_count == harness.taken_count + harness.lost_count);
        harness.draw_count += 1;
        harness.last = frame;
        const width: f32 = @floatFromInt(frame.geometry.size.width);
        try target.add_rectangle(.{
            .bounds = .{ .x = 0, .y = 0, .width = width, .height = 1 },
            .color = .{ .red = 1, .green = 2, .blue = 3 },
        });
        return harness.wish;
    }

    fn hear(context: *anyopaque, _: WindowIndex, outcome: Outcome) Reaction {
        const harness: *Harness = @ptrCast(@alignCast(context));
        switch (outcome) {
            .taken => harness.taken_count += 1,
            .lost => harness.lost_count += 1,
            // The window of these tests takes each frame before anything else happens.
            .replaced => unreachable,
        }
        return .same;
    }

    fn receive(context: *anyopaque, event: InputEvent) Reaction {
        const harness: *Harness = @ptrCast(@alignCast(context));
        harness.input_count += 1;
        return switch (event.input) {
            .key_pressed => |press| if (event.state.holds_key(press.key)) .changed else .same,
            .button_pressed => .changed,
            else => .same,
        };
    }

    fn hear_clipboard(_: *anyopaque, _: platform.ClipboardAnswer) Reaction {
        return .changed;
    }

    fn hear_drop(_: *anyopaque, _: WindowIndex, _: platform.DropNews) Reaction {
        return .changed;
    }

    fn hear_composed(_: *anyopaque, _: stdx.Composed) Reaction {
        return .changed;
    }

    fn hear_asked(_: *anyopaque, _: platform.Asked) Reaction {
        return .changed;
    }

    fn hear_hidden(context: *anyopaque, _: WindowIndex) Reaction {
        const harness: *Harness = @ptrCast(@alignCast(context));
        return harness.when_hidden.?;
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
    try harness.run(&script);
    try std.testing.expectEqual(30, harness.last.?.geometry.size.width);
    try std.testing.expectEqual(9, harness.last.?.time_ns);
    try std.testing.expectEqual(2, harness.draw_count);
    try std.testing.expectEqual(2, harness.window.commit_count);
}

test "loop: the first image does not wait for the graphics card, and only that one" {
    const script = moments_of(12);
    var room: [10 * 5]u32 = @splat(7);
    var harness: Harness = .{ .is_opening = true, .room_for_image = &room, .wish = .animate };
    try harness.run(&script);
    try std.testing.expectEqual(1, harness.window.images_shown);
    try std.testing.expectEqual(0, harness.window.commits_before_image);
    // The shape of the app is one row, and below it there is only the background.
    try std.testing.expectEqual(0xff01_0203, room[3 * 10 / 10]);
    try std.testing.expectEqual(0xff00_0000, room[4 * 10 + 9]);
    // The card shows the same frame after it.
    try std.testing.expectEqual(harness.draw_count, harness.window.commit_count);
    // With a card that is there, or without memory for it, nothing is drawn twice.
    harness = .{ .room_for_image = &room };
    try harness.run(&script);
    try std.testing.expectEqual(0, harness.window.images_shown);
    harness = .{ .is_opening = true, .room_for_image = room[0..49] };
    try harness.run(&script);
    try std.testing.expectEqual(0, harness.window.images_shown);
}

test "loop: a frame that would change nothing never reaches the screen" {
    const answers: platform.Event = .{ .clipboard = .{ .from = .clipboard, .result = .nothing } };
    var script = moments_of(12);
    for (script[2..5]) |*moment| moment.event = answers;
    var harness: Harness = .{};
    try harness.run(&script);
    try std.testing.expectEqual(4, harness.draw_count);
    // The app hears of each one that the screen has it.
    try std.testing.expectEqual(4, harness.taken_count);
    try std.testing.expectEqual(1, harness.window.commit_count);
    // What moves draws with the screen, though now and then it moves less than a pixel.
    harness = .{ .wish = .animate };
    try harness.run(&script);
    try std.testing.expectEqual(harness.draw_count, harness.window.commit_count);
    // One that has its image already is shown too, or nobody would ever have that image again.
    harness = .{ .is_image_early = true };
    try harness.run(&script);
    try std.testing.expectEqual(harness.draw_count, harness.window.commit_count);
    // A new size is shown, though the shapes are the same.
    script[7].event = .{ .geometry = .{ .size = .{ .width = 10, .height = 9 }, .scale_120 = 120 } };
    harness = .{};
    try harness.run(&script);
    try std.testing.expectEqual(2, harness.window.commit_count);
    // And so is the frame after one that was lost.
    harness = .{ .trouble = .window_changes, .trouble_count = 1 };
    try harness.run(&script);
    try std.testing.expectEqual(1, harness.lost_count);
    try std.testing.expectEqual(3, harness.window.commit_count);
}

test "loop: an app that hears a lot does not draw for each thing when nothing changes" {
    var script: [400]platform.Moment = undefined;
    for (&script, 1..) |*moment, number| moment.* = .{
        .time_ns = number * ns_per_ms / 10,
        .event = .{ .clipboard = .{ .from = .clipboard, .result = .nothing } },
    };
    var harness: Harness = .{};
    try harness.run(&script);
    // In 40 milliseconds there are three intervals, and the first frame is of nobody.
    try std.testing.expectEqual(1, harness.window.commit_count);
    try std.testing.expect(harness.draw_count <= 1 + 3 * same_max);
    try std.testing.expect(harness.draw_count > 2 * same_max);
}

test "loop: a window that nobody sees any more is not drawn for it" {
    var hidden = wide(10);
    hidden.state.is_hidden = true;
    var smaller = hidden;
    smaller.size.width = 8;
    for ([_]struct { ?Reaction, platform.Geometry, u32 }{
        .{ .same, hidden, 1 },
        // An app that shows it somewhere, one that cannot say it, and a new size.
        .{ .changed, hidden, 2 },
        .{ null, hidden, 2 },
        .{ .same, smaller, 2 },
    }) |case| {
        const when_hidden, const geometry, const drawn = case;
        var harness: Harness = .{ .when_hidden = when_hidden };
        const quiet: [9]platform.Moment = @splat(.{ .time_ns = 5 });
        const away = quiet ++ [_]platform.Moment{
            .{ .time_ns = 6, .event = .{ .geometry = geometry } },
        } ++ quiet;
        try harness.run(&away);
        try std.testing.expectEqual(drawn, harness.draw_count);
        // It is drawn when it is back: not every system keeps what it had.
        harness = .{ .when_hidden = when_hidden };
        try harness.run(&(away ++ [_]platform.Moment{
            .{ .time_ns = 7, .event = .{ .geometry = wide(10) } },
        } ++ quiet));
        try std.testing.expectEqual(drawn + 1, harness.draw_count);
    }
}

test "loop: an animation draws one frame for each one the screen takes" {
    var harness: Harness = .{ .wish = .animate };
    const script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
    try harness.run(&script);
    try std.testing.expectEqual(20, harness.draw_count);
}

/// A moment each 10 milliseconds, as a screen that shows 100 frames in a second.
fn moments_of(comptime count: u32) [count]platform.Moment {
    var script: [count]platform.Moment = undefined;
    for (&script, 1..) |*moment, number| {
        moment.* = .{ .time_ns = number * 10 * std.time.ns_per_ms };
    }
    return script;
}

test "loop: what moves is drawn less often without the focus, and what a person does is not" {
    const focused = 10;
    const away = 15;
    const pressed = 17;
    var script = moments_of(22);
    script[focused - 1].event = .{ .input = .focus_gained };
    script[away - 1].event = .{ .input = .focus_lost };
    script[pressed - 1].event = .{ .geometry = wide(30) };
    var harness: Harness = .{ .wish = .animate, .pace = .{ .inactive_ns = 35 * ns_per_ms } };
    try harness.run(&script);
    // Each 35 until the focus comes at 100, then as often as the screen takes one, and each 35
    // again from 150 on. The new size is seen at once, at 170, and the next one waits from there.
    const expected = [_]u64{ 0, 35, 70, 100, 100, 110, 120, 130, 165, 170, 205 };
    try std.testing.expectEqualSlices(u64, &expected, harness.drawn_ms[0..harness.draw_count]);
}

test "loop: whoever does something sees it at once, also while what moves waits" {
    const events = [_]platform.Event{
        .{ .input = .{ .button_pressed = .left } },
        .{ .clipboard = .{ .from = .clipboard, .result = .nothing } },
        .{ .drop = .left },
        .{ .composed = .{} },
        .{ .asked = .{ .window = .main, .what = .click, .node = 0, .made = 0 } },
        .{ .geometry = wide(30) },
        .popups_changed,
    };
    for (events) |event| {
        errdefer std.debug.print("the event was {t}\n", .{event});
        var script = moments_of(8);
        // Nobody presses anything without being over the window.
        script[1].event = .{ .input = .{ .pointer_entered = .{ .x = 1, .y = 1 } } };
        script[2].event = event;
        var harness: Harness = .{ .wish = .animate, .pace = .{ .inactive_ns = 45 * ns_per_ms } };
        try harness.run(&script);
        const expected = [_]u64{ 0, 30, 75 };
        try std.testing.expectEqualSlices(u64, &expected, harness.drawn_ms[0..harness.draw_count]);
    }
}

test "loop: a frame that waits for its time wakes nobody up before" {
    const allocator = std.testing.allocator;
    var harness: Harness = .{};
    var loop: Harness.TestLoop = .init(.{
        .window = &harness.window,
        .queue = &harness.queue,
        .target = &harness.target,
        .content = &harness.content,
        .background = .transparent,
        .geometry = wide(10),
        .pace = .{ .inactive_ns = 45 * ns_per_ms },
    });
    harness.queue = try .init(allocator, 64);
    defer harness.queue.deinit(allocator);
    harness.target = try .init(allocator, to_pixels(wide(10)), 4, .smallest);
    defer harness.target.deinit(allocator);
    const part = loop.first();
    part.is_urgent = false;
    part.needs_frame = true;
    part.drawn_ns = 10 * ns_per_ms;
    loop.now_ns = 20 * ns_per_ms;
    const view: View = .{ .context = &harness, .draw = &Harness.draw };
    const patience = loop.patience(view);
    try std.testing.expectEqual(null, patience.timeout_ms);
    try std.testing.expectEqual(55 * ns_per_ms, patience.deadline_ns.?);
    // What a person did is due now.
    part.is_urgent = true;
    try std.testing.expectEqual(fence_interval_ms, loop.patience(view).timeout_ms.?);
}

test "loop: a frame that is still drawn wakes up often only who waits for it" {
    const allocator = std.testing.allocator;
    var harness: Harness = .{};
    var loop: Harness.TestLoop = .init(.{
        .window = &harness.window,
        .queue = &harness.queue,
        .target = &harness.target,
        .content = &harness.content,
        .background = .transparent,
        .geometry = wide(10),
        .pace = .{},
    });
    harness.queue = try .init(allocator, 64);
    defer harness.queue.deinit(allocator);
    harness.target = try .init(allocator, to_pixels(wide(10)), 4, .smallest);
    defer harness.target.deinit(allocator);
    const view: View = .{ .context = &harness, .draw = &Harness.draw };
    const part = loop.first();
    part.needs_frame = false;
    try std.testing.expectEqual(null, loop.patience(view).timeout_ms);
    harness.target.schedule.slots[0] = 0;
    defer harness.target.schedule.slots[0] = null;
    try std.testing.expectEqual(settle_interval_ms, loop.patience(view).timeout_ms.?);
    part.needs_frame = true;
    part.is_urgent = true;
    try std.testing.expectEqual(fence_interval_ms, loop.patience(view).timeout_ms.?);
}

test "loop: a hidden window is not drawn and wakes nobody up, and is drawn when it is back" {
    const allocator = std.testing.allocator;
    var harness: Harness = .{};
    harness.queue = try .init(allocator, 64);
    defer harness.queue.deinit(allocator);
    harness.target = try .init(allocator, to_pixels(wide(10)), 4, .smallest);
    defer harness.target.deinit(allocator);
    harness.content = try .init(allocator, 4);
    defer harness.content.deinit(allocator);
    const start = wide(10);
    try harness.window.init(&harness.queue, .{ .geometry = start, .script = &.{} });
    var loop: Harness.TestLoop = .init(.{
        .window = &harness.window,
        .queue = &harness.queue,
        .target = &harness.target,
        .content = &harness.content,
        .background = .transparent,
        .geometry = start,
        .pace = .{ .inactive_ns = 45 * ns_per_ms },
    });
    const view: View = .{ .context = &harness, .draw = &Harness.draw };
    const part = loop.first();
    harness.window.is_away = true;
    for ([_]bool{ true, false }) |is_urgent| {
        part.needs_frame = true;
        part.is_urgent = is_urgent;
        _ = try loop.turn(view);
        try std.testing.expectEqual(0, harness.draw_count);
        const patience = loop.patience(view);
        try std.testing.expectEqual(null, patience.timeout_ms);
        try std.testing.expectEqual(null, patience.deadline_ns);
    }
    harness.window.is_away = false;
    harness.queue.push(5, .{ .geometry = start });
    _ = try loop.turn(view);
    try std.testing.expectEqual(1, harness.draw_count);
}

test "loop: the window hears that a popup was drawn only when it had an image" {
    const quiet: [9]platform.Moment = @splat(.{ .time_ns = 5 });
    for ([_]u32{ 0, 1 }) |busy_every| {
        var harness: Harness = .{ .popup_busy_every = busy_every };
        try harness.run(&quiet);
        const popups = &harness.window.popups[0];
        try std.testing.expect(popups.placed[0]);
        try std.testing.expectEqual(busy_every == 0, popups.drawn[0]);
    }
}

test "loop: what the computer says of its power and its heat changes the pace" {
    const allocator = std.testing.allocator;
    var harness: Harness = .{};
    var sources: platform.Sources = try .init(allocator, .{
        .desktop = .{ .name = "Paced", .hears_power = true },
        .is_scripted = true,
    });
    defer sources.deinit(allocator);
    var loop: Harness.TestLoop = .init(.{
        .window = &harness.window,
        .queue = &harness.queue,
        .target = &harness.target,
        .content = &harness.content,
        .background = .transparent,
        .geometry = wide(10),
        .pace = .{ .inactive_ns = 5, .saving_ns = 7, .hot_ns = 9 },
    });
    const view: View = .{ .context = &harness, .draw = &Harness.draw, .sources = &sources };
    const told = [_]struct { platform.DesktopNews, u64 }{
        .{ .{ .saves_power = true }, 7 },
        .{ .{ .heat = .fair }, 7 },
        .{ .{ .heat = .serious }, 9 },
        .{ .{ .saves_power = false }, 9 },
        .{ .{ .heat = .critical }, 9 },
        .{ .{ .heat = .usual }, 5 },
    };
    for (told) |each| {
        loop.handle(view, .{ .time_ns = 0, .event = .{ .desktop = each[0] } });
        try std.testing.expectEqual(each[1], loop.interval_ns(.main));
    }
}

test "loop: with a pace, waits that end late never add up to a frame of the screen" {
    // Each moment is heard a little late, but not all of them alike.
    var script = moments_of(200);
    for (&script, 0..) |*moment, index| moment.time_ns += (index % 3) * 100 * std.time.ns_per_us;
    for ([_]u64{ 10, 20, 30, 50 }) |pace_ms| {
        var harness: Harness = .{
            .wish = .animate,
            .pace = .{ .inactive_ns = pace_ms * ns_per_ms },
            .late_ns = 900 * std.time.ns_per_us,
        };
        try harness.run(&script);
        try std.testing.expect(harness.draw_count >= 2_000 / pace_ms);
        for (harness.drawn_ms[0..harness.draw_count], 0..) |drawn_ms, index| {
            try std.testing.expectEqual(index * pace_ms, drawn_ms);
        }
    }
}

test "loop: with a pace, a still app draws no more than without it" {
    var harness: Harness = .{ .pace = .calm };
    const script = moments_of(20);
    try harness.run(&script);
    try std.testing.expectEqual(1, harness.draw_count);
}

test "loop: the pace is the longest one of those that count now" {
    var queue: platform.EventQueue = undefined;
    var window: platform.HeadlessWindow = undefined;
    var target: gpu.Recorder = undefined;
    var content: ShownScene = undefined;
    var loop: Harness.TestLoop = .init(.{
        .window = &window,
        .queue = &queue,
        .target = &target,
        .content = &content,
        .background = .transparent,
        .geometry = wide(10),
        .pace = .{ .inactive_ns = 5, .saving_ns = 7, .hot_ns = 9 },
    });
    try std.testing.expectEqual(5, loop.interval_ns(.main));
    loop.input.focused = true;
    try std.testing.expectEqual(0, loop.interval_ns(.main));
    // The focus is in another window of the app.
    try std.testing.expectEqual(5, loop.interval_ns(.of(1)));
    loop.saves_power = true;
    try std.testing.expectEqual(7, loop.interval_ns(.main));
    loop.is_hot = true;
    try std.testing.expectEqual(9, loop.interval_ns(.of(1)));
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
    try harness.run(&script);
    try std.testing.expectEqual(7, harness.last.?.geometry.size.width);
    try std.testing.expectEqual(1, harness.draw_count);
}

test "loop: a frame that was lost is drawn again, once" {
    var harness: Harness = .{ .trouble_count = 1 };
    const script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
    try harness.run(&script);
    try std.testing.expectEqual(2, harness.draw_count);
    try std.testing.expectEqual(1, harness.shown_count);
    try std.testing.expectEqual(1, harness.lost_count);
    try std.testing.expectEqual(1, harness.taken_count);
}

test "loop: a turn handles a limited number of events, and draws before the rest" {
    var harness: Harness = .{ .events_per_turn = 4 };
    var script: [21]platform.Moment = @splat(.{ .time_ns = 5 });
    script[0] = .{ .time_ns = 1, .event = .{ .input = .focus_gained }, .and_next = true };
    for (script[1..11], 0..) |*moment, index| {
        const key: platform.Key = @fromBackingInt(@as(u32, @intCast(index)));
        moment.event = .{ .input = .{ .key_pressed = .{ .key = key } } };
        moment.and_next = index < 9;
    }
    try harness.run(&script);
    try std.testing.expectEqual(11, harness.input_count);
    // The first turn has the size and three events. The second frame waits until the compositor
    // takes the first one, and by then all the events were seen.
    try std.testing.expectEqualSlices(u32, &.{ 3, 11 }, harness.seen[0..2]);
    try std.testing.expectEqual(2, harness.draw_count);
}

test "loop: input that changes nothing draws nothing" {
    var harness: Harness = .{};
    var script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
    script[10].event = .{ .input = .focus_gained };
    try harness.run(&script);
    try std.testing.expectEqual(1, harness.input_count);
    try std.testing.expectEqual(1, harness.draw_count);
}

test "loop: after a lost device the last scene is drawn again, also in a still app" {
    for ([_]gpu.Recorder.Trouble{ .device_lost, .device_lost_later }) |trouble| {
        var harness: Harness = .{ .trouble = trouble, .trouble_count = 1 };
        const script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
        try harness.run(&script);
        try std.testing.expectEqual(1, harness.recovery_count);
        try std.testing.expectEqual(2, harness.draw_count);
        try std.testing.expectEqual(1, harness.shown_count);
    }
}

test "loop: a device that is always lost is an error, not a loop without end" {
    for ([_]gpu.Recorder.Trouble{ .device_lost, .device_lost_later }) |trouble| {
        var harness: Harness = .{ .trouble = trouble, .trouble_count = 100 };
        const script: [50]platform.Moment = @splat(.{ .time_ns = 5 });
        try std.testing.expectError(error.DeviceLost, harness.run(&script));
        try std.testing.expectEqual(3, harness.recovery_count);
        try std.testing.expectEqual(0, harness.shown_count);
    }
}

/// It closes a window as soon as it hears what became of its last frame, as a preview that goes
/// away with the pointer.
const Hasty = struct {
    loop: *Harness.TestLoop,
    draw_count: u32 = 0,

    fn draw(context: *anyopaque, _: Frame, _: *scene.Scene) error{SceneFull}!Wish {
        const hasty: *Hasty = @ptrCast(@alignCast(context));
        hasty.draw_count += 1;
        return .rest;
    }

    fn hear(context: *anyopaque, window: WindowIndex, outcome: Outcome) Reaction {
        const hasty: *Hasty = @ptrCast(@alignCast(context));
        assert(outcome == .replaced);
        hasty.loop.close(window);
        return .same;
    }
};

test "loop: a window that closes when it hears of its last frame is not drawn" {
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.HeadlessWindow = undefined;
    try window.init(&queue, .{ .geometry = wide(10), .script = &.{} });
    var contents: [2]ShownScene = undefined;
    for (&contents) |*content| content.* = try .init(allocator, 4);
    defer for (&contents) |*content| content.deinit(allocator);
    var targets: [2]gpu.Recorder = undefined;
    for (&targets) |*target| target.* = try .init(allocator, to_pixels(wide(10)), 4, .smallest);
    defer for (&targets) |*target| target.deinit(allocator);
    var loop: Harness.TestLoop = .init(.{
        .window = &window,
        .queue = &queue,
        .target = &targets[0],
        .content = &contents[0],
        .background = .transparent,
        .geometry = wide(10),
        .pace = .{},
    });
    loop.open(.of(1), .{
        .target = &targets[1],
        .content = &contents[1],
        .background = .transparent,
        .geometry = wide(10),
    });
    var hasty: Hasty = .{ .loop = &loop };
    const view: View = .{ .context = &hasty, .draw = &Hasty.draw, .outcome = &Hasty.hear };
    const part = &loop.parts[1].?;
    try std.testing.expectEqual(.shown, try loop.draw(view, .of(1), part));
    try std.testing.expectEqual(.shown, part.pending);
    // Its last frame still waits, and a newer one would take its place.
    try std.testing.expectEqual(.nothing, try loop.draw(view, .of(1), part));
    try std.testing.expect(!loop.is_open(.of(1)));
    try std.testing.expectEqual(1, hasty.draw_count);
}

/// It always has one shape more than there is room for.
const Crowd = struct {
    fn draw(_: *anyopaque, _: Frame, target: *scene.Scene) error{SceneFull}!Wish {
        for (0..target.primitives.len + 1) |_| try target.add_rectangle(.{
            .bounds = .{ .x = 0, .y = 0, .width = 1, .height = 1 },
            .color = .{ .red = 1, .green = 2, .blue = 3 },
        });
        unreachable;
    }
};

test "loop: a scene without room for everything shows what fits, and the app goes on" {
    var harness: Harness = .{};
    const allocator = std.testing.allocator;
    harness.queue = try .init(allocator, 64);
    defer harness.queue.deinit(allocator);
    harness.content = try .init(allocator, 4);
    defer harness.content.deinit(allocator);
    harness.target = try .init(allocator, to_pixels(wide(10)), 4, .smallest);
    defer harness.target.deinit(allocator);
    const script: [4]platform.Moment = @splat(.{ .time_ns = 5 });
    try harness.window.init(&harness.queue, .{ .geometry = wide(10), .script = &script });
    var loop: Harness.TestLoop = .init(.{
        .window = &harness.window,
        .queue = &harness.queue,
        .target = &harness.target,
        .content = &harness.content,
        .background = .transparent,
        .geometry = wide(10),
        .pace = .{},
    });
    try loop.run(.{ .context = &harness, .draw = &Crowd.draw });
    try std.testing.expectEqual(4, harness.target.items().len);
    try std.testing.expectEqual(1, harness.target.frame_count);
}

/// It moves without end, and in some of its frames it does not fit.
const Swell = struct {
    wish: Wish = .animate,
    draw_count: u32 = 0,

    fn draw(context: *anyopaque, _: Frame, target: *scene.Scene) error{SceneFull}!Wish {
        const swell: *Swell = @ptrCast(@alignCast(context));
        swell.draw_count += 1;
        const has_more = swell.draw_count % 3 == 0;
        for (0..target.primitives.len + @intFromBool(has_more)) |_| try target.add_rectangle(.{
            .bounds = .{ .x = 0, .y = 0, .width = 1, .height = 1 },
            .color = .{ .red = 1, .green = 2, .blue = 3 },
        });
        return swell.wish;
    }
};

test "loop: what moves goes on after a frame that did not fit, and what is still rests" {
    for ([_]Wish{ .animate, .rest }) |wish| {
        var harness: Harness = .{};
        const allocator = std.testing.allocator;
        harness.queue = try .init(allocator, 64);
        defer harness.queue.deinit(allocator);
        harness.content = try .init(allocator, 4);
        defer harness.content.deinit(allocator);
        harness.target = try .init(allocator, to_pixels(wide(10)), 4, .smallest);
        defer harness.target.deinit(allocator);
        const script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
        try harness.window.init(&harness.queue, .{ .geometry = wide(10), .script = &script });
        var loop: Harness.TestLoop = .init(.{
            .window = &harness.window,
            .queue = &harness.queue,
            .target = &harness.target,
            .content = &harness.content,
            .background = .transparent,
            .geometry = wide(10),
            .pace = .{},
        });
        var swell: Swell = .{ .wish = wish };
        try loop.run(.{ .context = &swell, .draw = &Swell.draw });
        const wanted: u32 = if (wish == .animate) script.len else 1;
        try std.testing.expectEqual(wanted, swell.draw_count);
    }
}

/// What is behind it is another one each time that it hears something.
const Backdrops = struct {
    loop: *Harness.TestLoop,
    count: u32 = 0,
    /// Of each frame, as the target got it.
    seen: [4]scene.Color = undefined,
    draw_count: u32 = 0,

    fn draw(context: *anyopaque, _: Frame, _: *scene.Scene) error{SceneFull}!Wish {
        const backdrops: *Backdrops = @ptrCast(@alignCast(context));
        const target = backdrops.loop.parts[0].?.target;
        // The one before this one.
        if (backdrops.draw_count > 0) backdrops.seen[backdrops.draw_count - 1] = target.background;
        backdrops.draw_count += 1;
        return .rest;
    }

    fn receive(context: *anyopaque, _: InputEvent) Reaction {
        const backdrops: *Backdrops = @ptrCast(@alignCast(context));
        const order = [_]stdx.Backdrop{ .blurred, .solid, .clear };
        backdrops.loop.set_backdrop(.main, order[backdrops.count % order.len]);
        backdrops.count += 1;
        return .same;
    }
};

test "loop: the alpha of the background counts only while something is seen behind the window" {
    var harness: Harness = .{};
    const allocator = std.testing.allocator;
    harness.queue = try .init(allocator, 64);
    defer harness.queue.deinit(allocator);
    harness.content = try .init(allocator, 4);
    defer harness.content.deinit(allocator);
    harness.target = try .init(allocator, to_pixels(wide(10)), 4, .smallest);
    defer harness.target.deinit(allocator);
    const quiet: [4]platform.Moment = @splat(.{ .time_ns = 5 });
    const gained: [1]platform.Moment = .{.{ .time_ns = 5, .event = .{ .input = .focus_gained } }};
    const lost: [1]platform.Moment = .{.{ .time_ns = 5, .event = .{ .input = .focus_lost } }};
    const script = quiet ++ gained ++ quiet ++ lost ++ quiet ++ gained ++ quiet;
    try harness.window.init(&harness.queue, .{ .geometry = wide(10), .script = &script });
    const color: scene.Color = .{ .red = 250, .green = 250, .blue = 240, .alpha = 100 };
    // Without a backdrop it is a solid one, as in an app.
    var loop: Harness.TestLoop = .init(.{
        .window = &harness.window,
        .queue = &harness.queue,
        .target = &harness.target,
        .content = &harness.content,
        .background = color,
        .geometry = wide(10),
        .pace = .{},
    });
    var backdrops: Backdrops = .{ .loop = &loop };
    try loop.run(.{
        .context = &backdrops,
        .draw = &Backdrops.draw,
        .input = &Backdrops.receive,
    });
    try std.testing.expectEqual(4, backdrops.draw_count);
    backdrops.seen[3] = harness.target.background;
    for ([_]u8{ 255, 100, 255, 100 }, backdrops.seen) |alpha, seen| {
        var wanted = color;
        wanted.alpha = alpha;
        try std.testing.expectEqual(wanted, seen);
    }
}

test "loop: a script that goes back in time and repeats itself does no harm" {
    var harness: Harness = .{};
    const script = [_]platform.Moment{
        .{ .time_ns = 9, .event = .frame_taken, .and_next = true },
        .{ .time_ns = 3, .event = .frame_taken },
        .{ .time_ns = 0, .event = .{ .geometry = wide(std.math.maxInt(u32)) } },
        .{ .time_ns = 8, .event = .close_requested, .and_next = true },
        .{ .time_ns = 8, .event = .{ .input = .focus_gained } },
    };
    try harness.run(&script);
    try std.testing.expectEqual(9, harness.last.?.time_ns);
    try std.testing.expectEqual(0, harness.input_count);
}

test "loop: what the lost device had is shown again, also when the app is told something" {
    for ([_]bool{ false, true }) |hears| {
        var harness: Harness = .{ .trouble = .device_lost_later, .trouble_count = 1 };
        var script: [20]platform.Moment = @splat(.{ .time_ns = 5 });
        // An answer that changes nothing of what the app shows.
        if (hears) script[1].event = .{ .clipboard = .{ .from = .clipboard, .result = .nothing } };
        try harness.run(&script);
        try std.testing.expectEqual(1, harness.recovery_count);
        try std.testing.expectEqual(1, harness.shown_count);
    }
}
