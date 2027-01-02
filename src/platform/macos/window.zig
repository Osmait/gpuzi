//! The app on a Mac: what AppKit says to all of it, how it waits, and its windows. What happened is
//! only noted in the queue, as with Wayland.
//!
//! AppKit has one thread for its windows, and it is the one that calls everything here.

const std = @import("std");
const stdx = @import("stdx");
const Clipboard = @import("../clipboard.zig").Clipboard;
const EventQueue = @import("../event.zig").EventQueue;
const Geometry = @import("../event.zig").Geometry;
const Id = objc.Id;
const InputMethod = @import("input_method.zig").InputMethod;
const MacClipboard = @import("clipboard.zig").MacClipboard;
const MacDrag = @import("drag.zig").MacDrag;
const MacMenus = @import("app_menu.zig").MacMenus;
const MacPreview = @import("preview.zig").MacPreview;
const MacSurroundings = @import("surroundings.zig").MacSurroundings;
const Patience = @import("../sources.zig").Patience;
const PopupBox = @import("../popups.zig").Box;
const PopupShown = @import("../popups.zig").Shown;
const PopupState = @import("../popups.zig").State(*anyopaque);
const PollList = @import("../poll_list.zig").PollList;
const Size = @import("../event.zig").Size;
const Surface = @import("surface.zig").Surface;
const TitleBar = @import("title_bar.zig").TitleBar;
const Watcher = @import("run_loop.zig").Watcher;
const Writing = @import("../writing.zig").Writing;
const menu_action_of = @import("app_menu.zig").action_of;
const cursor_of = @import("surface.zig").cursor_of;
const now_ns = @import("../clock.zig").now_ns;
const windows_max = @import("../event.zig").windows_max;
const window_options = @import("../window_options.zig");
const WindowIndex = stdx.WindowIndex;
const objc = stdx.objc;
const send = objc.send;
const assert = stdx.assert;

/// More than arrive between two frames. What is left comes in the next wait.
const events_per_wait_max = 256;
/// A real app, with its icon in the Dock and its menu.
const policy_regular: isize = 0;
/// Without an icon in the Dock and without menus.
const policy_accessory: isize = 1;
const any_event = std.math.maxInt(usize);
/// The type of an event that only ends the wait.
const type_of_wake: usize = 15;
const type_key_up: usize = 11;
const command_held: usize = 1 << 20;
const terminate_cancel: usize = 0;
/// `kCoreEventClass` and `kAEQuitApplication`, which are four letters each.
const event_class_core = std.mem.readInt(u32, "aevt", .big);
const event_quit = std.mem.readInt(u32, "quit", .big);
const key_error = std.mem.readInt(u32, "errn", .big);
const user_cancelled: i32 = -128;
/// What names an event that waits for its answer.
const Suspension = ?*opaque {};
/// How many may wait to hear that the app closed: the end of the session, the Dock, a script.
const quits_max = 4;

/// What runs a turn of the app when AppKit does not return, because somebody pulls from an edge of
/// a window or holds a menu open.
const Busy = struct {
    context: *anyopaque,
    turn: *const fn (*anyopaque) anyerror!void,
};

