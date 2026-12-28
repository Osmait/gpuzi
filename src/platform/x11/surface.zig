//! One window of the app in X11: how it is made, what the desktop says of it, and what the app asks
//! for it. The desktop is another program here, which reads what each window says of itself.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Atom = @import("server.zig").Atom;
const FrameClock = @import("../frame_clock.zig").FrameClock;
const Geometry = @import("../event.zig").Geometry;
const Place = @import("carry.zig").Place;
const Screens = @import("screens.zig").Screens;
const Server = @import("server.zig").Server;
const Size = stdx.Size;
const WindowIndex = stdx.WindowIndex;
const known = @import("server.zig").known;

/// Of an app that asks, and not of something that lists the windows.
const from_app = 1;
const remove = 0;
const add = 1;

pub const Options = struct {
    title: [*:0]const u8,
    app_id: [*:0]const u8,
    size: Size,
    size_min: Size,
    title_bar: stdx.TitleBarBy,
    takes_input: bool,
    backdrop: stdx.Backdrop,
    display: ?stdx.DisplayIndex,
    /// The window that this one is a dialog of.
    parent: ?u32,
};

pub const Surface = struct {
    server: *const Server,
    index: WindowIndex,
    id: u32,
    colormap: u32,
    /// In pixels.
    pixels: Size,
    scale_120: u32,
    /// In units of the app. Zero for no limit.
    size_min: Size,
    /// The one that the app asked for while the window was as large as the screen, for when it goes
    /// back. In units of the app.
    size_later: ?Size = null,
    /// The desktop was asked to make it as large as the screen, and has said nothing since.
    may_be_large: bool = false,
    title_bar: stdx.TitleBarBy,
    state: stdx.WindowState = .{},
    /// The screen that the app asked for, for when the window takes all of it.
    display: ?stdx.DisplayIndex,
    is_fixed: bool,
    is_shown: bool = false,
    /// The first window, which the app may want hidden from the start, before it is on the screen.
    is_new: bool = false,
    /// Larger than the one of who had the keyboard before.
    focus_turn: u64 = 0,
    /// What the app knows about its size.
    told: ?Geometry = null,
    /// Its first corner in the whole screen, in pixels. Old while the server has not been asked.
    origin: [2]i32 = .{ 0, 0 },
    origin_is_old: bool = true,
    /// Of the last frame that was announced.
    frame: u32 = 0,
    /// When the screen takes it, in a server that does not say it.
    frames: FrameClock = .{},
    is_awake: bool = false,
    /// The app hid it.
    is_away: bool = false,
    name: [16]u8 = undefined,
    name_size: u8 = 0,

    pub fn init(
        server: *const Server,
        index: WindowIndex,
        scale_120: u32,
        options: *const Options,
    ) Surface {
        const pixels: Size = .{
            .width = Geometry.pixels_of(options.size.width, scale_120),
            .height = Geometry.pixels_of(options.size.height, scale_120),
        };
        var surface: Surface = .{
            .server = server,
            .index = index,
            .id = server.new_id(),
            .colormap = 0,
            .pixels = pixels,
            .scale_120 = scale_120,
            .size_min = options.size_min,
            .title_bar = options.title_bar,
            .display = options.display,
            .is_fixed = options.parent != null,
        };
        surface.create(options);
        surface.introduce(options);
        surface.limit();
        if (options.backdrop == .blurred) surface.blur(true);
        if (!options.takes_input) server.take_input(surface.id, false);
        const name = std.fmt.bufPrint(&surface.name, "x11:{x}", .{surface.id}) catch unreachable;
        surface.name_size = @intCast(name.len);
        return surface;
    }

    pub fn deinit(surface: *Surface) void {
        surface.stay_awake(false);
        surface.server.send(&wire.One{ .head = .{ .major = 4 }, .id = surface.id }, "");
        if (surface.colormap != 0) {
            surface.server.send(&wire.One{ .head = .{ .major = 79 }, .id = surface.colormap }, "");
        }
        surface.* = undefined;
    }

    fn create(surface: *Surface, options: *const Options) void {
        const server = surface.server;
        const screen = &server.screen;
        // What is behind can be seen only through a window that was made for it.
        const clear = if (options.backdrop == .solid) null else screen.clear_visual;
        const visual = clear orelse screen.visual;
        if (clear != null) {
            surface.colormap = server.new_id();
            server.send(&wire.Colormap{
                .head = .{ .major = 78 },
                .id = surface.colormap,
                .window = screen.root,
                .visual = visual,
            }, "");
        }
        const events = 1 << 0 | 1 << 1 | // The keys, down and up.
            1 << 15 | 1 << 17 | 1 << 21 | 1 << 22; // To draw again, its place, focus, properties.
        // The border, where what is drawn stays while it grows, the events and the colors. There
        // is no background, which would be seen for a moment each time that it grows.
        const mask = 1 << 0 | 1 << 3 | 1 << 4 | 1 << 11 | 1 << 13;
        const colormap = if (clear != null) surface.colormap else screen.colormap;
        const north_west = 1;
        const values = [_]u32{ 0, 0, north_west, events, colormap };
        server.send(&wire.CreateWindow{
            .head = .{ .major = 1, .minor = if (clear != null) 32 else screen.depth },
            .window = surface.id,
            .parent = screen.root,
            .width = @intCast(surface.pixels.width),
            .height = @intCast(surface.pixels.height),
            .visual = visual,
            .mask = mask,
        }, std.mem.asBytes(&values));
    }

    /// What the desktop reads of it when it is shown.
    fn introduce(surface: *Surface, options: *const Options) void {
        const server = surface.server;
        const id = surface.id;
        server.set_numbers(id, server.atom(.WM_PROTOCOLS), known.atom, &.{
            server.atom(.WM_DELETE_WINDOW), server.atom(._NET_WM_PING),
        });
        surface.set_title(std.mem.span(options.title));
        surface.set_class(std.mem.span(options.app_id));
        const kind = server.atom(if (options.parent != null)
            ._NET_WM_WINDOW_TYPE_DIALOG
        else
            ._NET_WM_WINDOW_TYPE_NORMAL);
        server.set_numbers(id, server.atom(._NET_WM_WINDOW_TYPE), known.atom, &.{kind});
        if (options.parent) |parent| {
            server.set_numbers(id, known.wm_transient_for, known.window, &.{parent});
        }
        const has_input = 1;
        const hints = [_]u32{ has_input, 1, 0, 0, 0, 0, 0, 0, 0 };
        server.set_numbers(id, known.wm_hints, known.wm_hints, &hints);
        const drag_version = 5;
        server.set_numbers(id, server.atom(.XdndAware), known.atom, &.{drag_version});
        const process: u32 = @intCast(std.c.getpid());
        server.set_numbers(id, server.atom(._NET_WM_PID), known.cardinal, &.{process});
        if (options.title_bar != .app) return;
        // Only what is said of the decorations counts, and there are none.
        const decorations = 1 << 1;
        const motif = server.atom(._MOTIF_WM_HINTS);
        server.set_numbers(id, motif, motif, &.{ decorations, 0, 0, 0, 0 });
        surface.state.has_title_bar = false;
    }

    /// The program and its kind, which are the same here.
    fn set_class(surface: *const Surface, app_id: []const u8) void {
        var room: [256]u8 = undefined;
        const size = @min(app_id.len, room.len / 2 - 1);
        for ([_]usize{ 0, size + 1 }) |at| {
            @memcpy(room[at..][0..size], app_id[0..size]);
            room[at + size] = 0;
        }
        const both = room[0 .. (size + 1) * 2];
        surface.server.set_text(surface.id, known.wm_class, known.string, both);
    }

    pub fn set_title(surface: *const Surface, title: []const u8) void {
        const server = surface.server;
        const utf8 = server.atom(.UTF8_STRING);
        server.set_text(surface.id, server.atom(._NET_WM_NAME), utf8, title);
        server.set_text(surface.id, server.atom(._NET_WM_ICON_NAME), utf8, title);
        server.set_text(surface.id, known.wm_name, utf8, title);
    }

    /// The least that it may measure, and the most when it has only one size.
    fn limit(surface: *const Surface) void {
        const least_is_there = 1 << 4;
        const most_is_there = 1 << 5;
        var hints: [18]u32 = @splat(0);
        const least = surface.size_min;
        if (surface.is_fixed) {
            hints[0] = least_is_there | most_is_there;
            hints[5..9].* = .{
                surface.pixels.width, surface.pixels.height,
                surface.pixels.width, surface.pixels.height,
            };
        } else if (least.width > 0 or least.height > 0) {
            hints[0] = least_is_there;
            const pixels = surface.pixels_min();
            hints[5..7].* = .{ pixels.width, pixels.height };
        }
        const normal = known.wm_normal_hints;
        surface.server.set_numbers(surface.id, normal, known.wm_size_hints, &hints);
    }

    pub fn pixels_min(surface: *const Surface) Size {
        return .{
            .width = Geometry.pixels_of(surface.size_min.width, surface.scale_120),
            .height = Geometry.pixels_of(surface.size_min.height, surface.scale_120),
        };
    }

    pub fn show(surface: *const Surface) void {
        surface.server.send(&wire.One{ .head = .{ .major = 8 }, .id = surface.id }, "");
    }

    /// The desktop forgets a window that hides itself, so the second time says that it was not the
    /// server who did it, as the documents ask for.
    pub fn hide(surface: *Surface) void {
        const server = surface.server;
        surface.is_away = true;
        surface.state.is_hidden = true;
        // What the screen says later is of a frame that nobody waits for.
        surface.frame +%= 1;
        surface.frames.due_ns = null;
        server.send(&wire.One{ .head = .{ .major = 10 }, .id = surface.id }, "");
        const unmapped = 18;
        var event: [32]u8 = @splat(0);
        event[0] = unmapped;
        event[4..8].* = @bitCast(server.screen.root);
        event[8..12].* = @bitCast(surface.id);
        server.send_event(server.screen.root, 1 << 19 | 1 << 20, event);
    }

    /// A desktop reads how a window wants to be when it is shown, and only then.
    pub fn come_back(surface: *Surface) void {
        const server = surface.server;
        surface.is_away = false;
        surface.state.is_hidden = false;
        surface.told = null;
        surface.origin_is_old = true;
        var states: [3]u32 = undefined;
        var count: usize = 0;
        if (surface.state.is_maximized) {
            states[0..2].* = .{
                server.atom(._NET_WM_STATE_MAXIMIZED_VERT),
                server.atom(._NET_WM_STATE_MAXIMIZED_HORZ),
            };
            count = 2;
        }
        if (surface.state.is_full_screen) {
            states[count] = server.atom(._NET_WM_STATE_FULLSCREEN);
            count += 1;
        }
        const name = server.atom(._NET_WM_STATE);
        server.set_numbers(surface.id, name, known.atom, states[0..count]);
        surface.show();
    }

    pub fn geometry(surface: *const Surface) Geometry {
        const asked: Geometry = .{
            .size = surface.pixels,
            .scale_120 = surface.scale_120,
            .state = surface.state_now(),
        };
        return asked.bounded().?;
    }

    fn state_now(surface: *const Surface) stdx.WindowState {
        var state = surface.state;
        const is_held = state.is_maximized or state.is_full_screen or surface.is_fixed;
        state.has_own_edges = !state.has_title_bar and !is_held;
        return state;
    }

    /// Null when the app already knows it.
    pub fn news(surface: *Surface) ?Geometry {
        const now = surface.geometry();
        if (surface.told) |told| if (std.meta.eql(told, now)) return null;
        surface.told = now;
        return now;
    }

    /// Where it is now, which only the server knows: the desktop may have put it in a frame.
    pub fn learn_place(surface: *Surface, screens: *const Screens) void {
        if (!surface.origin_is_old) return;
        surface.origin_is_old = false;
        const translate = @import("places.zig").Places.translate;
        const root = surface.server.screen.root;
        const found = translate(surface.server, surface.id, root, .{ 0, 0 }) orelse return;
        surface.origin = .{ found.at[0], found.at[1] };
        surface.state.display = screens.index_at(
            surface.origin[0] + @as(i32, @intCast(surface.pixels.width / 2)),
            surface.origin[1] + @as(i32, @intCast(surface.pixels.height / 2)),
        );
    }

    /// What the desktop says of it changed.
    pub fn learn_state(surface: *Surface) void {
        // It takes everything away from one that is hidden, which wants it back later.
        if (surface.is_away) return;
        const server = surface.server;
        const name = server.atom(._NET_WM_STATE);
        const property = server.get_property(surface.id, name, 256, .keep) orelse return;
        defer property.deinit();
        surface.may_be_large = false;
        const state = &surface.state;
        state.is_maximized = property.has(server.atom(._NET_WM_STATE_MAXIMIZED_VERT)) and
            property.has(server.atom(._NET_WM_STATE_MAXIMIZED_HORZ));
        state.is_full_screen = property.has(server.atom(._NET_WM_STATE_FULLSCREEN));
        state.is_hidden = property.has(server.atom(._NET_WM_STATE_HIDDEN));
        surface.take_size_later();
    }

    /// What it measures is of the desktop while it is maximized or in full screen.
    pub fn take_size_later(surface: *Surface) void {
        if (surface.state.is_maximized or surface.state.is_full_screen) return;
        const size = surface.size_later orelse return;
        surface.size_later = null;
        surface.resize(size);
    }

    /// How much the desktop puts around it. `tells` is whether this desktop ever says it.
    pub fn learn_frame(surface: *Surface, tells: bool) void {
        if (surface.title_bar == .app or !tells) return;
        // It takes the title bar away for a while.
        if (surface.state.is_full_screen) return;
        const server = surface.server;
        const name = server.atom(._NET_FRAME_EXTENTS);
        const property = server.get_property(surface.id, name, 16, .keep) orelse return;
        defer property.deinit();
        const top = property.number(2) orelse return;
        surface.state.has_title_bar = top > 0;
    }

    pub fn resize(surface: *Surface, size: Size) void {
        const is_large = surface.state.is_maximized or surface.state.is_full_screen;
        surface.size_later = if (is_large or surface.may_be_large) size else null;
        // One that may be large soon is asked for it too, because the desktop may refuse that.
        if (is_large) return;
        const wanted: Size = .{
            .width = Geometry.pixels_of(@max(1, size.width), surface.scale_120),
            .height = Geometry.pixels_of(@max(1, size.height), surface.scale_120),
        };
        if (surface.is_fixed) {
            surface.pixels = wanted;
            surface.limit();
        }
        surface.configure(4 | 8, &.{ wanted.width, wanted.height });
    }

    /// It keeps the size that it has for the app, and so its limits.
    pub fn set_scale(surface: *Surface, scale_120: u32) void {
        const before = surface.scale_120;
        if (before == scale_120) return;
        const size: Size = .{
            .width = (surface.pixels.width * 120 + before / 2) / before,
            .height = (surface.pixels.height * 120 + before / 2) / before,
        };
        surface.scale_120 = scale_120;
        surface.limit();
        // The size of one that is as large as the screen is of the desktop, and not of the app.
        if (surface.state.is_maximized or surface.state.is_full_screen) return;
        surface.resize(size);
    }

    pub fn set_size_min(surface: *Surface, size: Size) void {
        // A dialog has the size that it opened with.
        if (surface.is_fixed) return;
        surface.size_min = size;
        surface.limit();
    }

    /// The desktop asked for a size in the first place, and may choose another.
    fn configure(surface: *const Surface, mask: u16, values: []const u32) void {
        surface.server.send(&wire.Configure{
            .head = .{ .major = 12 },
            .window = surface.id,
            .mask = mask,
        }, std.mem.sliceAsBytes(values));
    }

    fn ask_desktop(surface: *const Surface, kind: Atom, numbers: [5]u32) void {
        surface.server.tell(surface.server.screen.root, surface.id, kind, numbers);
    }

    pub fn minimize(surface: *const Surface) void {
        const iconic = 3;
        surface.ask_desktop(.WM_CHANGE_STATE, .{ iconic, 0, 0, 0, 0 });
    }

    pub fn maximize(surface: *Surface, is_on: bool) void {
        if (is_on) surface.may_be_large = true;
        const server = surface.server;
        surface.ask_desktop(._NET_WM_STATE, .{
            if (is_on) add else remove,
            server.atom(._NET_WM_STATE_MAXIMIZED_VERT),
            server.atom(._NET_WM_STATE_MAXIMIZED_HORZ),
            from_app,
            0,
        });
    }

    pub fn fill_screen(surface: *Surface, is_on: bool, screens: *const Screens) void {
        if (is_on) surface.may_be_large = true;
        if (is_on) if (surface.display) |display| if (display < screens.places.len) {
            // It takes the screen that it is in.
            if (screens.places[display]) |place| {
                surface.configure(1 | 2, &.{ @bitCast(place[0]), @bitCast(place[1]) });
            }
        };
        const name = surface.server.atom(._NET_WM_STATE_FULLSCREEN);
        const what: u32 = if (is_on) add else remove;
        surface.ask_desktop(._NET_WM_STATE, .{ what, name, 0, from_app, 0 });
    }

    pub fn ask_attention(surface: *const Surface) void {
        const name = surface.server.atom(._NET_WM_STATE_DEMANDS_ATTENTION);
        surface.ask_desktop(._NET_WM_STATE, .{ add, name, 0, from_app, 0 });
    }

    /// `word` is what a notice gives to who pressed it, and `time` when the person did something.
    pub fn raise(surface: *const Surface, word: []const u8, time: u32) void {
        const server = surface.server;
        const utf8 = server.atom(.UTF8_STRING);
        if (word.len > 0) server.set_text(surface.id, server.atom(._NET_STARTUP_ID), utf8, word);
        surface.ask_desktop(._NET_ACTIVE_WINDOW, .{ from_app, time, 0, 0, 0 });
    }

    /// It follows the pointer until the button goes up. `edge` is null to move all of it.
    pub fn pull(surface: *const Surface, edge: ?stdx.WindowEdge, at: [2]f32, button: u8) void {
        const direction: u32 = if (edge) |some| switch (some) {
            .top_left => 0,
            .top => 1,
            .top_right => 2,
            .right => 3,
            .bottom_right => 4,
            .bottom => 5,
            .bottom_left => 6,
            .left => 7,
        } else 8;
        const x: i32 = @intFromFloat(at[0]);
        const y: i32 = @intFromFloat(at[1]);
        const numbers = [5]u32{ @bitCast(x), @bitCast(y), direction, button, from_app };
        surface.ask_desktop(._NET_WM_MOVERESIZE, numbers);
    }

    /// What a finger asks for, and not the desktop.
    pub fn go_to(surface: *const Surface, to: Place) void {
        // The place is the one of the window itself, whatever the desktop puts around it.
        const static_gravity: u32 = 10;
        const flags = static_gravity | @as(u32, to.changes) << 8 | from_app << 12;
        surface.ask_desktop(._NET_MOVERESIZE_WINDOW, .{
            flags,
            @bitCast(to.x),
            @bitCast(to.y),
            @bitCast(to.width),
            @bitCast(to.height),
        });
    }

    /// At a point of the window, in units of the app.
    pub fn show_menu(surface: *const Surface, at: [2]i32, device: u16) void {
        const scale = @as(f32, @floatFromInt(surface.scale_120)) / 120;
        var place: [2]u32 = undefined;
        for (at, surface.origin, &place) |length, start, *to| {
            const far = Geometry.side_max;
            const inside: f32 = @floatFromInt(std.math.clamp(length, -far, far));
            to.* = @bitCast(start + @as(i32, @intFromFloat(inside * scale)));
        }
        surface.ask_desktop(._GTK_SHOW_WINDOW_MENU, .{ device, place[0], place[1], 0, 0 });
    }

    /// Only KDE and those that follow it do it. Others show it clear.
    pub fn blur(surface: *const Surface, is_on: bool) void {
        const server = surface.server;
        const name = server.atom(._KDE_NET_WM_BLUR_BEHIND_REGION);
        // Without any rectangle it is the whole window.
        if (is_on) return server.set_numbers(surface.id, name, known.cardinal, &.{});
        server.delete_property(surface.id, name);
    }

    /// The server counts how many times an app asked for it, so each window only ends what it
    /// began itself.
    pub fn stay_awake(surface: *Surface, is_on: bool) void {
        if (surface.is_awake == is_on) return;
        const sleep = surface.server.sleep orelse return;
        surface.is_awake = is_on;
        surface.server.send(&wire.One{
            .head = .{ .major = sleep.major, .minor = 5 },
            .id = @intFromBool(is_on),
        }, "");
    }

    pub fn set_icon(surface: *const Surface, icon: stdx.WindowIcon) void {
        const server = surface.server;
        const name = server.atom(._NET_WM_ICON);
        const pixels = switch (icon) {
            .app => return server.delete_property(surface.id, name),
            // The desktop knows the icons of its theme, but nobody can tell it which one.
            .name => return,
            .pixels => |pixels| pixels,
        };
        server.set_numbers(surface.id, name, known.cardinal, &.{ pixels.side, pixels.side });
        var room: [1024]u32 = undefined;
        var rest = pixels.bytes;
        while (rest.len > 0) {
            const count = @min(rest.len / 4, room.len);
            for (room[0..count], 0..) |*to, index| to.* = icon_pixel(rest[index * 4 ..][0..4].*);
            server.add_numbers(surface.id, name, known.cardinal, room[0..count]);
            rest = rest[count * 4 ..];
        }
    }
};

/// The alpha goes first, and the colors are as they are.
fn icon_pixel(bytes: [4]u8) u32 {
    return @as(u32, bytes[3]) << 24 | @as(u32, bytes[0]) << 16 | @as(u32, bytes[1]) << 8 | bytes[2];
}

test "x11: an icon has its alpha first" {
    try std.testing.expectEqual(0x8001_0203, icon_pixel(.{ 1, 2, 3, 0x80 }));
}
