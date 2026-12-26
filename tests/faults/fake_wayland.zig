//! A compositor that lives in this process. It defines the functions of libwayland-client, and the
//! linker prefers them to the real ones.
//!
//! It answers like a compositor: configures the window, takes each frame, changes the size and the
//! scale, and finally asks to close. A still app is asked to close after a while.
//!
//! Somebody may also write, copy and paste in it. That part is in `fake_typist.zig`. Where its
//! popups go is in `fake_popups.zig`.
//!
//! Its mouse enters, presses and releases, turns the wheel, and is unplugged and plugged again.
//!
//! A surface may also be a layer. Then its size arrives in another way, and a screen can be asked
//! for by its name.
//!
//! It can also be hostile: then it sends sizes and scales that make no sense, again and again.

const std = @import("std");
const fake_driver = @import("fake_driver.zig");
const blame = @import("calls.zig").blame;
const fails = @import("calls.zig").fails;
const fake_popups = @import("fake_popups.zig");
const typist = @import("fake_typist.zig");

const proxies_max = 256;
const commits_before_resize = 2;
const commits_before_scale = 4;
const rounds_before_close = 72;
/// The only screen that has a name of its own.
pub const output_name = "FAKE-1";
/// Enough to finish before the app is asked to close.
const mouse_turns_per_round = 2;
/// Bits of a signed number: zero, one, the largest, the smallest and minus one.
const hostile_sizes = [_]u32{ 0, 1, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff };
const hostile_scales = [_]u32{ 0, 0xffff_ffff, 1, 120 };

const Interface = extern struct { name: [*:0]const u8, version: c_int };
pub const Argument = extern union { number: u32, pointer: ?*const anyopaque };
const Dispatcher = fn (
    implementation: ?*const anyopaque,
    proxy: *Proxy,
    opcode: u32,
    message: ?*const anyopaque,
    arguments: [*]Argument,
) callconv(.c) c_int;

pub const Proxy = struct {
    name: []const u8 = "",
    alive: bool = false,
    dispatcher: ?*const Dispatcher = null,
    implementation: ?*const anyopaque = null,
    data: ?*anyopaque = null,
    /// The `wl_surface` of one that gives it a role, and of a viewport.
    surface: ?*Proxy = null,
    /// Of a popup: what it is of.
    parent: ?*Proxy = null,
    /// Of a surface: whether it ever was the one of a popup, and whether the pointer can be in it.
    is_of_popup: bool = false,
    takes_input: bool = true,
    /// The same after its next commit.
    next_takes_input: bool = true,
    /// Of the surface of a popup: its last image, the part of it to show, and as how much.
    image: ?[2]u32 = null,
    part: ?[2]u32 = null,
    destination: ?[2]u32 = null,
    /// Of a region: nothing was added to it.
    is_empty: bool = true,
    /// Of an icon: the memory of its pixels.
    holds: ?*Proxy = null,
    /// Of a window: it was told its size, so it may have an image.
    is_configured: bool = false,
};