pub const MacWindow = struct {
    application: Id,
    delegate: Id = null,
    watcher: Watcher = undefined,
    has_watcher: bool = false,
    /// One for each window that is open. The first one is the app.
    surfaces: [windows_max]?Surface = @splat(null),
    queue: *EventQueue,
    clipboard: ?MacClipboard = null,
    /// Null for an app that neither drags nor takes what is dragged.
    drag: ?MacDrag = null,
    input_method: InputMethod,
    /// The keys that the app knows to be held, in whichever of its windows has the focus.
    held: stdx.Modifiers = .{},
    /// They are not the ones of when the fingers last turned the wheel.
    ends_inertia: bool = false,
    /// Two fingers slide, or went up and nobody said yet that nothing moves any more.
    has_slid: bool = false,
    /// What a title bar of the app asks of the system.
    title_bar: TitleBar = .{},
    around: MacSurroundings = .{},
    menus: MacMenus = .{},
    preview: MacPreview = .{},
    /// Null while no app says what is in its windows.
    hearing: ?stdx.Hearing = null,
    options: stdx.MacOptions = .{},
    /// The shape over what is under the pointer now.
    shape: stdx.PointerShape = .default,
    busy: ?Busy = null,
    /// Inside of `wait`, so what arrives has to end it.
    is_waiting: bool = false,
    has_waited: bool = false,
    is_woken: bool = false,
    /// AppKit handles an event, which may take as long as the person holds the button.
    is_sending: bool = false,
    is_turning: bool = false,
    /// Those who asked the app to end, the first one first. They hear about it once it closed.
    quits_asked: [quits_max]Suspension = @splat(null),
    quits_count: u32 = 0,
    /// Of a turn inside of a callback, which cannot return an error. A turn draws and hears, so
    /// what may go wrong in it is of `gpu` and `runtime`, which are not known here. `wait` only
    /// passes it on, and nobody casts it back, so a set with those names would check nothing.
    failure: ?anyerror = null,

    pub const Options = window_options.Options;
    pub const WindowOptions = window_options.WindowOptions;
    pub const Handles = window_options.Handles;

    /// In place, because AppKit keeps pointers to it. `queue` must outlive it. Only in the first
    /// thread of the program.
    pub fn init(window: *MacWindow, queue: *EventQueue, options: Options) !void {
        if (options.layer != null) return error.LayerShellMissing;
        const pool: objc.Pool = .start();
        defer pool.end();
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{}) orelse
            return error.DesktopMissing;
        window.* = .{
            .application = application,
            .queue = queue,
            .input_method = .{ .queue = queue },
            .options = options.mac,
        };
        repeat_held_keys();
        if (options.clipboard) |memory| {
            window.clipboard = .{
                .queue = queue,
                .memory = memory,
                .dragger = .{ .context = window, .start = &start_drag },
            };
            if (memory.limits.drop_bytes_max > 0) {
                window.drag = .{ .queue = queue, .memory = memory };
            }
        }
        errdefer window.deinit();
        const policy = if (options.mac.in_dock) policy_regular else policy_accessory;
        _ = send(objc.Bool, application, "setActivationPolicy:", .{policy});
        window.delegate = create_delegate(window);
        send(void, application, "setDelegate:", .{window.delegate});
        add_menu(application, options.title);
        window.around.listen();
        try window.watcher.init(window, wake_from_watcher);
        window.has_watcher = true;
        send(void, application, "finishLaunching", .{});
        hear_quit(window.delegate);
        try window.open(.main, stdx.hand_on(WindowOptions, options, .{
            .dialog = false,
        }, &.{ "clipboard", "mac" }));
    }

    pub fn open(window: *MacWindow, which: WindowIndex, options: WindowOptions) !void {
        assert(window.surfaces[which.index()] == null);
        if (options.layer != null) return error.LayerShellMissing;
        const pool: objc.Pool = .start();
        defer pool.end();
        window.surfaces[which.index()] = @as(Surface, undefined);
        errdefer window.surfaces[which.index()] = null;
        try window.surfaces[which.index()].?.init(window, which, options);
    }

    pub fn close_window(window: *MacWindow, which: WindowIndex) void {
        assert(which != .main);
        const pool: objc.Pool = .start();
        defer pool.end();
        if (window.drag) |*drag| drag.said.forget(which);
        if (window.surfaces[which.index()]) |*surface| surface.deinit();
        window.surfaces[which.index()] = null;
    }

    /// Also cleans up an `init` that stopped half way.
    pub fn deinit(window: *MacWindow) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        // The first one last: its dialogs are children of it.
        var index: usize = windows_max;
        while (index > 0) {
            index -= 1;
            if (window.surfaces[index]) |*surface| surface.deinit();
            window.surfaces[index] = null;
        }
        if (window.has_watcher) window.watcher.deinit();
        if (window.drag) |*drag| drag.deinit();
        window.around.deinit();
        window.menus.deinit();
        window.preview.deinit();
        window.answer_quit();
        send(void, window.application, "setDelegate:", .{@as(Id, null)});
        if (window.delegate) |delegate| {
            objc.set_owner(delegate, null);
            objc.release(delegate);
        }
        window.* = undefined;
    }

    /// It belongs to the window. Without memory for it nothing is copied, and what is asked for
    /// gets an answer without it.
    pub fn clipboard_access(window: *MacWindow) Clipboard {
        if (window.clipboard) |*clipboard| return clipboard.access();
        return .none(window.queue);
    }

    pub fn start_drag(
        context: *anyopaque,
        which: WindowIndex,
        what: stdx.Dragging,
    ) Clipboard.WriteError!void {
        const window: *MacWindow = @ptrCast(@alignCast(context));
        const drag = if (window.drag) |*some| some else return error.NotAvailable;
        const opened = &window.surfaces[which.index()];
        const surface = if (opened.*) |*some| some else return error.NotAvailable;
        try drag.start(surface.drag_start() orelse return error.NotAvailable, what);
        surface.pointer_taken();
    }

    pub fn handles(window: *const MacWindow) Handles {
        return window.handles_of(.main);
    }

    pub fn handles_of(window: *const MacWindow, which: WindowIndex) Handles {
        const layer = window.surfaces[which.index()].?.layer;
        return .{ .display = @ptrCast(window.application.?), .surface = @ptrCast(layer.?) };
    }

    pub fn geometry(window: *const MacWindow) Geometry {
        return window.geometry_of(.main);
    }

    pub fn geometry_of(window: *const MacWindow, which: WindowIndex) Geometry {
        return window.surfaces[which.index()].?.geometry();
    }

    pub fn crops(_: *const MacWindow, _: WindowIndex) bool {
        return false;
    }

    /// While somebody pulls from an edge, AppKit does not return from an event. Then this draws.
    pub fn while_busy(
        window: *MacWindow,
        context: *anyopaque,
        turn: *const fn (*anyopaque) anyerror!void,
    ) void {
        window.busy = .{ .context = context, .turn = turn };
    }

    /// Returns once something arrives from anywhere, or when the patience ends.
    pub fn wait(window: *MacWindow, patience: Patience) !void {
        assert(!window.is_waiting);
        const pool: objc.Pool = .start();
        defer pool.end();
        window.around.around.deliver(now_ns(), window.queue);
        var list: PollList = .{};
        const asked = patience.prepare_wait(&list, window.queue);
        const limit_ms = if (window.queue.count > 0) 0 else list.timeout(now_ns(), asked);
        window.watcher.prepare(&list);
        window.is_waiting = true;
        // The system starts the app inside of the first one, which takes long. A window that is
        // already open gets its first frame before that.
        const has_window = for (&window.surfaces) |*each| {
            if (each.* != null) break true;
        } else false;
        if (window.has_waited or !has_window) window.take_events(limit_ms);
        window.has_waited = true;
        window.is_waiting = false;
        if (window.failure) |failure| {
            window.failure = null;
            return failure;
        }
        window.around.around.deliver(now_ns(), window.queue);
        window.watcher.take_ready(&list);
        try patience.after_wait(&list, window.queue);
    }

    fn take_events(window: *MacWindow, limit_ms: ?u31) void {
        const mode = objc.string("kCFRunLoopDefaultMode");
        const date = objc.class("NSDate");
        const past = send(Id, date, "distantPast", .{});
        var until = if (limit_ms) |ms| send(Id, date, "dateWithTimeIntervalSinceNow:", .{
            @as(f64, @floatFromInt(ms)) / std.time.ms_per_s,
        }) else send(Id, date, "distantFuture", .{});
        for (0..events_per_wait_max) |_| {
            const event = send(
                Id,
                window.application,
                "nextEventMatchingMask:untilDate:inMode:dequeue:",
                .{ @as(usize, any_event), until, mode, objc.bool_of(true) },
            ) orelse {
                // A menu that is open takes events by itself, also the one that wakes this. With
                // nothing left there is none, and the next one has to be asked for.
                window.is_woken = false;
                return;
            };
            until = past;
            window.pass_event(event);
        }
    }

    fn pass_event(window: *MacWindow, event: Id) void {
        const kind = send(usize, event, "type", .{});
        if (kind == type_of_wake) {
            window.is_woken = false;
            return;
        }
        window.is_sending = true;
        defer window.is_sending = false;
        if (is_press(kind)) window.hear_press(event);
        const flags = send(usize, event, "modifierFlags", .{});
        if (kind == type_key_up and flags & command_held != 0) {
            // AppKit tells nobody that a key went up while command is held, and it would be held
            // for ever.
            const focused = send(Id, window.application, "keyWindow", .{});
            return send(void, focused, "sendEvent:", .{event});
        }
        send(void, window.application, "sendEvent:", .{event});
    }

    /// A press in the title bar, or in its buttons, is told to nobody else.
    fn hear_press(window: *MacWindow, event: Id) void {
        const pressed = send(Id, event, "window", .{}) orelse return;
        for (&window.surfaces) |*slot| if (slot.*) |*surface| {
            if (surface.object != pressed) continue;
            const place = send(objc.Point, event, "locationInWindow", .{});
            const inside = send(objc.Point, surface.view, "convertPoint:fromView:", .{
                place, @as(Id, null),
            });
            if (surface.is_of_system(inside)) surface.pressed_frame();
        };
    }

    /// Not only its first window, so an app that goes on without one knows that it has to end.
    fn ask_to_quit(window: *MacWindow) void {
        window.queue.push(now_ns(), .quit_requested);
        window.wake();
    }

    /// The app closed, so whoever asked for it may go on.
    fn answer_quit(window: *MacWindow) void {
        const manager = send(Id, objc.class("NSAppleEventManager"), "sharedAppleEventManager", .{});
        send(void, manager, "removeEventHandlerForEventClass:andEventID:", .{
            event_class_core, event_quit,
        });
        for (window.quits_asked[0..window.quits_count]) |asked| {
            send(void, manager, "resumeWithSuspensionID:", .{asked});
        }
        window.quits_count = 0;
    }

    /// The app heard that somebody wants it closed, and stays. What waits is only about all of the
    /// app, which its first window stands for.
    pub fn keep_window(window: *MacWindow, which: WindowIndex) void {
        if (which != .main or window.quits_count == 0) return;
        const pool: objc.Pool = .start();
        defer pool.end();
        const manager = send(Id, objc.class("NSAppleEventManager"), "sharedAppleEventManager", .{});
        for (window.quits_asked[0..window.quits_count]) |asked| cancel_quit(manager, asked);
        window.quits_count = 0;
    }

    /// The app is still open, so nobody hears a yes meanwhile. An app may stay without saying it,
    /// and then whoever asked first has waited for the longest and hears that it was cancelled.
    fn wait_to_quit(window: *MacWindow) void {
        const manager = send(Id, objc.class("NSAppleEventManager"), "sharedAppleEventManager", .{});
        const asked = send(Suspension, manager, "suspendCurrentAppleEvent", .{}) orelse return;
        if (window.quits_count == quits_max) {
            cancel_quit(manager, window.quits_asked[0]);
            window.quits_count -= 1;
            std.mem.copyForwards(Suspension, &window.quits_asked, window.quits_asked[1..]);
        }
        window.quits_asked[window.quits_count] = asked;
        window.quits_count += 1;
    }

    fn wake_from_watcher(context: *anyopaque) void {
        const window: *MacWindow = @ptrCast(@alignCast(context));
        window.wake();
    }

    /// Ends the wait, which otherwise only ends with an event of AppKit.
    pub fn wake(window: *MacWindow) void {
        if (!window.is_waiting or window.is_woken) return;
        post_wake(window.application);
        window.is_woken = true;
    }

    /// Something that the next frame shows is here. When AppKit does not return, the turn of the
    /// app happens here instead of after the wait.
    pub fn arrived(window: *MacWindow) void {
        window.wake();
        if (window.is_sending) window.turn_now();
    }

    /// For when the system wants an answer of the app, and not only to tell it something.
    pub fn turn_now(window: *MacWindow) void {
        if (!window.is_waiting) return;
        if (window.is_turning or window.failure != null) return;
        const busy = window.busy orelse return;
        window.is_turning = true;
        defer window.is_turning = false;
        busy.turn(busy.context) catch |failure| {
            window.failure = failure;
        };
    }

    /// The system says when one was taken, also of a window that is not seen.
    pub fn takes_frames(_: *const MacWindow, _: WindowIndex) bool {
        return true;
    }

    pub fn prepare_commit(window: *MacWindow, which: WindowIndex, _: Size) !void {
        window.surfaces[which.index()].?.expect_frame();
    }

    /// What floats in a window, after its frame is on its way. See `popups.zig`.
    pub fn show_popups(window: *MacWindow, which: WindowIndex, boxes: []const PopupBox) !void {
        const pool: objc.Pool = .start();
        defer pool.end();
        window.surfaces[which.index()].?.show_popups(boxes);
    }

    /// After the frame that left them their place.
    pub fn place_native_views(
        window: *MacWindow,
        which: WindowIndex,
        shown: *const stdx.NativeViewsShown,
    ) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        const surface = &window.surfaces[which.index()].?;
        surface.native_views.place(surface.view, shown);
    }

    pub fn popup_state(window: *const MacWindow, which: WindowIndex, index: u32) PopupState {
        return window.surfaces[which.index()].?.popups.state(index);
    }

    /// Nothing waits for its image, as the surface of Wayland does.
    pub fn prepare_popup(_: *MacWindow, _: WindowIndex, _: u32, _: PopupShown) void {}

    /// The frame was lost. The screen says when it wants another one all the same.
    pub fn commit(_: *MacWindow, _: WindowIndex) void {}

    /// Whoever writes in the window with the focus. The system asks for it when a key arrives.
    pub fn tell_writing(window: *MacWindow, writing: ?Writing) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        window.input_method.tell(writing);
    }

    pub fn tell_pointer(window: *MacWindow, shape: stdx.PointerShape) void {
        if (window.shape == shape) return;
        window.shape = shape;
        window.show_pointer();
    }

    /// AppKit forgets it when the pointer enters a window.
    pub fn show_pointer(window: *MacWindow) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        send(void, cursor_of(window.shape), "set", .{});
    }

    /// Instead of the ones that were there.
    pub fn set_menus(window: *MacWindow, asked: stdx.AppMenusAsked) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        window.menus.set(window.delegate, asked);
    }

    /// The word is of Wayland. A Mac asks for none. Who asks for it is the person, in the tray or
    /// with a shortcut, while another app is in front: `activate` waits for that one to give way,
    /// and it does not know that it should.
    pub fn raise(window: *MacWindow, which: WindowIndex, _: [:0]const u8) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        const pool: objc.Pool = .start();
        defer pool.end();
        // The person hid the whole app, and its windows would stay so.
        if (objc.is_yes(send(objc.Bool, window.application, "isHidden", .{}))) {
            send(void, window.application, "unhide:", .{@as(Id, null)});
        }
        surface.show();
        send(void, window.application, "activateIgnoringOtherApps:", .{objc.bool_of(true)});
    }

    /// Off the screen until `raise`, or until the person opens the app again.
    pub fn hide_window(window: *MacWindow, which: WindowIndex) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        const pool: objc.Pool = .start();
        defer pool.end();
        surface.hide();
    }

    /// Whether the person sees it now. For who opens the app again in the Dock or in the Finder.
    fn bring_back(window: *MacWindow) bool {
        const surface = if (window.surfaces[0]) |*some| some else return false;
        if (!surface.is_away) return false;
        window.raise(.main, "");
        return true;
    }

    pub fn control(window: *MacWindow, which: WindowIndex, command: stdx.WindowCommand) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        const pool: objc.Pool = .start();
        defer pool.end();
        surface.control(command);
    }

    /// Only the app knows where its title bar is. What a double press there does, the person chose.
    pub fn press_title_bar_twice(window: *MacWindow, which: WindowIndex) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        const pool: objc.Pool = .start();
        defer pool.end();
        surface.do_double_press();
    }

    /// For the dialogs of `MacDesktop`, which open over it.
    pub fn name_of(window: *MacWindow, which: WindowIndex) []const u8 {
        const surface = if (window.surfaces[which.index()]) |*some| some else return "";
        return surface.name();
    }
};

