//! The app in an X11 desktop (ADR 0134). It has the same functions as the one of Wayland. What the
//! server says is heard only inside of `wait`, and the queue decides what makes sense.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Carry = @import("carry.zig").Carry;
const Clipboard = @import("../clipboard.zig").Clipboard;
const Connection = @import("library.zig").Connection;
const CursorLibrary = @import("library.zig").CursorLibrary;
const Cursors = @import("pointer.zig").Cursors;
const Event = @import("../event.zig").Event;
const EventQueue = @import("../event.zig").EventQueue;
const Geometry = @import("../event.zig").Geometry;
const KeyboardLibrary = @import("library.zig").KeyboardLibrary;
const Library = @import("library.zig").Library;
const Patience = @import("../sources.zig").Patience;
const Places = @import("places.zig").Places;
const PollList = @import("../poll_list.zig").PollList;
const PopupBox = @import("../popups.zig").Box;
const PopupState = @import("../popups.zig").State(*anyopaque);
const Screens = @import("screens.zig").Screens;
const Server = @import("server.zig").Server;
const Size = stdx.Size;
const Surface = @import("surface.zig").Surface;
const SurfaceOptions = @import("surface.zig").Options;
const Surroundings = @import("../surroundings.zig").Surroundings;
const WindowIndex = stdx.WindowIndex;
const X11Clipboard = @import("clipboard.zig").X11Clipboard;
const X11Keyboard = @import("keyboard.zig").X11Keyboard;
const X11Pointer = @import("pointer.zig").X11Pointer;
const X11Popups = @import("popups.zig").X11Popups;
const known = @import("server.zig").known;
const now_ns = @import("../clock.zig").now_ns;
const require_size = @import("../event.zig").require_size;
const windows_max = @import("../event.zig").windows_max;
const window_options = @import("../window_options.zig");
const assert = stdx.assert;

/// A desktop shows a window at once. After this long the app goes on with the size that it wanted.
const shown_ns_max = std.time.ns_per_s;
/// Of a screen that nobody says anything about.
const frame_ns = std.time.ns_per_s / 60;

