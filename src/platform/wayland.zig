//! A window in a Wayland compositor. Its callbacks only note what happened: the state changes
//! when the app takes the event from the queue.

const std = @import("std");
const wayland = @import("wayland");
const stdx = @import("stdx");
const Clipboard = @import("clipboard.zig").Clipboard;
const ClipboardMemory = @import("clipboard.zig").ClipboardMemory;
const Event = @import("event.zig").Event;
const EventQueue = @import("event.zig").EventQueue;
const Geometry = @import("event.zig").Geometry;
const PollList = @import("poll_list.zig").PollList;
const Seat = @import("seat.zig").Seat;
const Size = @import("event.zig").Size;
const WaylandClipboard = @import("wayland_clipboard.zig").WaylandClipboard;
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const xdg = wayland.client.xdg;
const zwp = wayland.client.zwp;
const assert = stdx.assert;

const scale_unit = 120;
/// The first answers of the compositor. More than this means that it will never answer.
const start_rounds_max = 64;

pub const WaylandWindow = struct {
    display: *wl.Display,
    registry: ?*wl.Registry = null,
    compositor: ?*wl.Compositor = null,
    wm_base: ?*xdg.WmBase = null,
    viewporter: ?*wp.Viewporter = null,
    scale_manager: ?*wp.FractionalScaleManagerV1 = null,
    shapes: ?*wp.CursorShapeManagerV1 = null,
    copying: WaylandClipboard.Managers = .{ .copied = null, .selected = null },
    /// Only until `person` takes it.
    seat: ?*wl.Seat = null,
    /// Null without a seat, and then nobody clicks or writes.
    person: ?Seat = null,
    /// Null without a person, or when the app did not reserve its memory.
    clipboard: ?WaylandClipboard = null,
    surface: ?*wl.Surface = null,
    viewport: ?*wp.Viewport = null,
    scale: ?*wp.FractionalScaleV1 = null,
    xdg_surface: ?*xdg.Surface = null,
    toplevel: ?*xdg.Toplevel = null,
    frame: ?*wl.Callback = null,

    /// In units of the app.
    size: Size,
    scale_120: u32 = scale_unit,
    /// A configuration that the next commit has to acknowledge.
    serial: ?u32 = null,
    queue: *EventQueue,
    /// Set by a callback, which cannot return an error.
    out_of_memory: bool = false,

    pub const Options = struct {
        title: [*:0]const u8,
        app_id: [*:0]const u8,
        /// The compositor may choose another.
        size: Size,
        /// To copy and paste. It must outlive the window.
        clipboard: ?*ClipboardMemory = null,
    };

    pub const Surface = struct { display: *anyopaque, surface: *anyopaque };

    /// In place, because Wayland keeps a pointer to the window. `queue` must outlive it.
    pub fn init(window: *WaylandWindow, queue: *EventQueue, options: Options) !void {
        assert(options.size.width > 0);
        assert(options.size.width <= Geometry.side_max);
        assert(options.size.height > 0);
        assert(options.size.height <= Geometry.side_max);
        const display = try wl.Display.connect(null);
        window.* = .{ .display = display, .size = options.size, .queue = queue };
        errdefer window.deinit();
        window.registry = try display.getRegistry();
        window.registry.?.setListener(*WaylandWindow, on_registry, window);
        if (display.roundtrip() != .SUCCESS) return error.ConnectionLost;
        try window.check_memory();
        try window.init_surface(options);
        window.surface.?.commit();
        for (0..start_rounds_max) |_| {
            if (window.serial != null) return;
            if (display.roundtrip() != .SUCCESS) return error.ConnectionLost;
            try window.check_memory();
        }
        return error.CompositorDoesNotAnswer;
    }

    fn init_surface(window: *WaylandWindow, options: Options) !void {
        const compositor = window.compositor orelse return error.CompositorMissing;
        const wm_base = window.wm_base orelse return error.XdgShellMissing;
        wm_base.setListener(*WaylandWindow, on_wm_base, window);
        const surface = try compositor.createSurface();
        window.surface = surface;
        // Both or none: a scale is useless without a way to say the real size.
        if (window.viewporter) |viewporter| {
            if (window.scale_manager) |manager| {
                window.viewport = try viewporter.getViewport(surface);
                window.scale = try manager.getFractionalScale(surface);
                window.scale.?.setListener(*WaylandWindow, on_scale, window);
            }
        }
        window.xdg_surface = try wm_base.getXdgSurface(surface);
        window.xdg_surface.?.setListener(*WaylandWindow, on_xdg_surface, window);
        window.toplevel = try window.xdg_surface.?.getToplevel();
        window.toplevel.?.setListener(*WaylandWindow, on_toplevel, window);
        window.toplevel.?.setTitle(options.title);
        window.toplevel.?.setAppId(options.app_id);
        try window.init_person(options.clipboard);
    }

    fn init_person(window: *WaylandWindow, memory: ?*ClipboardMemory) !void {
        const seat = window.seat orelse return;
        window.seat = null;
        window.person = @as(Seat, undefined);
        const person = &window.person.?;
        person.init(window.queue, seat, window.shapes);
        const reserved = memory orelse return;
        window.clipboard = @as(WaylandClipboard, undefined);
        try window.clipboard.?.init(.{
            .queue = window.queue,
            .seat = person,
            .memory = reserved,
            .managers = window.copying,
        });
    }

    /// To copy and paste. The window must not move afterwards.
    pub fn clipboard_access(window: *WaylandWindow) Clipboard {
        return if (window.clipboard) |*clipboard| clipboard.access() else .none(window.queue);
    }

    /// Also cleans up an `init` that stopped half way. The inside goes before the outside.
    pub fn deinit(window: *WaylandWindow) void {
        if (window.frame) |frame| frame.destroy();
        if (window.clipboard) |*clipboard| clipboard.deinit();
        if (window.person) |*person| person.deinit();
        if (window.seat) |seat| seat.release();
        if (window.copying.copied) |manager| manager.destroy();
        if (window.copying.selected) |manager| manager.destroy();
        if (window.shapes) |shapes| shapes.destroy();
        if (window.toplevel) |toplevel| toplevel.destroy();
        if (window.xdg_surface) |xdg_surface| xdg_surface.destroy();
        if (window.scale) |scale| scale.destroy();
        if (window.viewport) |viewport| viewport.destroy();
        if (window.surface) |surface| surface.destroy();
        if (window.scale_manager) |manager| manager.destroy();
        if (window.viewporter) |viewporter| viewporter.destroy();
        if (window.wm_base) |wm_base| wm_base.destroy();
        if (window.compositor) |compositor| compositor.destroy();
        if (window.registry) |registry| registry.destroy();
        window.display.disconnect();
        window.* = undefined;
    }

    pub fn handles(window: *const WaylandWindow) Surface {
        return .{ .display = window.display, .surface = window.surface.? };
    }

    pub fn geometry(window: *const WaylandWindow) Geometry {
        const asked: Geometry = .{
            .size = .{
                .width = scaled(window.size.width, window.scale_120),
                .height = scaled(window.size.height, window.scale_120),
            },
            .scale_120 = window.scale_120,
        };
        return asked.bounded().?;
    }

    /// Callbacks cannot return an error, so whoever called them asks afterwards.
    fn check_memory(window: *const WaylandWindow) !void {
        if (window.out_of_memory) return error.OutOfMemory;
        const person = &(window.person orelse return);
        if (person.is_out_of_memory()) return error.OutOfMemory;
    }

    /// Returns once something arrives, or after the timeout. Null waits for as long as it takes.
    pub fn wait(window: *WaylandWindow, timeout_ms: ?u31) !void {
        const display = window.display;
        // Ends because each turn empties what is already here.
        while (!display.prepareRead()) {
            if (display.dispatchPending() != .SUCCESS) return error.ConnectionLost;
            try window.check_memory();
            if (window.queue.count > 0) return;
        }
        // What does not fit now leaves with the next call.
        _ = display.flush();
        var list: PollList = .{};
        const place = list.add(display.getFd(), .read);
        window.prepare_wait(&list);
        list.wait(timeout_ms);
        if (list.is_ready(place)) {
            if (display.readEvents() != .SUCCESS) return error.ConnectionLost;
        } else {
            // Nothing came in time, or a signal interrupted. Either way the caller goes on.
            display.cancelRead();
        }
        if (window.clipboard) |*clipboard| clipboard.after_wait(&list);
        if (display.dispatchPending() != .SUCCESS) return error.ConnectionLost;
        try window.check_memory();
        if (window.person) |*person| person.keyboard.after_wait();
    }

    /// Whoever waits for something else than the compositor says so here.
    fn prepare_wait(window: *WaylandWindow, list: *PollList) void {
        if (window.person) |*person| person.keyboard.prepare_wait(list);
        if (window.clipboard) |*clipboard| clipboard.prepare_wait(list);
    }

    /// What has to reach the screen together with the next frame. Presenting it commits.
    ///
    /// It tells the newest size, which the app may not have taken from the queue yet. Then the
    /// compositor stretches that one frame, and the next one is right.
    pub fn prepare_commit(window: *WaylandWindow) !void {
        assert(window.frame == null);
        window.frame = try window.surface.?.frame();
        window.frame.?.setListener(*WaylandWindow, on_frame, window);
        if (window.serial) |serial| {
            window.xdg_surface.?.ackConfigure(serial);
            window.serial = null;
        }
        if (window.viewport) |viewport| {
            viewport.setDestination(@intCast(window.size.width), @intCast(window.size.height));
        }
    }

    /// For when the frame was lost after `prepare_commit`. Otherwise its answer would never come.
    pub fn commit(window: *WaylandWindow) void {
        window.surface.?.commit();
    }

    fn push(window: *WaylandWindow, event: Event) void {
        window.queue.push(now_ns(), event);
    }

    fn on_registry(registry: *wl.Registry, event: wl.Registry.Event, window: *WaylandWindow) void {
        const global = switch (event) {
            .global => |global| global,
            .global_remove => return,
        };
        window.bind_global(registry, global, wl.Compositor, 4, &window.compositor);
        window.bind_global(registry, global, wl.Seat, 5, &window.seat);
        window.bind_global(registry, global, xdg.WmBase, 1, &window.wm_base);
        window.bind_global(registry, global, wp.Viewporter, 1, &window.viewporter);
        window.bind_global(registry, global, wp.FractionalScaleManagerV1, 1, &window.scale_manager);
        window.bind_global(registry, global, wp.CursorShapeManagerV1, 1, &window.shapes);
        const copying = &window.copying;
        window.bind_global(registry, global, wl.DataDeviceManager, 3, &copying.copied);
        const Selected = zwp.PrimarySelectionDeviceManagerV1;
        window.bind_global(registry, global, Selected, 1, &copying.selected);
    }

    fn bind_global(
        window: *WaylandWindow,
        registry: *wl.Registry,
        global: anytype,
        comptime Global: type,
        version: u32,
        target: *?*Global,
    ) void {
        if (target.* != null) return;
        if (global.version < version) return;
        if (std.mem.orderZ(u8, global.interface, Global.interface.name) != .eq) return;
        target.* = registry.bind(global.name, Global, version) catch {
            window.out_of_memory = true;
            return;
        };
    }

    fn on_wm_base(wm_base: *xdg.WmBase, event: xdg.WmBase.Event, _: *WaylandWindow) void {
        switch (event) {
            .ping => |ping| wm_base.pong(ping.serial),
        }
    }

    fn on_scale(
        _: *wp.FractionalScaleV1,
        event: wp.FractionalScaleV1.Event,
        window: *WaylandWindow,
    ) void {
        switch (event) {
            .preferred_scale => |preferred| {
                // The last good one stays.
                if (preferred.scale == 0) return;
                window.scale_120 = preferred.scale;
                window.push(.{ .geometry = window.geometry() });
            },
        }
    }

    fn on_xdg_surface(_: *xdg.Surface, event: xdg.Surface.Event, window: *WaylandWindow) void {
        switch (event) {
            .configure => |configure| window.serial = configure.serial,
        }
        window.push(.{ .geometry = window.geometry() });
    }

    /// Takes effect with the `configure` of the surface, which always follows.
    fn on_toplevel(_: *xdg.Toplevel, event: xdg.Toplevel.Event, window: *WaylandWindow) void {
        switch (event) {
            .configure => |configure| {
                // Zero means that the app chooses.
                if (configure.width > 0) window.size.width = @intCast(configure.width);
                if (configure.height > 0) window.size.height = @intCast(configure.height);
            },
            .close => window.push(.close_requested),
        }
    }

    fn on_frame(callback: *wl.Callback, event: wl.Callback.Event, window: *WaylandWindow) void {
        switch (event) {
            .done => {},
        }
        assert(window.frame == callback);
        callback.destroy();
        window.frame = null;
        window.push(.frame_taken);
    }
};

/// The compositor chooses both numbers, so their product may not fit in 32 bits.
fn scaled(length: u32, scale_120: u32) u32 {
    const exact = (@as(u64, length) * scale_120 + scale_unit / 2) / scale_unit;
    return @intCast(std.math.clamp(exact, 1, Geometry.side_max));
}

/// Monotonic, with no relation to the time of day.
pub fn now_ns() u64 {
    var time: std.c.timespec = undefined;
    const result = std.c.clock_gettime(.MONOTONIC, &time);
    assert(result == 0);
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

test "wayland: lengths are rounded as the protocol says and never reach zero" {
    try std.testing.expectEqual(100, scaled(100, 120));
    try std.testing.expectEqual(150, scaled(100, 180));
    try std.testing.expectEqual(126, scaled(101, 150));
    try std.testing.expectEqual(1, scaled(1, 1));
    const most = std.math.maxInt(u32);
    try std.testing.expectEqual(Geometry.side_max, scaled(most, most));
}