/// An event that says nothing. For what the system tells in another way than with an event, which
/// does not end the wait.
pub fn post_wake(application: Id) void {
    const event = send(
        Id,
        objc.class("NSEvent"),
        "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
            "subtype:data1:data2:",
        .{
            type_of_wake,    @as(objc.Point, .{ .x = 0, .y = 0 }),
            @as(usize, 0),   @as(f64, 0),
            @as(isize, 0),   @as(Id, null),
            @as(c_short, 0), @as(isize, 0),
            @as(isize, 0),
        },
    );
    send(void, application, "postEvent:atStart:", .{ event, objc.bool_of(true) });
}

fn is_press(kind: usize) bool {
    const left = 1;
    const right = 3;
    const other = 25;
    return kind == left or kind == right or kind == other;
}

pub fn create_delegate(window: *MacWindow) Id {
    const class = objc.define("GpuziDelegate", "NSObject", &.{
        .{
            .name = "applicationShouldTerminate:",
            .types = "Q@:@",
            .function = @ptrCast(&should_terminate),
        },
        .{
            .name = "gpuziQuit:withReplyEvent:",
            .types = "v@:@@",
            .function = @ptrCast(&on_quit),
        },
        .{
            .name = "applicationShouldHandleReopen:hasVisibleWindows:",
            .types = "B@:@B",
            .function = @ptrCast(&on_reopen),
        },
        .{ .name = "gpuziMenu:", .types = "v@:@", .function = @ptrCast(&on_menu) },
        .{ .name = "gpuziSystem:", .types = "v@:@", .function = @ptrCast(&on_system_item) },
        .{ .name = "validateMenuItem:", .types = "B@:@", .function = @ptrCast(&can_choose) },
        .{ .name = "applicationDockMenu:", .types = "@@:@", .function = @ptrCast(&dock_menu) },
        .{ .name = "application:openURLs:", .types = "v@:@@", .function = @ptrCast(&on_links) },
    });
    const delegate = send(Id, send(Id, class, "alloc", .{}), "init", .{});
    objc.set_owner(delegate, window);
    return delegate;
}

