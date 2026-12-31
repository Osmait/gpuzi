//! What the interface keeps of each window of the app: what it shows, and what is known of it while
//! it is open.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const platform = @import("platform");
const stdx = @import("stdx");
const Float = @import("loop.zig").Float;
const KeptInk = @import("kept_ink.zig").KeptInk;
const assert = stdx.assert;

pub const AppWindow = struct {
    index: stdx.WindowIndex,
    /// Reserved with the app, for whichever opens here (ADR 0041).
    frame: core.Frame,
    /// What it painted last.
    kept_ink: KeptInk,
    now: Now = .{},
    /// Who hears that the user closed it, or that it did not open, each time that one should here.
    on_closed: ?core.Handler = null,
    /// Who decides whether it closes when the user asks for it.
    on_close: ?core.Handler = null,
    /// Who asked for a picture of it last, until it hears of it.
    on_painted: ?core.HandlerOf(stdx.WindowPicture) = null,
    /// There will be no picture, and who asked for it has not heard of it yet.
    is_picture_lost: bool = false,
    /// It closed, and who listens has not heard of it yet.
    is_unheard: bool = false,

    /// And how many changes the entities had then.
    last_reading: ?struct { known: core.Reading.Known, change_count: u64 } = null,

    /// What is known of it while it is open, and nothing of it is of the next one.
    pub const Now = struct {
        /// Drawn since it opened.
        is_shown: bool = false,
        /// The app took it off the screen, where it still has all that it had.
        is_away: bool = false,
        /// How the desktop shows it, as it was drawn last.
        state: stdx.WindowState = .{},
        /// Who had the focus when the views that read it were marked for the last time.
        focus: ?core.ElementId = null,
        /// For who does not see it.
        title: stdx.WindowTitle = .{},
        /// Given to the compositor, which has not taken it yet.
        on_its_way: ?core.FrameNumber = null,
        /// When an image that is seen in it changes.
        images_due_ns: ?u64 = null,
        /// The videos that its last frame named, also the ones that show nothing yet.
        videos_named: gpu.VideoSet = .empty,
        /// Where its last frame wants the views of the system.
        native_places: [stdx.native_views_max]?stdx.NativePlace = @splat(null),
        /// Whether its last frame was without some image or drawing, for lack of room.
        leaves_out: bool = false,
        /// The same, for a shape of a drawing that has more pixels or strips than are worked out.
        draws_too_much: bool = false,
        /// Painting its last frame again would paint the same, until an image is forgotten.
        is_settled: bool = false,
        /// How many images were forgotten then.
        forgotten_count: u32 = 0,
        /// Whether some frame had more shapes in its drawings than are remembered. It is told once.
        was_shapes_full: bool = false,
        /// Whether some frame had more pictures than the atlas holds. It is told once.
        was_atlas_full: bool = false,
        /// The same for letters.
        was_letters_full: bool = false,
        was_short_of_bytes: bool = false,
        /// The same for a letter that is too large to be shown.
        was_letter_left_out: bool = false,
        /// The same for a piece of an image.
        was_picture_left_out: bool = false,
        /// Where the floats of its last scene are in what it drew, for the popups (ADR 0038).
        floats: [platform.popups_max]Float = undefined,
        float_count: u32 = 0,
        /// How many of them the last frame showed in popups, which the window does not cut.
        popup_count: u32 = 0,
    };

    /// The window says its size before its first frame.
    pub fn init(
        allocator: std.mem.Allocator,
        index: stdx.WindowIndex,
        limits: core.FrameLimits,
    ) std.mem.Allocator.Error!AppWindow {
        var frame: core.Frame = try .init(allocator, limits, .{ .width = 0, .height = 0 });
        errdefer frame.deinit(allocator);
        return .{
            .index = index,
            .frame = frame,
            .kept_ink = try .init(allocator, limits.primitives),
        };
    }

    pub fn deinit(window: *AppWindow, allocator: std.mem.Allocator) void {
        window.frame.deinit(allocator);
        window.kept_ink.deinit(allocator);
        window.* = undefined;
    }

    /// Whoever closed it. Only who has to hear of it is still known.
    pub fn close(window: *AppWindow) void {
        window.leave_screen();
        window.frame.leave();
        window.now = .{};
    }

    /// Who waits for a picture of it hears that there is none.
    pub fn lose_picture(window: *AppWindow) void {
        window.is_picture_lost = window.on_painted != null;
    }

    /// The same for one that opens again at once with what it has, as the first one of an app that
    /// comes after another. What was told of it is not told again, and the first input says where
    /// the mouse is.
    pub fn leave_screen(window: *AppWindow) void {
        window.forget_frame();
        window.frame.end_composition();
        window.now.is_shown = false;
        window.now.float_count = 0;
        window.now.popup_count = 0;
    }

    /// The frame on its way of a surface that is gone: nobody will say what became of it. The next
    /// one shows its content again.
    pub fn forget_frame(window: *AppWindow) void {
        const number = window.now.on_its_way orelse return;
        window.now.on_its_way = null;
        const was_known = window.frame.discard(number);
        assert(was_known);
    }

    /// What the store said of "the window" until `turn`.
    pub const Turned = struct {
        store: *core.Store,
        state: stdx.WindowState,
        described: @FieldType(core.Store, "described_window"),

        pub fn back(turned: Turned) void {
            turned.store.window_state = turned.state;
            turned.store.described_window = turned.described;
        }
    };

    /// Whoever describes its views calls this first: they read how the desktop shows this
    /// window, who has the focus in it and where things are in it, and not in the one that is being
    /// handled.
    pub fn turn(window: *const AppWindow, store: *core.Store) Turned {
        defer {
            store.window_state = window.now.state;
            store.described_window = .{
                .index = window.index,
                .focus = window.frame.focus.current,
            };
        }
        return .{
            .store = store,
            .state = store.window_state,
            .described = store.described_window,
        };
    }

    pub fn build(window: *AppWindow, store: *core.Store) core.FrameResult {
        const turned = window.turn(store);
        defer turned.back();
        const result = window.frame.build(store.source());
        if (window.frame.take_repeated_key()) |id| {
            const format = "two elements of {s} have the key {d}, so the focus or the pointer " ++
                "may find the wrong one";
            stdx.log.warn(format, .{ store.name_of(id.view), id.key });
        }
        return result;
    }

    pub fn read(window: *AppWindow, store: *core.Store) ?core.Reading {
        var reading = window.read_frame(store) orelse return null;
        reading.has_popups = window.now.popup_count > 0;
        return reading;
    }

    fn read_frame(window: *AppWindow, store: *core.Store) ?core.Reading {
        const turned = window.turn(store);
        defer turned.back();
        // A screen reader asks one thing in each turn, and nothing changes between most of them.
        if (window.last_reading) |last| if (last.change_count == store.change_count) {
            if (window.frame.read_again(last.known)) |reading| return reading;
        };
        const reading = window.frame.read(store.source()) orelse return null;
        window.last_reading = .{ .known = reading.known(), .change_count = store.change_count };
        return reading;
    }

    /// The edge or the corner of the window that is at a point, when pulling it is up to the app.
    pub fn edge_at(window: *const AppWindow, x: f32, y: f32) ?stdx.WindowEdge {
        if (!window.now.state.has_own_edges) return null;
        const size = window.frame.window;
        // What floats may leave the window, where nothing is of its edges, and covers them inside.
        if (x < 0 or y < 0 or x >= size.width or y >= size.height) return null;
        if (window.frame.is_under_float(x, y)) return null;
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
};
