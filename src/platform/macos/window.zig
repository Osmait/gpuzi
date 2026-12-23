//! The app on a Mac: what AppKit says to all of it, how it waits, and its windows. What happened is
//! only noted in the queue, as with Wayland.
//!
//! AppKit has one thread for its windows, and it is the one that calls everything here.

const std = @import("std");
const stdx = @import("stdx");
const Clipboard = @import("../clipboard.zig").Clipboard;
const ClipboardMemory = @import("../clipboard.zig").ClipboardMemory;
const EventQueue = @import("../event.zig").EventQueue;
const Geometry = @import("../event.zig").Geometry;
const Id = objc.Id;
const InputMethod = @import("input_method.zig").InputMethod;
const Layer = @import("../layer.zig").Layer;
const MacClipboard = @import("clipboard.zig").MacClipboard;
const Patience = @import("../sources.zig").Patience;
const PollList = @import("../poll_list.zig").PollList;
const Size = @import("../event.zig").Size;
const Surface = @import("surface.zig").Surface;
const Watcher = @import("run_loop.zig").Watcher;
const Writing = @import("../writing.zig").Writing;
const cursor_of = @import("surface.zig").cursor_of;
const now_ns = @import("../wayland.zig").now_ns;
const windows_max = @import("../event.zig").windows_max;
const objc = stdx.objc;
const send = objc.send;
const assert = stdx.assert;

/// More than arrive between two frames. What is left comes in the next wait.
const events_per_wait_max = 256;
/// A real app, with its icon in the Dock and its menu.
const policy_regular: isize = 0;
const any_event = std.math.maxInt(usize);
/// The type of an event that only ends the wait.
const type_of_wake: usize = 15;
const type_key_up: usize = 11;
const command_held: usize = 1 << 20;
const terminate_cancel: usize = 0;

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
    input_method: InputMethod,
    /// The shape over what is under the pointer now.
    shape: stdx.PointerShape = .default,
    busy: ?Busy = null,
    /// Inside of `wait`, so what arrives has to end it.
    is_waiting: bool = false,
    is_woken: bool = false,
    /// AppKit handles an event, which may take as long as the person holds the button.
    is_sending: bool = false,
    is_turning: bool = false,
    /// Of a turn inside of a callback, which cannot return an error.
    failure: ?anyerror = null,

    pub const Options = struct {
        title: [*:0]const u8,
        /// Of the desktop files of Linux. On a Mac it is written in the bundle of the app.
        app_id: [*:0]const u8,
        size: Size,
        clipboard: ?*ClipboardMemory = null,
        /// There is none on a Mac.
        layer: ?Layer = null,
        /// The one of the app is not done yet, so the system always draws it, and says so.
        title_bar: stdx.TitleBarBy = .desktop,
        size_min: Size = .{ .width = 0, .height = 0 },
    };

    pub const WindowOptions = struct {
        title: [*:0]const u8,
        app_id: [*:0]const u8,
        size: Size,
        dialog: bool = false,
        title_bar: stdx.TitleBarBy = .desktop,
        size_min: Size = .{ .width = 0, .height = 0 },
    };

    pub const Handles = struct { display: *anyopaque, surface: *anyopaque };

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
        };
        repeat_held_keys();
        if (options.clipboard) |memory| {
            window.clipboard = .{ .queue = queue, .memory = memory };
        }
        errdefer window.deinit();
        _ = send(objc.Bool, application, "setActivationPolicy:", .{policy_regular});
        window.delegate = create_delegate(window);
        send(void, application, "setDelegate:", .{window.delegate});
        add_menu(application, options.title);
        try window.watcher.init(window, wake_from_watcher);
        window.has_watcher = true;
        send(void, application, "finishLaunching", .{});
        try window.open(0, .{
            .title = options.title,
            .app_id = options.app_id,
            .size = options.size,
            .size_min = options.size_min,
        });
    }

    pub fn open(window: *MacWindow, which: u8, options: WindowOptions) !void {
        assert(window.surfaces[which] == null);
        const pool: objc.Pool = .start();
        defer pool.end();
        window.surfaces[which] = @as(Surface, undefined);
        errdefer window.surfaces[which] = null;
        try window.surfaces[which].?.init(window, which, options);
    }

    pub fn close_window(window: *MacWindow, which: u8) void {
        assert(which > 0);
        if (window.surfaces[which]) |*surface| surface.deinit();
        window.surfaces[which] = null;
    }

    /// Also cleans up an `init` that stopped half way.
    pub fn deinit(window: *MacWindow) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        for (&window.surfaces) |*slot| if (slot.*) |*surface| surface.deinit();
        if (window.has_watcher) window.watcher.deinit();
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

    pub fn handles(window: *const MacWindow) Handles {
        return window.handles_of(0);
    }

    pub fn handles_of(window: *const MacWindow, which: u8) Handles {
        const layer = window.surfaces[which].?.layer;
        return .{ .display = @ptrCast(window.application.?), .surface = @ptrCast(layer.?) };
    }

    pub fn geometry(window: *const MacWindow) Geometry {
        return window.geometry_of(0);
    }

    pub fn geometry_of(window: *const MacWindow, which: u8) Geometry {
        return window.surfaces[which].?.geometry();
    }

    pub fn crops(_: *const MacWindow, _: u8) bool {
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
        var list: PollList = .{};
        const asked = patience.prepare_wait(&list, window.queue);
        const limit_ms = if (window.queue.count > 0) 0 else list.timeout(now_ns(), asked);
        window.watcher.prepare(&list);
        window.is_waiting = true;
        window.take_events(limit_ms);
        window.is_waiting = false;
        if (window.failure) |failure| {
            window.failure = null;
            return failure;
        }
        // Only to ask who is ready.
        list.wait(0);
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
            ) orelse return;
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
        const flags = send(usize, event, "modifierFlags", .{});
        if (kind == type_key_up and flags & command_held != 0) {
            // AppKit tells nobody that a key went up while command is held, and it would be held
            // for ever.
            const focused = send(Id, window.application, "keyWindow", .{});
            return send(void, focused, "sendEvent:", .{event});
        }
        send(void, window.application, "sendEvent:", .{event});
    }

    fn wake_from_watcher(context: *anyopaque) void {
        const window: *MacWindow = @ptrCast(@alignCast(context));
        window.wake();
    }

    /// Ends the wait, which otherwise only ends with an event of AppKit.
    pub fn wake(window: *MacWindow) void {
        if (!window.is_waiting or window.is_woken) return;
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
        send(void, window.application, "postEvent:atStart:", .{ event, objc.bool_of(true) });
        window.is_woken = true;
    }

    /// Something that the next frame shows is here. When AppKit does not return, the turn of the
    /// app happens here instead of after the wait.
    pub fn arrived(window: *MacWindow) void {
        window.wake();
        if (!window.is_waiting or !window.is_sending) return;
        if (window.is_turning or window.failure != null) return;
        const busy = window.busy orelse return;
        window.is_turning = true;
        defer window.is_turning = false;
        busy.turn(busy.context) catch |failure| {
            window.failure = failure;
        };
    }

    pub fn prepare_commit(window: *MacWindow, which: u8, _: Size) !void {
        window.surfaces[which].?.expect_frame();
    }

    /// The frame was lost. The screen says when it wants another one all the same.
    pub fn commit(_: *MacWindow, _: u8) void {}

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

    /// The word is of Wayland. A Mac asks for none.
    pub fn raise(window: *MacWindow, which: u8, _: [:0]const u8) void {
        const surface = if (window.surfaces[which]) |*some| some else return;
        surface.show();
        send(void, window.application, "activate", .{});
    }

    pub fn control(window: *MacWindow, which: u8, command: stdx.WindowCommand) void {
        const surface = if (window.surfaces[which]) |*some| some else return;
        const pool: objc.Pool = .start();
        defer pool.end();
        surface.control(command);
    }

    /// Dialogs of other programs are not put over a window by its name on a Mac.
    pub fn name_of(_: *const MacWindow, _: u8) []const u8 {
        return "";
    }
};