/// Whether AppKit does what is usual, which knows nothing of a window that the app put away.
fn on_reopen(delegate: Id, _: objc.Selector, _: Id, has_visible: objc.Bool) callconv(.c) objc.Bool {
    const window = objc.owner_of(MacWindow, delegate) orelse return objc.bool_of(true);
    return objc.bool_of(objc.is_yes(has_visible) or !window.bring_back());
}

fn on_menu(delegate: Id, _: objc.Selector, item: Id) callconv(.c) void {
    const window = objc.owner_of(MacWindow, delegate) orelse return;
    window.around.around.set_menu(menu_action_of(item) orelse return);
    post_wake(window.application);
}

fn on_system_item(_: Id, _: objc.Selector, item: Id) callconv(.c) void {
    @import("app_menu.zig").do_system(item);
}

fn can_choose(delegate: Id, _: objc.Selector, item: Id) callconv(.c) objc.Bool {
    const window = objc.owner_of(MacWindow, delegate) orelse return objc.bool_of(false);
    return objc.bool_of(window.menus.can_do(item));
}

fn dock_menu(delegate: Id, _: objc.Selector, _: Id) callconv(.c) Id {
    const window = objc.owner_of(MacWindow, delegate) orelse return null;
    return window.menus.dock;
}

/// Also the files that are opened with the app, or let go over its icon.
fn on_links(delegate: Id, _: objc.Selector, _: Id, urls: Id) callconv(.c) void {
    const window = objc.owner_of(MacWindow, delegate) orelse return;
    for (0..send(usize, urls, "count", .{})) |index| {
        const url = send(Id, urls, "objectAtIndex:", .{index});
        const link = objc.bytes_of(send(Id, url, "absoluteString", .{}));
        window.around.around.add_link(link);
    }
    post_wake(window.application);
}

