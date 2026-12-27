//! The keyboard of a Wayland window. What a key means comes from `Keymap` and when it repeats from
//! `KeyRepeat`. Here both meet what the compositor says. The queue decides what makes sense.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const EventQueue = @import("event.zig").EventQueue;
const Input = @import("input.zig").Input;
const Key = @import("input.zig").Key;
const KeyRepeat = @import("key_repeat.zig").KeyRepeat;
const KeyText = @import("input.zig").KeyText;
const Keymap = @import("keymap.zig").Keymap;
const Meaning = @import("keymap.zig").Meaning;
const PollList = @import("poll_list.zig").PollList;
const Surroundings = @import("surroundings.zig").Surroundings;
const now_ns = @import("clock.zig").now_ns;
const Over = @import("popups.zig").Over;
const Shows = @import("popups.zig").Shows;
const wl = wayland.client.wl;

pub const Keyboard = struct {
    queue: *EventQueue,
    /// The last thing that the user did. Copying needs to prove that it was asked for.
    serial: *?u32,
    keyboard: ?*wl.Keyboard = null,
    /// Made with the first keyboard, and kept if it is unplugged: the table of dead keys is long.
    keymap: ?Keymap = null,
    repeat: KeyRepeat = .{},
    /// How many times the user went to another window. The clipboard asks.
    leave_count: u32 = 0,
    /// Where the name of the layout is told, if anybody wants it.
    around: ?*Surroundings = null,
    /// The surface of each window of the app, to tell which one gets the focus (ADR 0041).
    shows: ?*const Shows = null,
    /// Set by a callback, which cannot return an error.
    out_of_memory: bool = false,

    pub fn deinit(keyboard: *Keyboard) void {
        keyboard.unplug();
        if (keyboard.keymap) |*keymap| keymap.deinit();
        keyboard.* = undefined;
    }

    /// In place, because Wayland keeps a pointer to it.
    pub fn plug(keyboard: *Keyboard, seat: *wl.Seat) !void {
        if (keyboard.keyboard != null) return;
        if (keyboard.keymap == null) keyboard.keymap = try .init(Keymap.locale_of_user());
        keyboard.keyboard = try seat.getKeyboard();
        keyboard.keyboard.?.setListener(*Keyboard, on_keyboard, keyboard);
    }

    /// Nothing is held on a keyboard that is not there.
    pub fn unplug(keyboard: *Keyboard) void {
        if (keyboard.keyboard) |object| object.release();
        keyboard.keyboard = null;
        keyboard.repeat = .{};
        if (keyboard.keymap) |*keymap| keymap.unload();
    }

    /// Asks to be woken up for the next repetition, if a key is held.
    pub fn prepare_wait(keyboard: *const Keyboard, list: *PollList) void {
        const due_ns = keyboard.repeat.due_ns(&keyboard.queue.state) orelse return;
        list.wake_by(due_ns);
    }

    /// After hearing the compositor, because a release may have been on its way.
    pub fn after_wait(keyboard: *Keyboard) void {
        if (keyboard.repeat.waiting == null) return;
        const key = keyboard.repeat.take(&keyboard.queue.state, now_ns()) orelse return;
        const keymap = &(keyboard.keymap orelse return);
        tell(keyboard.queue, key, keymap.repeat(key), .again);
    }

    fn on_keyboard(_: *wl.Keyboard, event: wl.Keyboard.Event, keyboard: *Keyboard) void {
        const keymap = &keyboard.keymap.?;
        switch (event) {
            .keymap => |file| {
                defer _ = std.c.close(file.fd);
                keyboard.load(file.format, file.fd, file.size);
            },
            // What is already held was for another window, so it is not told, and never repeats.
            .enter => |enter| {
                keyboard.serial.* = enter.serial;
                // The app closed it while this was on its way.
                if (enter.surface == null and keyboard.shows != null) return;
                const window = Over.of(keyboard.shows, enter.surface).window;
                keyboard.queue.push_in(now_ns(), window, .{ .input = .focus_gained });
            },
            .leave => {
                keymap.cancel();
                keyboard.leave_count +%= 1;
                keyboard.push(.focus_lost);
            },
            .key => |key| {
                keyboard.serial.* = key.serial;
                const place: Key = @fromBackingInt(key.key);
                switch (key.state) {
                    .pressed => keyboard.press(place),
                    .released => keyboard.push(.{ .key_released = place }),
                    _ => {},
                }
            },
            .modifiers => |masks| {
                keymap.set_modifiers(.{
                    .depressed = masks.mods_depressed,
                    .latched = masks.mods_latched,
                    .locked = masks.mods_locked,
                    .group = masks.group,
                });
                // The queue keeps it only when it is news.
                keyboard.push(.{ .modifiers_changed = keymap.held() });
                keyboard.push(.{ .caps_lock_changed = keymap.has_caps_lock() });
                keyboard.tell_layout();
            },
            .repeat_info => |speed| keyboard.repeat.configure(speed.rate, speed.delay),
        }
    }

    fn load(keyboard: *Keyboard, format: wl.Keyboard.KeymapFormat, file: i32, size: u32) void {
        const keymap = &keyboard.keymap.?;
        if (format != .xkb_v1) return keymap.unload();
        keymap.load_file(file, size) catch |failure| switch (failure) {
            error.OutOfMemory => keyboard.out_of_memory = true,
            // The last good one stays, and the keys go on working.
            error.BrokenKeymap => stdx.log.warn("the desktop sent a keyboard that is broken", .{}),
        };
        keyboard.tell_layout();
    }

    fn tell_layout(keyboard: *Keyboard) void {
        const around = keyboard.around orelse return;
        around.set_layout(keyboard.keymap.?.layout_name());
    }

    fn press(keyboard: *Keyboard, key: Key) void {
        const state = &keyboard.queue.state;
        // Not for us, or already down. A dead key must not hear it either.
        if (!state.focused or state.holds_key(key)) return;
        const meaning = keyboard.keymap.?.press(key);
        tell(keyboard.queue, key, meaning, .first);
        keyboard.repeat.pressed(key, meaning.repeats, now_ns());
        // It was lost, and with it whatever was being composed.
        if (!state.holds_key(key)) keyboard.keymap.?.cancel();
    }

    /// Of the window that has the focus.
    fn push(keyboard: *Keyboard, input: Input) void {
        const queue = keyboard.queue;
        queue.push_in(now_ns(), queue.state.focus_window, .{ .input = input });
    }
};