pub const Compositor = struct {
    proxies: [proxies_max]Proxy = @splat(.{}),
    /// The first one is the display.
    used: u32 = 0,
    descriptor: std.c.fd_t = -1,
    announced: bool = false,
    configures: bool = false,
    commit_count: u32 = 0,
    width: u32 = 0,
    /// What it is after some frames.
    width_later: u32 = 300,
    /// Since the last commit.
    rounds: u32 = 0,
    /// How many of the turns of the mouse have passed.
    mouse_turn: u32 = 0,
    hostile: bool = false,
    commits_before_close: u32 = 6,
    /// An old or different compositor does not have every protocol.
    lacks: []const u8 = "",
    /// The screen goes away before the first size.
    closes_at_once: bool = false,
    /// What the app asked for its layer: the four numbers of the requests that matter.
    layer: LayerAsked = .{},
    /// Its size or its edges are not committed yet.
    layer_is_new: bool = false,
    /// The smallest and the largest size that the window asked for, and what they were at the first
    /// commit since a test took that away.
    least: [2]u32 = .{ 0, 0 },
    most: [2]u32 = .{ 0, 0 },
    seen_limits: ?[2][2]u32 = null,
    /// Width and height of the last image that was shown, and of the part of it to show.
    image: ?[2]u32 = null,
    part: ?[2]u32 = null,
    /// How many frames showed only a part of their image.
    part_count: u32 = 0,
    /// The numbers of the last question whether the app is alive, and of its last answer.
    ping: u32 = 0,
    pong: u32 = 0,
    /// What the app showed as proof the last time that it asked to move or to resize its window.
    grab_serial: ?u32 = null,
    icon: IconAsked = .{},
    /// What the last window said of itself.
    title: [16]u8 = @splat(0),
    has_parent: bool = false,
    is_maximized: bool = false,
    /// How many times a window said that it shows nothing.
    emptied_count: u32 = 0,
    /// Null while the window never said it.
    is_blurred: ?bool = null,
    /// The last time that the window asked for the whole screen, and whether it said which one.
    whole_screen: enum { never, any, chosen } = .never,
    /// Of every object. Since 3 what is dragged is agreed on, and a popup may move.
    version: u32 = 3,
    /// The one of the shell that is offered, and the one that the app chose.
    shell_offered: u32 = 9,
    shell_chosen: u32 = 0,
    /// An answer to a configuration counts from the next commit.
    is_answer_waiting: bool = false,
    /// A second screen is there, which may be unplugged.
    has_second_screen: bool = false,
    /// The socket takes nothing more for now.
    is_full: bool = false,

    pub fn alive_count() u32 {
        var count: u32 = 0;
        for (compositor.proxies) |proxy| count += @intFromBool(proxy.alive);
        return count;
    }
};

/// What the window has now, and the icon that is being made.
pub const IconAsked = struct {
    given: enum { nothing, of_the_app, name, pixels } = .nothing,
    next: enum { nothing, name, pixels } = .nothing,
    /// Of the last buffer: its side, its row in bytes and its kind.
    buffer: [3]u32 = .{ 0, 0, 0 },
    first_pixel: u32 = 0,
    name: [16]u8 = @splat(0),
};

/// A real compositor ends the connection when the buffer goes before the icon, or when an icon
/// changes after it was given.
fn hear_icon(proxy: *Proxy, opcode: u32, arguments: ?[*]Argument) void {
    const asked = &compositor.icon;
    if (std.mem.eql(u8, proxy.name, "wl_shm") and opcode == 0) {
        const file: std.c.fd_t = @bitCast(arguments.?[1].number);
        var pixel: [4]u8 = undefined;
        if (std.c.pread(file, &pixel, pixel.len, 0) != pixel.len) blame("wl_shm");
        asked.first_pixel = std.mem.readInt(u32, &pixel, .native);
    } else if (std.mem.eql(u8, proxy.name, "wl_shm_pool") and opcode == 0) {
        const all = arguments.?;
        if (all[1].number != 0 or all[2].number != all[3].number) blame("wl_shm_pool");
        asked.buffer = .{ all[2].number, all[4].number, all[5].number };
    } else if (std.mem.eql(u8, proxy.name, "wl_buffer") and opcode == 0) {
        for (compositor.proxies) |other| {
            if (other.alive and other.holds == proxy) blame("wl_buffer");
        }
    } else if (std.mem.eql(u8, proxy.name, "xdg_toplevel_icon_v1") and opcode == 1) {
        const name: [*:0]const u8 = @ptrCast(arguments.?[0].pointer.?);
        const size = @min(std.mem.len(name), asked.name.len);
        asked.name = @splat(0);
        @memcpy(asked.name[0..size], name[0..size]);
        asked.next = .name;
    } else if (std.mem.eql(u8, proxy.name, "xdg_toplevel_icon_v1") and opcode == 2) {
        proxy.holds = @ptrCast(@alignCast(@constCast(arguments.?[0].pointer)));
        asked.next = .pixels;
    } else if (std.mem.eql(u8, proxy.name, "xdg_toplevel_icon_manager_v1") and opcode == 2) {
        asked.given = if (arguments.?[1].pointer == null) .of_the_app else switch (asked.next) {
            .nothing => .nothing,
            .name => .name,
            .pixels => .pixels,
        };
        asked.next = .nothing;
    }
}