pub fn shared_application() Id {
    return send(Id, objc.class("NSApplication"), "sharedApplication", .{});
}

/// The system would show accents to choose from over a key that is held, and then put one in the
/// place of the letter before the caret, which it cannot do here. So the key repeats, as on Linux.
/// Only for this program, and nothing of it is saved.
fn repeat_held_keys() void {
    const no = send(Id, objc.class("NSNumber"), "numberWithBool:", .{objc.bool_of(false)});
    const usual = send(Id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{
        no, objc.string("ApplePressAndHoldEnabled"),
    });
    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    send(void, defaults, "registerDefaults:", .{usual});
}

/// From the menu of the app. AppKit would end the program right here, and it could not finish what
/// it does after `run`. The app hears it, and ends if it does not say otherwise.
fn should_terminate(delegate: Id, _: objc.Selector, _: Id) callconv(.c) usize {
    if (objc.owner_of(MacWindow, delegate)) |window| window.ask_to_quit();
    return terminate_cancel;
}

/// The Dock, and the end of the session, ask with an event. AppKit would answer it with what
/// `should_terminate` says, and a no stops the end of the session. "Later" is no way out: then
/// AppKit does not return, and ends the program as soon as it hears yes. So the event waits here.
fn hear_quit(delegate: Id) void {
    const manager = send(Id, objc.class("NSAppleEventManager"), "sharedAppleEventManager", .{});
    const name = "setEventHandler:andSelector:forEventClass:andEventID:";
    send(void, manager, name, .{
        delegate, objc.selector("gpuziQuit:withReplyEvent:"), event_class_core, event_quit,
    });
}