/// A long text goes in several events. Only the first one can be a shortcut. All of them are of the
/// window that has the focus.
pub fn tell(queue: *EventQueue, key: Key, meaning: Meaning, time: enum { first, again }) void {
    var rest = meaning.text;
    const first = KeyText.take(&rest);
    push_focused(queue, switch (time) {
        .first => .{ .key_pressed = .{ .key = key, .stroke = meaning.stroke, .text = first } },
        .again => .{ .key_repeated = .{ .key = key, .stroke = meaning.stroke, .text = first } },
    });
    // Ends because each piece has at least one letter. After a loss the queue drops them.
    while (rest.len > 0) {
        push_focused(queue, .{ .key_repeated = .{ .key = key, .text = KeyText.take(&rest) } });
    }
}

pub fn push_focused(queue: *EventQueue, input: Input) void {
    queue.push_in(now_ns(), queue.state.focus_window, .{ .input = input });
}

test "keyboard: a text goes in pieces that never cut a letter" {
    const Case = struct { text: []const u8, pieces: []const []const u8 };
    for ([_]Case{
        .{ .text = "", .pieces = &.{""} },
        .{ .text = "0123456789abcdef", .pieces = &.{"0123456789abcdef"} },
        .{ .text = "0123456789abcdefg", .pieces = &.{ "0123456789abcdef", "g" } },
        .{ .text = "0123456789abcdeñ", .pieces = &.{ "0123456789abcde", "ñ" } },
        .{ .text = "0123456789abc🙂🙂", .pieces = &.{ "0123456789abc", "🙂🙂" } },
    }) |case| {
        var rest = case.text;
        for (case.pieces) |piece| {
            try std.testing.expectEqualStrings(piece, KeyText.take(&rest).slice());
        }
        try std.testing.expectEqual(0, rest.len);
    }
}