/// A new window says it again, because a desktop knows nothing of the one that it was before.
fn hear_toplevel(proxy: *Proxy, opcode: u32, arguments: ?[*]Argument) void {
    if (std.mem.eql(u8, proxy.name, "xdg_surface") and opcode == 1) {
        compositor.title = @splat(0);
        compositor.has_parent = false;
        compositor.is_maximized = false;
        compositor.least = .{ 0, 0 };
        compositor.most = .{ 0, 0 };
    }
    if (std.mem.eql(u8, proxy.name, "wl_surface") and opcode == 1) {
        if (arguments.?[0].pointer == null) compositor.emptied_count += 1;
    }
    if (!std.mem.eql(u8, proxy.name, "xdg_toplevel")) return;
    switch (opcode) {
        1 => compositor.has_parent = arguments.?[0].pointer != null,
        2 => {
            const title: [*:0]const u8 = @ptrCast(arguments.?[0].pointer.?);
            const size = @min(std.mem.len(title), compositor.title.len);
            compositor.title = @splat(0);
            @memcpy(compositor.title[0..size], title[0..size]);
        },
        9, 10 => compositor.is_maximized = opcode == 9,
        else => {},
    }
}

/// A real compositor ends the connection of who gives an image to a window that has no place.
fn check_configured(surface: ?*anyopaque) void {
    for (&compositor.proxies) |*proxy| {
        if (!proxy.alive or @as(?*anyopaque, proxy.surface) != surface) continue;
        if (!std.mem.eql(u8, proxy.name, "xdg_surface")) continue;
        if (!proxy.is_configured) blame("xdg_surface");
    }
}

/// A real compositor ends the connection when a surface asks for a second one.
fn hear_blur(proxy: *Proxy, opcode: u32, arguments: ?[*]Argument) void {
    const name = "ext_background_effect_surface_v1";
    if (std.mem.eql(u8, proxy.name, "ext_background_effect_manager_v1") and opcode == 1) {
        for (compositor.proxies) |other| {
            if (other.alive and std.mem.eql(u8, other.name, name)) blame(name);
        }
    } else if (std.mem.eql(u8, proxy.name, name) and opcode == 1) {
        compositor.is_blurred = arguments.?[0].pointer != null;
    }
}

/// The window has all of the screen.
pub fn say_whole_screen(width: u32, height: u32) void {
    const states = [_]u32{ 2, 4 };
    const list: [3]u64 = .{ @sizeOf(@TypeOf(states)), 0, @intFromPtr(&states) };
    const told: Argument = .{ .pointer = &list };
    send(find("xdg_toplevel").?, 0, &.{ .{ .number = width }, .{ .number = height }, told });
    send(find("xdg_surface").?, 0, &.{.{ .number = 9 }});
}

/// Nobody sees any of the window, or somebody does again.
pub fn say_hidden(is_hidden: bool) void {
    const states = [_]u32{9};
    const list: [3]u64 = .{ @sizeOf(@TypeOf(states)), 0, @intFromPtr(&states) };
    const told: Argument = .{ .pointer = if (is_hidden) &list else &no_states };
    send(find("xdg_toplevel").?, 0, &.{ .{ .number = 0 }, .{ .number = 0 }, told });
    send(find("xdg_surface").?, 0, &.{.{ .number = 9 }});
}

/// The number of the second screen in the registry.
const second_screen = 90;

/// Whether some of the window of `surface` is in one of the two screens.
pub fn say_in_screen(surface: *anyopaque, screen: usize, is_in: bool) void {
    const proxy: *Proxy = @ptrCast(@alignCast(surface));
    // One that the app let go of has no object any more.
    const output = screens()[screen];
    send(proxy, if (is_in) 0 else 1, &.{.{ .pointer = output }});
}

/// The second screen goes, and the registry says it before the windows leave it.
pub fn unplug_second_screen() void {
    send(find("wl_registry").?, 1, &.{.{ .number = second_screen }});
}

fn screens() [2]?*Proxy {
    var found: [2]?*Proxy = @splat(null);
    var count: usize = 0;
    for (&compositor.proxies) |*proxy| {
        if (count == found.len or !std.mem.eql(u8, proxy.name, "wl_output")) continue;
        if (proxy.alive) found[count] = proxy;
        count += 1;
    }
    return found;
}