fn on_quit(delegate: Id, _: objc.Selector, _: Id, _: Id) callconv(.c) void {
    const window = objc.owner_of(MacWindow, delegate) orelse return;
    window.ask_to_quit();
    window.wait_to_quit();
}

/// As when the person says no to an app that asks whether to save.
fn cancel_quit(manager: Id, asked: Suspension) void {
    const answer = send(Id, manager, "replyAppleEventForSuspensionID:", .{asked});
    const cancelled = send(
        Id,
        objc.class("NSAppleEventDescriptor"),
        "descriptorWithInt32:",
        .{user_cancelled},
    );
    send(void, answer, "setParamDescriptor:forKeyword:", .{ cancelled, key_error });
    send(void, manager, "resumeWithSuspensionID:", .{asked});
}

/// Only what every app of a Mac has: a way to quit, with command and Q.
fn add_menu(application: Id, title: [*:0]const u8) void {
    const bar = objc.new("NSMenu");
    defer objc.release(bar);
    const first = objc.new("NSMenuItem");
    defer objc.release(first);
    const menu = objc.new("NSMenu");
    defer objc.release(menu);
    const name = objc.text_of(std.mem.span(title));
    const said = send(Id, objc.string("Quit "), "stringByAppendingString:", .{name});
    _ = send(Id, menu, "addItemWithTitle:action:keyEquivalent:", .{
        said, objc.selector("terminate:"), objc.string("q"),
    });
    send(void, bar, "addItem:", .{first});
    send(void, first, "setSubmenu:", .{menu});
    send(void, application, "setMainMenu:", .{bar});
}