pub const X11Window = struct {
    queue: *EventQueue,
    server: Server,
    /// Only the driver of the graphics card uses it, from any thread. On the one of the app it
    /// would take events that nobody would hear until the next one.
    drawing: *Connection,
    screens: Screens = .{},
    around: Surroundings = .{},
    places: Places = .{},
    surfaces: [windows_max]?Surface = @splat(null),
    popups: [windows_max]X11Popups = @splat(.{}),
    keyboard: ?X11Keyboard = null,
    pointer: X11Pointer,
    cursors: Cursors,
    shape: stdx.PointerShape = .default,
    /// The window that a finger moves, while it is down.
    carry: ?Carry = null,
    /// Null when the app did not reserve its memory.
    clipboard: ?X11Clipboard = null,
    /// What this desktop does. It may start after the app.
    desktop: struct { is_there: bool = false, tells_frame: bool = false } = .{},
    /// Who has the keyboard, and how many times it went to a window.
    focused: ?WindowIndex = null,
    focus_count: u64 = 0,

    pub const Options = window_options.Options;
    pub const WindowOptions = window_options.WindowOptions;
    pub const Libraries = struct {
        server: Library,
        /// Without it no key is heard, which only a test wants.
        keyboard: ?KeyboardLibrary = null,
        cursors: ?CursorLibrary = null,
    };
    pub const Handles = window_options.Handles;

    /// In place, because its parts point to each other. `queue` must outlive it.
    pub fn init(window: *X11Window, queue: *EventQueue, options: Options) !void {
        const library = Library.open() orelse return error.ConnectFailed;
        const keyboard_library = KeyboardLibrary.open() orelse return error.ConnectFailed;
        try window.init_with(queue, options, .{
            .server = library,
            .keyboard = keyboard_library,
            .cursors = CursorLibrary.open(),
        });
    }

    pub fn init_with(
        window: *X11Window,
        queue: *EventQueue,
        options: Options,
        libraries: Libraries,
    ) !void {
        const library = libraries.server;
        // A bar is a protocol of Wayland. Here each desktop would do something else with it.
        if (options.layer != null) return error.LayerShellMissing;
        var server: Server = try .open(library);
        errdefer server.close();
        const drawing = library.xcb_connect(null, null) orelse return error.ConnectFailed;
        errdefer library.xcb_disconnect(drawing);
        if (library.xcb_connection_has_error(drawing) != 0) return error.ConnectFailed;
        window.* = .{
            .queue = queue,
            .server = server,
            .drawing = drawing,
            .pointer = undefined,
            .cursors = undefined,
        };
        window.pointer = try .init(&window.server, queue);
        Screens.listen(&window.server);
        window.screens.learn(&window.server, &window.around);
        window.places.scale_120 = window.screens.scale_120;
        window.learn_desktop();
        const around = &window.around;
        if (libraries.keyboard) |some| {
            window.keyboard = try .init(&window.server, some, queue, around);
        }
        errdefer if (window.keyboard) |*keyboard| keyboard.deinit();
        window.cursors = .init(&window.server, libraries.cursors);
        errdefer window.cursors.deinit();
        window.open_surface(.main, options, false);
        if (options.clipboard) |memory| {
            window.clipboard = @as(X11Clipboard, undefined);
            const id = window.places.ids[0].?;
            const clipboard = &window.clipboard.?;
            clipboard.init(&window.server, queue, &window.pointer, memory, id);
            clipboard.drag.places = &window.places;
        }
        window.server.sync();
    }

    /// The first window comes to the screen when the app starts to wait. Until then the app may
    /// say that it wants it hidden.
    fn show_new(window: *X11Window) !void {
        const surface = if (window.surfaces[0]) |*some| some else return;
        if (!surface.is_new) return;
        surface.is_new = false;
        if (surface.is_away) return;
        surface.come_back();
        try window.wait_shown(.main);
    }

    /// Another window. It is on the screen, with the size that the desktop gave it, when this
    /// returns.
    pub fn open(window: *X11Window, which: WindowIndex, options: WindowOptions) !void {
        assert(which != .main);
        assert(window.surfaces[which.index()] == null);
        if (options.layer != null) return error.LayerShellMissing;
        errdefer window.close_window(which);
        window.open_surface(which, stdx.hand_on(Options, options, .{
            .clipboard = null,
            .mac = @as(stdx.MacOptions, .{}),
        }, &.{"dialog"}), options.dialog);
        try window.wait_shown(which);
    }

    /// Its frames on the GPU ended before.
    pub fn close_window(window: *X11Window, which: WindowIndex) void {
        assert(which != .main);
        window.popups[which.index()].deinit(&window.server);
        if (window.clipboard) |*clipboard| clipboard.drag.forget_window(which);
        const had_focus = window.leave(which);
        if (window.surfaces[which.index()]) |*surface| surface.deinit();
        window.surfaces[which.index()] = null;
        window.places.ids[which.index()] = null;
        if (had_focus) window.give_focus_back();
        window.server.flush();
    }

    fn open_surface(
        window: *X11Window,
        which: WindowIndex,
        options: Options,
        is_dialog: bool,
    ) void {
        require_size(options.size, null);
        const asked = stdx.hand_on(SurfaceOptions, options, .{
            .parent = if (is_dialog) window.places.ids[0] else null,
        }, &.{ "clipboard", "layer", "mac" });
        const surface: Surface = .init(&window.server, which, window.places.scale_120, &asked);
        window.surfaces[which.index()] = surface;
        window.places.ids[which.index()] = surface.id;
        const opened = &window.surfaces[which.index()].?;
        // Without a desktop nobody draws it.
        if (!window.desktop.is_there) opened.state.has_title_bar = false;
        window.pointer.listen(surface.id);
        window.show_shape(surface.id);
        if (window.server.frames) |frames| {
            const frame_complete = 1 << 1;
            window.server.send(&wire.PresentInput{
                .head = .{ .major = frames.major, .minor = 3 },
                .id = window.server.new_id(),
                .window = surface.id,
                .mask = frame_complete,
            }, "");
        }
        opened.is_new = which == .main;
        if (!opened.is_new) opened.show();
    }

    fn wait_shown(window: *X11Window, which: WindowIndex) !void {
        const surface = &window.surfaces[which.index()].?;
        const due_ns = now_ns() + shown_ns_max;
        while (!surface.is_shown and now_ns() < due_ns) {
            window.server.flush();
            try window.hear();
            if (surface.is_shown) break;
            var list: PollList = .{};
            _ = list.add(window.descriptor(), .read);
            list.wake_by(due_ns);
            list.wait(null);
        }
        // The graphics card asks for it through another connection, so it has to be there.
        window.server.sync();
        try window.hear();
    }

    /// Whether somebody manages the windows, and whether it says what it puts around them.
    fn learn_desktop(window: *X11Window) void {
        const server = &window.server;
        const root = server.screen.root;
        window.desktop = .{};
        const check = server.atom(._NET_SUPPORTING_WM_CHECK);
        if (server.get_property(root, check, 4, .keep)) |property| {
            defer property.deinit();
            window.desktop.is_there = property.number(0) != null;
        }
        const names_bytes_max = 4 << 10;
        const supported = server.atom(._NET_SUPPORTED);
        if (server.get_property(root, supported, names_bytes_max, .keep)) |property| {
            defer property.deinit();
            window.desktop.tells_frame = property.has(server.atom(._NET_FRAME_EXTENTS));
        }
    }

    pub fn deinit(window: *X11Window) void {
        for (&window.popups) |*popups| popups.deinit(&window.server);
        var index: usize = windows_max;
        while (index > 0) {
            index -= 1;
            if (window.surfaces[index]) |*surface| surface.deinit();
        }
        window.cursors.deinit();
        if (window.keyboard) |*keyboard| keyboard.deinit();
        window.server.library.xcb_disconnect(window.drawing);
        window.server.close();
        window.* = undefined;
    }

    /// To copy and paste. The window must not move afterwards.
    pub fn clipboard_access(window: *X11Window) Clipboard {
        return if (window.clipboard) |*clipboard| clipboard.access() else .none(window.queue);
    }

    pub fn handles_of(window: *const X11Window, which: WindowIndex) Handles {
        const id = window.surfaces[which.index()].?.id;
        return .{
            .display = window.drawing,
            .surface = @ptrFromInt(id),
            .x11_visual = window.server.screen.visual,
        };
    }

    pub fn geometry_of(window: *const X11Window, which: WindowIndex) Geometry {
        return window.surfaces[which.index()].?.geometry();
    }

    fn descriptor(window: *const X11Window) std.c.fd_t {
        return window.server.library.xcb_get_file_descriptor(window.server.connection);
    }

    /// Returns once something arrives from anywhere, or when the patience ends.
    pub fn wait(window: *X11Window, patience: Patience) !void {
        try window.show_new();
        window.around.deliver(now_ns(), window.queue);
        // What is here already may have been read together with an answer, and then nothing else
        // would wake it up.
        try window.hear();
        if (window.queue.count > 0) return;
        window.server.flush();
        var list: PollList = .{};
        _ = list.add(window.descriptor(), .read);
        if (window.clipboard) |*clipboard| clipboard.prepare_wait(&list);
        for (window.surfaces) |slot| if (slot) |surface| {
            if (surface.frames.due_ns) |due_ns| list.wake_by(due_ns);
        };
        const timeout_ms = patience.prepare_wait(&list, window.queue);
        list.wait(if (window.queue.count > 0 or window.is_behind()) 0 else timeout_ms);
        try window.hear();
        if (window.clipboard) |*clipboard| clipboard.after_wait();
        window.end_frames();
        window.server.flush();
        window.around.deliver(now_ns(), window.queue);
        try patience.after_wait(&list, window.queue);
    }

    /// All that the server said until now.
    pub fn hear(window: *X11Window) !void {
        if (!try window.hear_events()) return;
        // Asking where a window is may read what comes after, and nothing else would tell of it.
        // It is asked again in the next turn: while a window moves there is always more.
        try window.hear_waiting();
        for (&window.surfaces) |*slot| if (slot.*) |*surface| {
            if (surface.is_shown and !surface.origin_is_old) window.tell_geometry(surface);
        };
    }

    fn hear_waiting(window: *X11Window) !void {
        while (window.server.next_event()) |raw| {
            defer std.c.free(raw);
            try window.hear_one(.{ .raw = raw });
        }
        window.pointer.catch_up();
    }

    /// Whether the server has to be asked again.
    fn is_behind(window: *const X11Window) bool {
        if (window.keyboard) |keyboard| if (keyboard.is_old) return true;
        for (window.surfaces) |slot| if (slot) |surface| {
            if (surface.is_shown and surface.origin_is_old) return true;
        };
        return false;
    }

    /// Whether the server was asked something after the last one.
    fn hear_events(window: *X11Window) !bool {
        var has_asked = false;
        try window.hear_waiting();
        if (window.server.is_lost()) return error.ConnectionLost;
        if (window.keyboard) |*keyboard| has_asked = try keyboard.refresh();
        // What the driver was told and nobody wants.
        while (window.server.library.xcb_poll_for_queued_event(window.drawing)) |raw| {
            std.c.free(raw);
        }
        // Many steps of a window that moves are one here.
        for (&window.surfaces) |*slot| {
            const surface = &(slot.* orelse continue);
            if (!surface.is_shown) continue;
            const has_moved = surface.origin_is_old;
            has_asked = has_asked or has_moved;
            surface.learn_place(&window.screens);
            const popups = &window.popups[surface.index.index()];
            if (has_moved) popups.follow(window.parent(surface.index));
            window.tell_geometry(surface);
        }
        return has_asked;
    }

    fn tell_geometry(window: *X11Window, surface: *Surface) void {
        const news = surface.news() orelse return;
        window.push(surface.index, .{ .geometry = news });
    }

    fn push(window: *X11Window, which: WindowIndex, event: Event) void {
        window.queue.push_in(now_ns(), which, event);
    }

    fn surface_of(window: *X11Window, id: u32) ?*Surface {
        const which = window.places.index_of(id) orelse return null;
        return &window.surfaces[which.index()].?;
    }

    fn hear_one(window: *X11Window, event: wire.View) !void {
        const server = &window.server;
        switch (event.kind()) {
            // Something was asked of a window that is gone, which is nearly always one of another
            // program. Nothing depends on it.
            0 => {},
            2, 3 => try window.hear_key(event),
            9, 10 => window.hear_focus(event),
            // Part of it was lost, and it is drawn whole with the last of these.
            12 => if (event.read(u16, 16) == 0) {
                const surface = window.surface_of(event.read(u32, 4)) orelse return;
                if (surface.told) |told| window.push(surface.index, .{ .geometry = told });
            },
            17 => {
                const id = event.read(u32, 8);
                if (window.clipboard) |*clipboard| clipboard.drag.source_closed(id);
                const surface = window.surface_of(id) orelse return;
                window.push(surface.index, .close_requested);
            },
            19 => {
                const surface = window.surface_of(event.read(u32, 8)) orelse return;
                surface.is_shown = true;
                surface.origin_is_old = true;
                window.take_focus(surface);
            },
            22 => {
                const surface = window.surface_of(event.read(u32, 8)) orelse return;
                const size = event.read([2]u16, 20);
                surface.pixels = .{ .width = @max(1, size[0]), .height = @max(1, size[1]) };
                surface.origin_is_old = true;
            },
            28 => window.hear_property(event),
            29 => if (window.clipboard) |*clipboard| clipboard.lost(event),
            30 => if (window.clipboard) |*clipboard| clipboard.asked(event),
            31 => if (window.clipboard) |*clipboard| clipboard.arrived(event),
            33 => window.hear_message(event),
            35 => window.hear_long(event),
            else => |kind| {
                if (kind == server.keyboard.event_first) {
                    if (window.keyboard) |*keyboard| keyboard.hear(event);
                    return;
                }
                const screens = server.screens orelse return;
                if (kind == screens.event_first or kind == screens.event_first + 1) {
                    window.learn_screens();
                }
            },
        }
    }

    fn hear_key(window: *X11Window, event: wire.View) !void {
        const keyboard = if (window.keyboard) |*some| some else return;
        _ = try keyboard.refresh();
        const key_press = 2;
        window.pointer.time = event.read(u32, 4);
        if (event.kind() == key_press) {
            if (window.clipboard) |*clipboard| if (clipboard.drag.has_pointer()) {
                // The app hears nothing of the key that ends it.
                if (keyboard.is_escape(event.detail())) return clipboard.drag.give_up();
            };
            keyboard.press(event.detail());
        } else keyboard.release(event.detail());
    }

    fn hear_focus(window: *X11Window, event: wire.View) void {
        const which = window.places.index_of(event.read(u32, 4)) orelse return;
        const keyboard = if (window.keyboard) |*some| some else null;
        const mode = event.read(u8, 8);
        const by_grab = 1;
        const by_ungrab = 2;
        // Somebody has the keyboard for a moment, as when a shortcut of the desktop is pressed.
        if (mode == by_grab or mode == by_ungrab) return;
        const under_pointer = 5;
        const to_inside = 2;
        if (event.detail() == under_pointer or event.detail() == to_inside) return;
        const focus_in = 9;
        if (event.kind() == focus_in) {
            if (window.surfaces[which.index()]) |*surface| window.note_focus(surface);
            window.push(which, .{ .input = .focus_gained });
            const some = keyboard orelse return;
            some.learn_held();
            return some.tell_held();
        }
        if (window.focused == which) window.focused = null;
        // When it goes to another window of the app, that one may have it already.
        if (window.queue.state.focus_window != which) return;
        if (keyboard) |some| some.keymap.cancel();
        window.push(which, .{ .input = .focus_lost });
    }

    fn hear_property(window: *X11Window, event: wire.View) void {
        const server = &window.server;
        const id = event.read(u32, 4);
        const name = event.read(u32, 8);
        if (window.clipboard) |*clipboard| clipboard.property_changed(event);
        if (id == server.screen.root) {
            if (name == known.resource_manager) window.learn_screens();
            if (name == server.atom(._NET_SUPPORTING_WM_CHECK)) window.learn_desktop();
            return;
        }
        const surface = window.surface_of(id) orelse return;
        if (name == server.atom(._NET_WM_STATE)) surface.learn_state();
        if (name == server.atom(._NET_FRAME_EXTENTS)) {
            surface.learn_frame(window.desktop.tells_frame);
        }
    }

    /// The size of a unit is one for all the screens, and may change with them.
    fn learn_screens(window: *X11Window) void {
        window.screens.learn(&window.server, &window.around);
        window.places.scale_120 = window.screens.scale_120;
        for (&window.surfaces) |*slot| if (slot.*) |*surface| {
            surface.set_scale(window.screens.scale_120);
            surface.origin_is_old = true;
        };
    }

    fn hear_message(window: *X11Window, event: wire.View) void {
        const server = &window.server;
        if (window.clipboard) |*clipboard| if (clipboard.drag.hear(event)) return;
        if (event.read(u32, 8) != server.atom(.WM_PROTOCOLS)) return;
        const what = event.read(u32, 12);
        if (what == server.atom(.WM_DELETE_WINDOW)) {
            const which = window.places.index_of(event.read(u32, 4)) orelse return;
            return window.push(which, .close_requested);
        }
        if (what != server.atom(._NET_WM_PING)) return;
        // The desktop asks whether the app hung. It hears the same words back.
        const root = server.screen.root;
        server.tell(root, root, .WM_PROTOCOLS, event.read([5]u32, 12));
    }

    fn hear_long(window: *X11Window, event: wire.View) void {
        const server = &window.server;
        if (event.detail() == server.input.major) return window.hear_pointer(event);
        const frames = server.frames orelse return;
        const of_message = 1;
        if (event.detail() != frames.major or event.read(u8, 10) != of_message) return;
        const surface = window.surface_of(event.read(u32, 16)) orelse return;
        if (event.read(u32, 20) == surface.frame) window.push(surface.index, .frame_taken);
    }

    /// Without a desktop nobody else gives the keyboard to a window that is shown or pressed.
    fn take_focus(window: *X11Window, surface: *Surface) void {
        if (window.desktop.is_there) return;
        window.note_focus(surface);
        const now = 0;
        const to_parent = 2;
        window.server.send(&wire.Two{
            .head = .{ .major = 42, .minor = to_parent },
            .first = surface.id,
            .second = now,
        }, "");
    }

    fn note_focus(window: *X11Window, surface: *Surface) void {
        window.focus_count += 1;
        surface.focus_turn = window.focus_count;
        window.focused = surface.index;
    }

    /// The server gives the keyboard to nobody when who had it is gone. The one before has it.
    fn give_focus_back(window: *X11Window) void {
        var last: ?*Surface = null;
        for (&window.surfaces) |*slot| {
            const surface = &(slot.* orelse continue);
            if (surface.is_away or surface.focus_turn == 0) continue;
            if (last == null or surface.focus_turn > last.?.focus_turn) last = surface;
        }
        if (last) |surface| window.take_focus(surface);
    }

    /// The window is about to go from the screen. Returns whether it had the keyboard.
    fn leave(window: *X11Window, which: WindowIndex) bool {
        const id = window.places.ids[which.index()] orelse return false;
        if (window.carry) |carry| if (carry.window == which) {
            window.carry = null;
        };
        if (window.clipboard) |*clipboard| clipboard.drag.forget(id);
        return window.focused == which;
    }

    fn hear_pointer(window: *X11Window, event: wire.View) void {
        const pointer = &window.pointer;
        const kind = event.read(u16, 8);
        const button_press = 4;
        const touch_begin = 18;
        const touch_end = 20;
        if (kind == button_press or kind == touch_begin) {
            if (window.surface_of(event.read(u32, 24))) |surface| window.take_focus(surface);
        }
        const device_changed = 1;
        if (kind == device_changed) return pointer.hear(event, .main, 1, .{ .x = 0, .y = 0 });
        const id = event.read(u32, 24);
        // The fingers are not of who drags with the mouse.
        const is_mouse = kind < touch_begin or kind > touch_end;
        if (window.clipboard) |*clipboard| if (is_mouse and clipboard.drag.has_pointer()) {
            const button_release = 5;
            const motion = 6;
            const at = [2]f32{ event.fixed(32), event.fixed(36) };
            const time = event.read(u32, 12);
            if (kind == motion) clipboard.drag.pointer_moved(at, time);
            if (kind != button_release) return;
            // Each step of a wheel is also a button that goes down and up.
            const button = event.read(u32, 16);
            if (pointer.held) |began| if (button != began) return;
            clipboard.drag.let_go(time);
            pointer.let_go();
            return;
        };
        if (window.carry) |*carry| if (!is_mouse and event.read(u32, 16) == carry.finger) {
            const surface = &window.surfaces[carry.window.index()].?;
            surface.go_to(carry.place_at(.{ event.fixed(32), event.fixed(36) }));
            if (kind == touch_end) window.carry = null;
            return;
        };
        const scale = window.places.scale();
        if (window.places.index_of(id)) |which| {
            return pointer.hear(event, which, scale, .{ .x = 0, .y = 0 });
        }
        for (&window.popups, 0..) |*popups, index| {
            const offset = popups.offset_of(id) orelse continue;
            return pointer.hear(event, .of(index), scale, offset);
        }
    }

    /// Asks when the screen takes the frame that is about to be shown.
    pub fn prepare_commit(window: *X11Window, which: WindowIndex, _: Size) !void {
        const surface = &window.surfaces[which.index()].?;
        surface.frame +%= 1;
        const frames = window.server.frames orelse {
            surface.frames.commit(now_ns(), frame_ns);
            return;
        };
        window.server.send(&wire.NotifyFrame{
            .head = .{ .major = frames.major, .minor = 2 },
            .window = surface.id,
            .serial = surface.frame,
        }, "");
        window.server.flush();
    }

    /// In a server that does not say when a frame is taken.
    fn end_frames(window: *X11Window) void {
        const now = now_ns();
        for (&window.surfaces) |*slot| {
            const surface = &(slot.* orelse continue);
            if (surface.frames.end(now)) window.push(surface.index, .frame_taken);
        }
    }

    fn parent(window: *const X11Window, which: WindowIndex) X11Popups.Parent {
        const surface = &window.surfaces[which.index()].?;
        return .{
            .server = &window.server,
            .pointer = &window.pointer,
            .window = surface.id,
            .origin = surface.origin,
            .scale_120 = surface.scale_120,
            .screen = if (surface.state.display) |index| window.screens.places[index] else null,
        };
    }

    /// One popup in each box, in order, and none after them. Their corners are round, so without
    /// somebody who mixes what is behind they are drawn in the window.
    pub fn show_popups(window: *X11Window, which: WindowIndex, boxes: []const PopupBox) !void {
        const server = &window.server;
        const popups = &window.popups[which.index()];
        if (boxes.len > 0 and !popups.is_any_open()) {
            if (server.screen.clear_visual == null) return;
            if (server.owner_of(server.atom(._NET_WM_CM_S0)) == 0) return;
        }
        popups.show(window.parent(which), boxes);
        server.flush();
    }

    pub fn popup_state(window: *const X11Window, which: WindowIndex, index: u32) PopupState {
        return window.popups[which.index()].state(index);
    }

    /// Off the screen and out of the lists of the desktop, and still open, until `raise`.
    pub fn hide_window(window: *X11Window, which: WindowIndex) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        if (surface.is_away) return;
        window.popups[which.index()].show(window.parent(which), &.{});
        const had_focus = window.leave(which);
        surface.hide();
        if (had_focus) window.give_focus_back();
        window.push(which, .frame_taken);
        window.server.flush();
    }

    /// Not one that the app hid, or that the desktop minimized: nobody sees it.
    pub fn takes_frames(window: *const X11Window, which: WindowIndex) bool {
        const surface = if (window.surfaces[which.index()]) |*some| some else return false;
        return !surface.is_away and !surface.state.is_hidden;
    }

    pub fn raise(window: *X11Window, which: WindowIndex, word: [:0]const u8) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        if (surface.is_away) {
            surface.come_back();
            if (surface.news()) |news| window.push(which, .{ .geometry = news });
        }
        surface.raise(word, window.pointer.time orelse 0);
    }

    /// What the app asks for one of its windows.
    pub fn control(window: *X11Window, which: WindowIndex, command: stdx.WindowCommand) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        switch (command) {
            .close => window.push(which, .close_requested),
            .take_drop => |kind| {
                if (window.clipboard) |*clipboard| clipboard.drag.accept(which, kind);
            },
            .title => |title| surface.set_title(title),
            .size => |size| surface.resize(size),
            .size_min => |size| surface.set_size_min(size),
            .takes_input => |is_on| window.server.take_input(surface.id, is_on),
            .icon => |icon| {
                if (!icon.is_right()) return stdx.log.warn("an icon of a wrong size", .{});
                surface.set_icon(icon);
            },
            .backdrop => |backdrop| surface.blur(backdrop == .blurred),
            .display => |display| {
                surface.display = display;
                if (surface.state.is_full_screen) surface.fill_screen(true, &window.screens);
            },
            .minimize, .hide => surface.minimize(),
            .maximize => |is_on| if (surface.is_away or surface.is_new) {
                // No desktop listens to one that is hidden. It is told when it comes back.
                surface.state.is_maximized = is_on;
                surface.take_size_later();
            } else surface.maximize(is_on),
            .full_screen => |is_on| if (surface.is_away or surface.is_new) {
                surface.state.is_full_screen = is_on;
                surface.take_size_later();
            } else surface.fill_screen(is_on, &window.screens),
            .move => window.pull(surface, null),
            .pull => |edge| window.pull(surface, edge),
            .show_menu => |at| {
                window.pointer.give_away();
                surface.show_menu(at, window.pointer.device);
            },
            .ask_attention => surface.ask_attention(),
            .ring_bell => window.server.send(&wire.Head{ .major = 104 }, ""),
            .stay_awake => |is_on| surface.stay_awake(is_on),
            // Of Wayland or of a Mac.
            .layer, .edited, .system_scheme, .system_buttons, .show_symbols, .tab => {},
        }
        window.server.flush();
    }

    fn pull(window: *X11Window, surface: *Surface, edge: ?stdx.WindowEdge) void {
        const button = window.pointer.held orelse return window.carry_with_finger(surface, edge);
        const at = window.pointer.at_root;
        window.pointer.give_away();
        surface.pull(edge, at, button);
    }

    fn carry_with_finger(window: *X11Window, surface: *Surface, edge: ?stdx.WindowEdge) void {
        // The place of a large one is of the desktop, and a dialog has the size that it has.
        if (surface.state.is_maximized or surface.state.is_full_screen) return;
        if (surface.is_fixed and edge != null) return;
        const finger = window.pointer.take_finger() orelse return;
        const is_old = surface.origin_is_old;
        surface.learn_place(&window.screens);
        // Its popups have not followed it yet, and do when it is asked again.
        surface.origin_is_old = is_old;
        window.carry = .{
            .finger = finger,
            .window = surface.index,
            .edge = edge,
            .from = window.pointer.finger_at,
            .origin = surface.origin,
            .size = surface.pixels,
            .size_min = surface.pixels_min(),
        };
    }

    pub fn name_of(window: *const X11Window, which: WindowIndex) []const u8 {
        const surface = if (window.surfaces[which.index()]) |*some| some else return "";
        return surface.name[0..surface.name_size];
    }

    /// The shape of the pointer over what is under it now.
    pub fn tell_pointer(window: *X11Window, shape: stdx.PointerShape) void {
        if (window.shape == shape) return;
        window.shape = shape;
        for (window.places.ids) |id| if (id) |some| window.show_shape(some);
        for (window.popups) |popups| {
            for (popups.slots) |slot| if (slot.id) |id| window.show_shape(id);
        }
        window.server.flush();
    }

    fn show_shape(window: *X11Window, id: u32) void {
        const cursor = window.cursors.get(window.shape);
        const cursor_mask = 1 << 14;
        window.server.send(&wire.Change{
            .head = .{ .major = 2 },
            .id = id,
            .mask = cursor_mask,
        }, std.mem.asBytes(&cursor));
    }
};
