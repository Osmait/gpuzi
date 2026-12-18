//! One xdg-shell window. Callbacks only record what happened; `main` reacts at its own pace.

const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const xdg = wayland.client.xdg;
const wp = wayland.client.wp;
const assert = std.debug.assert;

pub const Size = struct { width: u32, height: u32 };
const size_initial: Size = .{ .width = 900, .height = 600 };
const intervals_max = 1 << 16;

pub const WaylandWindow = struct {
    display: *wl.Display,
    compositor: ?*wl.Compositor = null,
    wm_base: ?*xdg.WmBase = null,
    viewporter: ?*wp.Viewporter = null,
    presentation: ?*wp.Presentation = null,
    scale_manager: ?*wp.FractionalScaleManagerV1 = null,
    surface: *wl.Surface = undefined,
    xdg_surface: *xdg.Surface = undefined,
    toplevel: *xdg.Toplevel = undefined,
    viewport: ?*wp.Viewport = null,

    /// What the compositor asked for; applied when the next frame is drawn.
    pending: Size = size_initial,
    ack_serial: ?u32 = null,
    scale_120: u32 = 120,
    closed: bool = false,
    /// The compositor wants another frame. False from a present until its frame callback.
    frame_ready: bool = true,
    submitted_count: u32 = 0,
    backlog_max: u32 = 0,

    configure_count: u32 = 0,
    presented_count: u32 = 0,
    discarded_count: u32 = 0,
    presented_last_ns: u64 = 0,
    refresh_ns: u32 = 0,
    intervals: [intervals_max]u32 = undefined,
    interval_count: u32 = 0,

    pub fn init(window: *WaylandWindow) !void {
        window.* = .{ .display = try wl.Display.connect(null) };
        const registry = try window.display.getRegistry();
        registry.setListener(*WaylandWindow, on_registry, window);
        if (window.display.roundtrip() != .SUCCESS) return error.RoundtripFailed;
        const compositor = window.compositor orelse return error.MissingCompositor;
        const wm_base = window.wm_base orelse return error.MissingXdgShell;
        wm_base.setListener(*WaylandWindow, on_wm_base, window);

        window.surface = try compositor.createSurface();
        if (window.viewporter) |viewporter| {
            window.viewport = try viewporter.getViewport(window.surface);
        }
        if (window.scale_manager) |manager| {
            const scale = try manager.getFractionalScale(window.surface);
            scale.setListener(*WaylandWindow, on_scale, window);
        }
        window.xdg_surface = try wm_base.getXdgSurface(window.surface);
        window.xdg_surface.setListener(*WaylandWindow, on_xdg_surface, window);
        window.toplevel = try window.xdg_surface.getToplevel();
        window.toplevel.setListener(*WaylandWindow, on_toplevel, window);
        window.toplevel.setTitle("trazo s1");
        window.toplevel.setAppId("dev.trazo.s1");
        // Equal limits make tiling compositors float the window; lifted after the first frame.
        window.toplevel.setMinSize(size_initial.width, size_initial.height);
        window.toplevel.setMaxSize(size_initial.width, size_initial.height);
        window.surface.commit();
        while (window.ack_serial == null) {
            if (window.display.dispatch() != .SUCCESS) return error.DispatchFailed;
        }
    }

    pub fn allow_resize(window: *WaylandWindow) void {
        window.toplevel.setMinSize(0, 0);
        window.toplevel.setMaxSize(0, 0);
    }

    /// Returns after the first batch of events or the timeout. Zero never blocks.
    pub fn poll(window: *WaylandWindow, timeout_ms: i32) !void {
        while (!window.display.prepareRead()) {
            if (window.display.dispatchPending() != .SUCCESS) return error.DispatchFailed;
        }
        _ = window.display.flush();
        var descriptors = [_]std.c.pollfd{.{
            .fd = window.display.getFd(),
            .events = std.c.POLL.IN,
            .revents = 0,
        }};
        if (std.c.poll(&descriptors, 1, timeout_ms) > 0) {
            if (window.display.readEvents() != .SUCCESS) return error.ReadFailed;
        } else {
            window.display.cancelRead();
        }
        if (window.display.dispatchPending() != .SUCCESS) return error.DispatchFailed;
    }

    pub fn buffer_size(window: *const WaylandWindow) Size {
        assert(window.scale_120 > 0);
        return .{
            .width = (window.pending.width * window.scale_120 + 60) / 120,
            .height = (window.pending.height * window.scale_120 + 60) / 120,
        };
    }

    /// State that must land in the same commit as the next present.
    pub fn before_present(window: *WaylandWindow) !void {
        if (window.ack_serial) |serial| {
            window.xdg_surface.ackConfigure(serial);
            window.ack_serial = null;
        }
        if (window.viewport) |viewport| {
            viewport.setDestination(
                @intCast(window.pending.width),
                @intCast(window.pending.height),
            );
        }
        const callback = try window.surface.frame();
        callback.setListener(*WaylandWindow, on_frame, window);
        window.frame_ready = false;
        window.submitted_count += 1;
        const settled = window.presented_count + window.discarded_count;
        assert(settled < window.submitted_count);
        window.backlog_max = @max(window.backlog_max, window.submitted_count - settled);
        if (window.presentation) |presentation| {
            const feedback = try presentation.feedback(window.surface);
            feedback.setListener(*WaylandWindow, on_feedback, window);
        }
    }

    fn on_registry(registry: *wl.Registry, event: wl.Registry.Event, window: *WaylandWindow) void {
        const global = switch (event) {
            .global => |global| global,
            .global_remove => return,
        };
        bind(registry, global, wl.Compositor, 4, &window.compositor);
        bind(registry, global, xdg.WmBase, 1, &window.wm_base);
        bind(registry, global, wp.Viewporter, 1, &window.viewporter);
        bind(registry, global, wp.Presentation, 1, &window.presentation);
        bind(registry, global, wp.FractionalScaleManagerV1, 1, &window.scale_manager);
    }

    fn bind(
        registry: *wl.Registry,
        global: anytype,
        comptime T: type,
        version: u32,
        target: *?*T,
    ) void {
        if (std.mem.orderZ(u8, global.interface, T.interface.name) != .eq) return;
        target.* = registry.bind(global.name, T, version) catch null;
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
            .preferred_scale => |preferred| window.scale_120 = preferred.scale,
        }
    }

    fn on_xdg_surface(_: *xdg.Surface, event: xdg.Surface.Event, window: *WaylandWindow) void {
        switch (event) {
            .configure => |configure| window.ack_serial = configure.serial,
        }
        window.configure_count += 1;
    }

    fn on_toplevel(_: *xdg.Toplevel, event: xdg.Toplevel.Event, window: *WaylandWindow) void {
        switch (event) {
            .configure => |configure| {
                // Zero means the client chooses.
                if (configure.width > 0) window.pending.width = @intCast(configure.width);
                if (configure.height > 0) window.pending.height = @intCast(configure.height);
            },
            .close => window.closed = true,
        }
    }

    fn on_frame(callback: *wl.Callback, event: wl.Callback.Event, window: *WaylandWindow) void {
        switch (event) {
            .done => window.frame_ready = true,
        }
        callback.destroy();
    }

    fn on_feedback(
        _: *wp.PresentationFeedback,
        event: wp.PresentationFeedback.Event,
        window: *WaylandWindow,
    ) void {
        switch (event) {
            .sync_output => {},
            .discarded => window.discarded_count += 1,
            .presented => |presented| {
                const seconds = (@as(u64, presented.tv_sec_hi) << 32) | presented.tv_sec_lo;
                const time_ns = seconds * std.time.ns_per_s + presented.tv_nsec;
                if (window.presented_count > 0 and window.interval_count < intervals_max) {
                    const interval = time_ns -| window.presented_last_ns;
                    window.intervals[window.interval_count] = @intCast(@min(interval, 1 << 31));
                    window.interval_count += 1;
                }
                window.presented_last_ns = time_ns;
                window.refresh_ns = presented.refresh;
                window.presented_count += 1;
            },
        }
    }
};
