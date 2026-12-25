//! The keyboard of a server of X11. What a key means comes from the same `Keymap` as in Wayland.
//! The server repeats the keys, and says it with another press.

const std = @import("std");
const c = @import("libraries");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const EventQueue = @import("../event.zig").EventQueue;
const Input = @import("../input.zig").Input;
const Key = @import("../input.zig").Key;
const KeyText = @import("../input.zig").KeyText;
const KeyboardLibrary = @import("library.zig").KeyboardLibrary;
const Keymap = @import("../keymap.zig").Keymap;
const Meaning = @import("../keymap.zig").Meaning;
const Server = @import("server.zig").Server;
const Surroundings = @import("../surroundings.zig").Surroundings;
const now_ns = @import("../clock.zig").now_ns;

/// X11 left the first ones out.
const code_first = 8;

pub const X11Keyboard = struct {
    server: *const Server,
    library: KeyboardLibrary,
    queue: *EventQueue,
    around: *Surroundings,
    keymap: Keymap,
    /// The last one that was pressed, if it repeats. One that begins an accent does not.
    repeats: ?Key = null,

    /// The news of the keyboard: another one, another layout, and what is held.
    const news = 1 | 2 | 4;
    /// The server never says that a key went up while it repeats it.
    const only_real_releases = 1;

    pub fn init(
        server: *const Server,
        library: KeyboardLibrary,
        queue: *EventQueue,
        around: *Surroundings,
    ) !X11Keyboard {
        const set_up = library.xkb_x11_setup_xkb_extension;
        if (set_up(server.connection, 1, 0, 0, null, null, null, null) == 0) {
            return error.DesktopMissing;
        }
        const major = server.keyboard.major;
        server.send(&wire.KeyboardEvents{
            .head = .{ .major = major, .minor = 1 },
            .which = news,
            .all = news,
        }, "");
        if (server.ask(&wire.KeyboardFlags{
            .head = .{ .major = major, .minor = 21 },
            .change = only_real_releases,
            .value = only_real_releases,
        }, "")) |answer| answer.deinit();
        var keyboard: X11Keyboard = .{
            .server = server,
            .library = library,
            .queue = queue,
            .around = around,
            .keymap = try .init(Keymap.locale_of_user()),
        };
        errdefer keyboard.deinit();
        try keyboard.load();
        return keyboard;
    }

    pub fn deinit(keyboard: *X11Keyboard) void {
        keyboard.keymap.deinit();
        keyboard.* = undefined;
    }

    /// The layout of the server, as the text that a compositor would send.
    fn load(keyboard: *X11Keyboard) !void {
        const library = &keyboard.library;
        const connection = keyboard.server.connection;
        const device = library.xkb_x11_get_core_keyboard_device_id(connection);
        const from_device = library.xkb_x11_keymap_new_from_device;
        const found = if (device < 0)
            null
        else
            from_device(keyboard.keymap.context, connection, device, 0);
        const keymap: *c.xkb_keymap = @ptrCast(found orelse {
            stdx.log.warn("the desktop has a keyboard that is broken", .{});
            return;
        });
        defer c.xkb_keymap_unref(keymap);
        const text = c.xkb_keymap_get_as_string(keymap, c.XKB_KEYMAP_FORMAT_TEXT_V1) orelse {
            return error.OutOfMemory;
        };
        defer std.c.free(text);
        keyboard.keymap.load(std.mem.span(text)) catch |failure| switch (failure) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BrokenKeymap => stdx.log.warn("the desktop has a keyboard that is broken", .{}),
        };
        keyboard.learn_held();
    }

    /// While another window had the focus nothing was heard.
    pub fn learn_held(keyboard: *X11Keyboard) void {
        const answer = keyboard.server.ask(&wire.Pair{
            .head = .{ .major = keyboard.server.keyboard.major, .minor = 4 },
            .first = wire.KeyboardEvents.core_keyboard,
        }, "") orelse return;
        defer answer.deinit();
        keyboard.set_held(.{
            .depressed = answer.read(u8, 9),
            .latched = answer.read(u8, 10),
            .locked = answer.read(u8, 11),
            .group = answer.read(u8, 12),
        });
    }

    fn set_held(keyboard: *X11Keyboard, held: anytype) void {
        keyboard.keymap.set_modifiers(.{
            .depressed = held.depressed,
            .latched = held.latched,
            .locked = held.locked,
            .group = held.group,
        });
        keyboard.around.set_layout(keyboard.keymap.layout_name());
    }

    /// The queue keeps it only when it is news, and only with the focus.
    pub fn tell_held(keyboard: *X11Keyboard) void {
        keyboard.push(.{ .modifiers_changed = keyboard.keymap.held() });
        keyboard.push(.{ .caps_lock_changed = keyboard.keymap.has_caps_lock() });
    }

    /// An event of the extension of the keyboard.
    pub fn hear(keyboard: *X11Keyboard, event: wire.View) !void {
        switch (event.detail()) {
            // Many of them come together, and each one has all of it.
            0, 1 => {
                try keyboard.load();
                keyboard.tell_held();
            },
            2 => {
                keyboard.set_held(.{
                    .depressed = event.read(u8, 10),
                    .latched = event.read(u8, 11),
                    .locked = event.read(u8, 12),
                    .group = event.read(u8, 13),
                });
                keyboard.tell_held();
            },
            else => {},
        }
    }

    pub fn press(keyboard: *X11Keyboard, code: u8) void {
        const key = key_of(code) orelse return;
        const state = &keyboard.queue.state;
        if (!state.focused) return;
        if (state.holds_key(key)) {
            if (keyboard.repeats != key) return;
            return keyboard.tell(key, keyboard.keymap.repeat(key), .again);
        }
        const meaning = keyboard.keymap.press(key);
        keyboard.tell(key, meaning, .first);
        keyboard.repeats = if (meaning.repeats) key else null;
        // It was lost, and with it whatever was being composed.
        if (!state.holds_key(key)) keyboard.keymap.cancel();
    }

    pub fn release(keyboard: *X11Keyboard, code: u8) void {
        keyboard.push(.{ .key_released = key_of(code) orelse return });
    }

    /// A long text goes in several events. Only the first one can be a shortcut.
    fn tell(keyboard: *X11Keyboard, key: Key, meaning: Meaning, time: enum { first, again }) void {
        var rest = meaning.text;
        const first = KeyText.take(&rest);
        keyboard.push(switch (time) {
            .first => .{ .key_pressed = .{ .key = key, .stroke = meaning.stroke, .text = first } },
            .again => .{ .key_repeated = .{ .key = key, .stroke = meaning.stroke, .text = first } },
        });
        while (rest.len > 0) {
            keyboard.push(.{ .key_repeated = .{ .key = key, .text = KeyText.take(&rest) } });
        }
    }

    fn push(keyboard: *X11Keyboard, input: Input) void {
        const queue = keyboard.queue;
        queue.push_in(now_ns(), queue.state.focus_window, .{ .input = input });
    }
};

/// The number that the kernel gives it. Null for one that no server sends.
pub fn key_of(code: u8) ?Key {
    return if (code < code_first) null else @fromBackingInt(code - code_first);
}

test "x11: the keys have the numbers of the kernel" {
    try std.testing.expectEqual(null, key_of(7));
    try std.testing.expectEqual(30, @backingInt(key_of(38).?));
}