pub const LayerAsked = struct {
    depth: u32 = 0,
    has_output: bool = false,
    width: u32 = 0,
    height: u32 = 0,
    anchor: u32 = 0,
    reserved: i32 = 0,
    /// Top, right, bottom and left.
    margin: [4]u32 = @splat(0),
    keyboard: u32 = 0,
    acknowledged: u32 = 0,

    /// A side of zero is from edge to edge, so it has to be held at both of them. The numbers are
    /// top, bottom, left and right.
    fn is_right(asked: *const LayerAsked) bool {
        if (asked.width == 0 and asked.anchor & 12 != 12) return false;
        return asked.height > 0 or asked.anchor & 3 == 3;
    }
};

pub var compositor: Compositor = .{};

/// An empty `wl_array`: two sizes and a pointer, all zero.
const no_states: [3]u64 = @splat(0);

/// The fake driver shows an image of this size in a surface, which commits it, as a real one does.
/// Some tests have a surface that is not of this compositor.
pub fn show(surface: ?*anyopaque, size: [2]u32) void {
    for (&compositor.proxies) |*proxy| {
        if (proxy.is_of_popup and @as(*anyopaque, proxy) == surface) {
            return fake_popups.commit(proxy, size);
        }
    }
    check_configured(surface);
    compositor.image = size;
    commit();
}

/// Of the window.
fn commit() void {
    check_part();
    compositor.is_answer_waiting = false;
    if (compositor.layer_is_new and !compositor.layer.is_right()) blame("zwlr_layer_surface_v1");
    compositor.layer_is_new = false;
    if (compositor.seen_limits == null) {
        compositor.seen_limits = .{ compositor.least, compositor.most };
    }
    if (compositor.commit_count == 0) compositor.configures = true;
    compositor.commit_count += 1;
    compositor.rounds = 0;
    if (compositor.commit_count == commits_before_resize) {
        compositor.width = compositor.width_later;
        compositor.configures = true;
    }
}

/// A real compositor ends the connection when the part leaves the image.
fn check_part() void {
    const image = compositor.image orelse return;
    const part = compositor.part orelse return;
    if (part[0] > image[0] or part[1] > image[1]) blame("wp_viewport");
    if (part[0] < image[0] or part[1] < image[1]) compositor.part_count += 1;
}

/// A real compositor may end the connection when a popup goes before one of the same window that
/// opened later.
fn check_topmost(proxy: *const Proxy) void {
    const name = "xdg_popup";
    if (!std.mem.eql(u8, proxy.name, name)) return;
    const index = proxy - &compositor.proxies[0];
    for (compositor.proxies[index + 1 ..]) |later| {
        if (!later.alive or !std.mem.eql(u8, later.name, name)) continue;
        if (later.parent == proxy.parent) blame(name);
    }
}

pub fn create(name: []const u8) *Proxy {
    const proxy = &compositor.proxies[compositor.used];
    compositor.used += 1;
    proxy.* = .{ .name = name, .alive = true };
    return proxy;
}

pub fn find(name: []const u8) ?*Proxy {
    for (&compositor.proxies) |*proxy| {
        if (!proxy.alive) continue;
        if (proxy.dispatcher == null) continue;
        if (std.mem.eql(u8, proxy.name, name)) return proxy;
    }
    return null;
}

pub fn send(proxy: *Proxy, opcode: u32, arguments: []const Argument) void {
    var list: [5]Argument = undefined;
    @memcpy(list[0..arguments.len], arguments);
    _ = proxy.dispatcher.?(proxy.implementation, proxy, opcode, null, &list);
}

/// Whoever has the shell is asked, listening or not. The answer comes before the next one.
fn ask_whether_alive() void {
    if (compositor.ping != compositor.pong) return;
    for (&compositor.proxies) |*proxy| {
        if (!proxy.alive or !std.mem.eql(u8, proxy.name, "xdg_wm_base")) continue;
        compositor.ping += 1;
        if (proxy.dispatcher != null) send(proxy, 0, &.{.{ .number = compositor.ping }});
    }
}