test {
    _ = @import("app_menu.zig");
    _ = @import("preview.zig");
    _ = @import("layouts_test.zig");
    _ = @import("mac_only_test.zig");
    _ = @import("input_method.zig");
    _ = @import("input_method_test.zig");
    _ = @import("popups.zig");
    _ = @import("popups_test.zig");
    _ = @import("script_test.zig");
    _ = @import("surface.zig");
}

/// As the system does at the end of a session, but from this program to itself. Gives the error
/// of the answer, or null while there is none.
fn ask_to_quit(limit_s: f64) isize {
    const kind = objc.class("NSAppleEventDescriptor");
    const target = send(Id, kind, "currentProcessDescriptor", .{});
    const event = send(
        Id,
        kind,
        "appleEventWithEventClass:eventID:targetDescriptor:returnID:transactionID:",
        .{ event_class_core, event_quit, target, @as(c_short, -1), @as(c_int, 0) },
    );
    const wait_for_answer: usize = 3;
    var failure: Id = null;
    const answer = send(Id, event, "sendEventWithOptions:timeout:error:", .{
        wait_for_answer, limit_s, &failure,
    });
    if (failure != null) return send(isize, failure, "code", .{});
    return error_in(answer);
}

test "mac window: the end of the session waits for the app to close, and nobody says no" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, EventQueue.events_min);
    defer queue.deinit(allocator);
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    var window: MacWindow = .{
        .application = application,
        .queue = &queue,
        .input_method = .{ .queue = &queue },
    };
    window.delegate = create_delegate(&window);
    defer window.deinit();
    hear_quit(window.delegate);
    const still_waiting = -1712;
    try std.testing.expectEqual(still_waiting, ask_to_quit(0.2));
    try std.testing.expect(queue.pop().?.event == .quit_requested);
    try std.testing.expectEqual(1, window.quits_count);
    // Nor does whoever asks meanwhile hear that the app closed, which may still stay.
    for (1..quits_max) |_| {
        try std.testing.expectEqual(still_waiting, ask_to_quit(0.05));
        try std.testing.expect(queue.pop().?.event == .quit_requested);
    }
    try std.testing.expectEqual(quits_max, window.quits_count);
    // The first one has waited enough when there is no more room, and the last one waits.
    var answers: Answers = .{};
    answers.listen();
    defer answers.stop();
    const waiting = window.quits_asked;
    try std.testing.expectEqual(still_waiting, ask_to_quit(0.05));
    try std.testing.expectEqualSlices(i32, &.{user_cancelled}, answers.errors[0..answers.count]);
    try std.testing.expectEqualSlices(Suspension, waiting[1..], window.quits_asked[0..3]);
    window.answer_quit();
    try std.testing.expectEqual(0, window.quits_count);
    const closed: [quits_max]i32 = @splat(0);
    try std.testing.expectEqualSlices(i32, &closed, answers.errors[1..answers.count]);
}