fn create_delegate(window: *MacWindow) Id {
    const class = objc.define("GpuziDelegate", "NSObject", &.{.{
        .name = "applicationShouldTerminate:",
        .types = "Q@:@",
        .function = @ptrCast(&should_terminate),
    }});
    const delegate = send(Id, send(Id, class, "alloc", .{}), "init", .{});
    objc.set_owner(delegate, window);
    return delegate;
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

/// AppKit would end the program right here. The app closes as when its first window is closed.
fn should_terminate(delegate: Id, _: objc.Selector, _: Id) callconv(.c) usize {
    if (objc.owner_of(MacWindow, delegate)) |window| {
        window.queue.push(now_ns(), .close_requested);
        window.wake();
    }
    return terminate_cancel;
}

/// Only what every app of a Mac has: a way to quit, with command and Q.
fn add_menu(application: Id, title: [*:0]const u8) void {
    const bar = objc.new("NSMenu");
    defer objc.release(bar);
    const first = objc.new("NSMenuItem");
    defer objc.release(first);
    const menu = objc.new("NSMenu");
    defer objc.release(menu);
    const said = send(Id, objc.string("Quit "), "stringByAppendingString:", .{objc.string(title)});
    _ = send(Id, menu, "addItemWithTitle:action:keyEquivalent:", .{
        said, objc.selector("terminate:"), objc.string("q"),
    });
    send(void, bar, "addItem:", .{first});
    send(void, first, "setSubmenu:", .{menu});
    send(void, application, "setMainMenu:", .{bar});
}

test {
    _ = @import("input_method.zig");
    _ = @import("input_method_test.zig");
    _ = @import("surface.zig");
}