fn deliver() void {
    compositor.rounds += 1;
    ask_whether_alive();
    fake_popups.act();
    if (typist.typist.writes) typist.act() else if (fake_popups.desk.pointer == null) {
        for (0..mouse_turns_per_round) |_| move_mouse();
    }
    if (compositor.hostile) torment();
    if (!compositor.announced) {
        if (find("wl_registry")) |registry| announce(registry);
    }
    if (compositor.configures) {
        if (find("xdg_surface")) |surface| configure(surface);
        configure_layers();
    }
    if (find("wl_output")) |output| send(output, 4, &.{.{ .pointer = output_name }});
    if (compositor.commit_count == commits_before_scale) {
        if (find("wp_fractional_scale_v1")) |scale| send(scale, 0, &.{.{ .number = 180 }});
    }
    const tired = compositor.rounds > rounds_before_close;
    if (tired or compositor.commit_count >= compositor.commits_before_close) {
        if (find("xdg_toplevel")) |toplevel| send(toplevel, 1, &.{});
        if (find("zwlr_layer_surface_v1")) |surface| send(surface, 1, &.{});
    }
    // The first commit has no content, so no frame belongs to it.
    if (compositor.commit_count > 1) {
        if (find("wl_callback")) |callback| {
            fake_driver.driver.is_unanswered = @splat(false);
            send(callback, 0, &.{.{ .number = 0 }});
        }
    }
}

fn move_mouse() void {
    const seat = find("wl_seat") orelse return;
    const unplugged = 0;
    const plugged = 1;
    const left = 0x110;
    defer compositor.mouse_turn += 1;
    switch (compositor.mouse_turn) {
        0, 8 => send(seat, 0, &.{.{ .number = plugged }}),
        7 => send(seat, 0, &.{.{ .number = unplugged }}),
        else => {},
    }
    const pointer = find("wl_pointer") orelse return;
    const surface: Argument = .{ .pointer = pointer };
    const serial: Argument = .{ .number = 1 };
    const time: Argument = .{ .number = 0 };
    // Numbers with 8 bits after the point.
    const place: Argument = .{ .number = 2 * 256 + 128 };
    switch (compositor.mouse_turn) {
        1, 9 => send(pointer, 0, &.{ serial, surface, place, place }),
        2 => send(pointer, 2, &.{ time, place, place }),
        3, 4 => |turn| send(pointer, 3, &.{
            serial, time, .{ .number = left }, .{ .number = @intFromBool(turn == 3) },
        }),
        // Both axes before the event that says that they belong together.
        5 => for (0..2) |axis| {
            send(pointer, 4, &.{ time, .{ .number = @intCast(axis) }, place });
        },
        // The second one brings nothing, so it must not repeat what the first one moved.
        6 => for (0..2) |_| send(pointer, 5, &.{}),
        else => {},
    }
}

fn torment() void {
    const commit_count = compositor.commit_count;
    if (find("wp_fractional_scale_v1")) |scale| {
        const number = hostile_scales[commit_count % hostile_scales.len];
        send(scale, 0, &.{.{ .number = number }});
    }
    compositor.width = hostile_sizes[commit_count % hostile_sizes.len];
    if (commit_count > 0) compositor.configures = true;
}

fn is_shell(name: []const u8) bool {
    return std.mem.eql(u8, name, "xdg_wm_base");
}

fn announce(registry: *Proxy) void {
    compositor.announced = true;
    const globals = [_][*:0]const u8{
        "wl_compositor",
        "wl_seat",
        "xdg_wm_base",
        "wp_viewporter",
        "wp_fractional_scale_manager_v1",
        "wp_cursor_shape_manager_v1",
        "zwlr_layer_shell_v1",
        "wl_output",
        "wl_data_device_manager",
        "zwp_primary_selection_device_manager_v1",
        "zwp_text_input_manager_v3",
        "zwp_pointer_gestures_v1",
        "wl_shm",
        "xdg_toplevel_icon_manager_v1",
        "ext_background_effect_manager_v1",
    };
    for (globals, 1..) |name, number| {
        if (std.mem.eql(u8, std.mem.span(name), compositor.lacks)) continue;
        send(registry, 0, &.{
            .{ .number = @intCast(number) },
            .{ .pointer = name },
            .{ .number = if (is_shell(std.mem.span(name))) compositor.shell_offered else 9 },
        });
    }
    if (compositor.has_second_screen) send(registry, 0, &.{
        .{ .number = second_screen }, .{ .pointer = "wl_output" }, .{ .number = 9 },
    });
}