test "mac window: whoever asked an app that stays to quit hears that it was cancelled" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, EventQueue.events_min);
    defer queue.deinit(allocator);
    var window: MacWindow = .{
        .application = shared_application(),
        .queue = &queue,
        .input_method = .{ .queue = &queue },
    };
    window.delegate = create_delegate(&window);
    defer window.deinit();
    hear_quit(window.delegate);
    var answers: Answers = .{};
    answers.listen();
    defer answers.stop();
    // Nobody asked: it was the button of the window.
    window.keep_window(.main);
    try std.testing.expectEqual(0, answers.count);
    for (0..2) |_| _ = ask_to_quit(0.05);
    // The end of the app is only the one of its first window.
    window.keep_window(.of(1));
    try std.testing.expectEqual(0, answers.count);
    window.keep_window(.main);
    const cancelled: [2]i32 = @splat(user_cancelled);
    try std.testing.expectEqualSlices(i32, &cancelled, answers.errors[0..answers.count]);
    // The next one waits as the first one did, and hears that the app closed.
    _ = ask_to_quit(0.05);
    try std.testing.expectEqual(2, answers.count);
    window.answer_quit();
    try std.testing.expectEqual(3, answers.count);
    try std.testing.expectEqual(0, answers.errors[2]);
}

/// What each one hears, looked at when it goes out: nobody may read it later.
const Answers = struct {
    errors: [2 * quits_max]i32 = undefined,
    count: u32 = 0,
    before: ?*const anyopaque = null,

    var here: *Answers = undefined;

    fn listen(answers: *Answers) void {
        here = answers;
        answers.before = method_setImplementation(method(), @ptrCast(&resume_and_note));
    }

    fn stop(answers: *Answers) void {
        _ = method_setImplementation(method(), answers.before.?);
    }

    fn method() ?*anyopaque {
        return class_getInstanceMethod(
            objc.class("NSAppleEventManager"),
            objc.selector("resumeWithSuspensionID:"),
        );
    }

    fn resume_and_note(manager: Id, name: objc.Selector, asked: Suspension) callconv(.c) void {
        const answer = send(Id, manager, "replyAppleEventForSuspensionID:", .{asked});
        here.errors[here.count] = error_in(answer);
        here.count += 1;
        const Resume = *const fn (Id, objc.Selector, Suspension) callconv(.c) void;
        @as(Resume, @ptrCast(@alignCast(here.before.?)))(manager, name, asked);
    }
};

extern fn class_getInstanceMethod(objc.Class, objc.Selector) callconv(.c) ?*anyopaque;
extern fn method_setImplementation(?*anyopaque, *const anyopaque) callconv(.c) ?*const anyopaque;

fn error_in(answer: Id) i32 {
    const said = send(Id, answer, "paramDescriptorForKeyword:", .{key_error});
    return send(i32, said, "int32Value", .{});
}