fn configure_layers() void {
    for (compositor.proxies[0..compositor.used]) |*proxy| {
        if (!proxy.alive or proxy.dispatcher == null) continue;
        if (std.mem.eql(u8, proxy.name, "zwlr_layer_surface_v1")) configure_layer(proxy);
    }
}

/// Numbers without a sign, so the hostile ones are larger than for a window.
fn configure_layer(surface: *Proxy) void {
    compositor.configures = false;
    if (compositor.closes_at_once) return send(surface, 1, &.{});
    const width: Argument = .{ .number = compositor.width };
    send(surface, 0, &.{ .{ .number = 8 }, width, width });
}

fn note_layer(opcode: u32, arguments: [*]const Argument) void {
    const asked = &compositor.layer;
    if (opcode <= 1) compositor.layer_is_new = true;
    switch (opcode) {
        0 => {
            asked.width = arguments[0].number;
            asked.height = arguments[1].number;
        },
        1 => asked.anchor = arguments[0].number,
        2 => asked.reserved = @bitCast(arguments[0].number),
        3 => for (&asked.margin, 0..) |*side, index| {
            side.* = arguments[index].number;
        },
        4 => asked.keyboard = arguments[0].number,
        6 => {
            asked.acknowledged = arguments[0].number;
            compositor.is_answer_waiting = true;
        },
        8 => asked.depth = arguments[0].number,
        else => {},
    }
}

/// As Hyprland does with every window, also with the ones that float.
pub fn say_tiled(width: u32, height: u32) void {
    const states = [_]u32{ 1, 5, 6, 7, 8 };
    const list: [3]u64 = .{ @sizeOf(@TypeOf(states)), 0, @intFromPtr(&states) };
    const toplevel = find("xdg_toplevel").?;
    const told: Argument = .{ .pointer = &list };
    send(toplevel, 0, &.{ .{ .number = width }, .{ .number = height }, told });
    send(find("xdg_surface").?, 0, &.{.{ .number = 9 }});
}

fn configure(surface: *Proxy) void {
    compositor.configures = false;
    const width: Argument = .{ .number = compositor.width };
    const states: Argument = .{ .pointer = &no_states };
    if (find("xdg_toplevel")) |toplevel| {
        send(toplevel, 0, &.{ width, width, states });
    }
    surface.is_configured = true;
    send(surface, 0, &.{.{ .number = 7 }});
    // The other windows choose their size. A popup is told where it is in another way.
    for (compositor.proxies[0..compositor.used]) |*other| {
        if (other == surface or !other.alive or other.dispatcher == null) continue;
        if (!std.mem.eql(u8, other.name, "xdg_surface") or other.surface.?.is_of_popup) continue;
        other.is_configured = true;
        send(other, 0, &.{.{ .number = 7 }});
    }
}

export fn wl_display_connect(_: ?[*:0]const u8) ?*Proxy {
    if (fails("wl_display_connect")) return null;
    // Always ready to be read, so waiting returns at once.
    compositor.descriptor = std.c.open("/dev/zero", .{});
    return create("wl_display");
}

export fn wl_display_disconnect(display: *Proxy) void {
    if (!display.alive) blame("wl_display_disconnect");
    display.alive = false;
    _ = std.c.close(compositor.descriptor);
}

export fn wl_display_get_fd(_: *Proxy) c_int {
    return compositor.descriptor;
}

/// The real one keeps what does not fit, and wants to be called again once there is room.
export fn wl_display_flush(_: *Proxy) c_int {
    if (!compositor.is_full) return 0;
    std.c._errno().* = @backingInt(std.c.E.AGAIN);
    return -1;
}

export fn wl_display_prepare_read(_: *Proxy) c_int {
    return 0;
}

export fn wl_display_cancel_read(_: *Proxy) void {}

export fn wl_display_read_events(_: *Proxy) c_int {
    return if (fails("wl_display_read_events")) lose_connection() else 0;
}

export fn wl_display_dispatch_pending(_: *Proxy) c_int {
    if (fails("wl_display_dispatch_pending")) return lose_connection();
    deliver();
    return 0;
}

/// The reason is left in `errno`, where the bindings look for it.
fn lose_connection() c_int {
    std.c._errno().* = @backingInt(std.c.E.PIPE);
    return -1;
}

export fn wl_display_roundtrip(_: *Proxy) c_int {
    if (fails("wl_display_roundtrip")) return lose_connection();
    deliver();
    return 0;
}

export fn wl_proxy_add_dispatcher(
    proxy: *Proxy,
    dispatcher: *const Dispatcher,
    implementation: ?*const anyopaque,
    data: ?*anyopaque,
) c_int {
    if (!proxy.alive) blame("wl_proxy_add_dispatcher");
    proxy.dispatcher = dispatcher;
    proxy.implementation = implementation;
    proxy.data = data;
    return 0;
}

export fn wl_proxy_get_user_data(proxy: *Proxy) ?*anyopaque {
    return proxy.data;
}

export fn wl_proxy_get_version(_: *Proxy) u32 {
    return compositor.version;
}

export fn wl_proxy_destroy(proxy: *Proxy) void {
    if (!proxy.alive) blame("wl_proxy_destroy");
    proxy.alive = false;
}

/// Every request goes through here. With an interface it creates an object.
export fn wl_proxy_marshal_array_flags(
    proxy: *Proxy,
    opcode: u32,
    interface: ?*const Interface,
    version: u32,
    flags: u32,
    arguments: ?[*]Argument,
) ?*Proxy {
    if (!proxy.alive) blame(proxy.name);
    if (std.mem.eql(u8, proxy.name, "zwlr_layer_surface_v1")) {
        if (arguments) |some| note_layer(opcode, some);
    }
    if (std.mem.eql(u8, proxy.name, "zwlr_layer_shell_v1") and opcode == 0) {
        // The new object, its surface, the screen and the depth.
        compositor.layer.has_output = arguments.?[2].pointer != null;
        compositor.layer.depth = arguments.?[3].number;
    }
    if (interface) |wanted| if (is_shell(std.mem.span(wanted.name))) {
        compositor.shell_chosen = version;
    };
    const pong = 3;
    if (is_shell(proxy.name) and opcode == pong) compositor.pong = arguments.?[0].number;
    const answer = 4;
    if (std.mem.eql(u8, proxy.name, "xdg_surface") and opcode == answer) {
        compositor.is_answer_waiting = true;
    }
    const set_source = 1;
    if (std.mem.eql(u8, proxy.name, "wp_viewport") and opcode == set_source) {
        // With eight bits after the point.
        const part = .{ arguments.?[2].number >> 8, arguments.?[3].number >> 8 };
        const surface = proxy.surface.?;
        if (surface.is_of_popup) surface.part = part else compositor.part = part;
    }
    if (std.mem.eql(u8, proxy.name, "xdg_toplevel") and (opcode == 7 or opcode == 8)) {
        const size = .{ arguments.?[0].number, arguments.?[1].number };
        if (opcode == 7) compositor.most = size else compositor.least = size;
    }
    const move = 5;
    const resize = 6;
    if (std.mem.eql(u8, proxy.name, "xdg_toplevel") and (opcode == move or opcode == resize)) {
        compositor.grab_serial = arguments.?[1].number;
    }
    const set_whole_screen = 11;
    if (std.mem.eql(u8, proxy.name, "xdg_toplevel") and opcode == set_whole_screen) {
        compositor.whole_screen = if (arguments.?[0].pointer == null) .any else .chosen;
    }
    hear_blur(proxy, opcode, arguments);
    typist.hear(proxy, opcode, arguments);
    hear_icon(proxy, opcode, arguments);
    hear_toplevel(proxy, opcode, arguments);
    const surface_commit = 6;
    if (std.mem.eql(u8, proxy.name, "wl_surface") and opcode == surface_commit) {
        if (proxy.is_of_popup) fake_popups.commit(proxy, null) else commit();
    }
    const destroys = 1;
    if (flags & destroys != 0) {
        check_topmost(proxy);
        proxy.alive = false;
    }
    const created = if (interface) |wanted| created: {
        const name = std.mem.span(wanted.name);
        break :created if (fails(name)) null else create(name);
    } else null;
    fake_popups.hear(proxy, opcode, arguments, created);
    return created;
}
