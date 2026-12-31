//! The shortcuts of an app that are heard in any other, with the one way of the system that asks
//! the person for no permission. It speaks of places on the keyboard and not of letters, so the
//! place of each one is looked for in the layout that is in use, and again when that changes.
//!
//! The keys are taken for this app alone. Otherwise the system says yes also when another app has
//! them alone, and this one would wait for a press that never comes.

const std = @import("std");
const stdx = @import("stdx");
const MacDesktop = @import("desktop.zig").MacDesktop;
const ShortcutBooks = @import("../global_shortcuts.zig").ShortcutBooks;
const cf = @import("core_foundation.zig");
const keys = @import("keys.zig");
const objc = stdx.objc;
const post_wake = @import("window.zig").post_wake;
const send = objc.send;
const shared_application = @import("window.zig").shared_application;
const Id = objc.Id;
const count_max = stdx.GlobalShortcut.count_max;

const KeyId = extern struct { signature: u32, number: u32 };
const EventKind = extern struct { class: u32, kind: u32 };
const Event = *opaque {};
const Target = *opaque {};
/// What the system calls a shortcut that it gave.
pub const Taken = *opaque {};
pub const Listening = *opaque {};
const Hear = fn (?*anyopaque, Event, ?*anyopaque) callconv(.c) i32;

extern fn GetEventDispatcherTarget() callconv(.c) Target;
extern fn RegisterEventHotKey(u32, u32, KeyId, Target, u32, *?Taken) callconv(.c) i32;
extern fn UnregisterEventHotKey(Taken) callconv(.c) i32;
extern fn InstallEventHandler(
    Target,
    *const Hear,
    usize,
    *const EventKind,
    ?*anyopaque,
    *?Listening,
) callconv(.c) i32;
extern fn RemoveEventHandler(Listening) callconv(.c) i32;
extern fn GetEventParameter(
    Event,
    name: u32,
    kind: u32,
    given_kind: ?*u32,
    size: usize,
    given_size: ?*usize,
    room: *anyopaque,
) callconv(.c) i32;
extern fn CopySymbolicHotKeys(*?cf.Ref) callconv(.c) i32;
extern const kTISNotifySelectedKeyboardInputSourceChanged: Id;
extern const kTISPropertyInputSourceIsASCIICapable: cf.Ref;
extern fn TISCopyCurrentKeyboardLayoutInputSource() callconv(.c) ?cf.Ref;
/// Lent, as long as the source is there.
extern fn TISGetInputSourceProperty(source: cf.Ref, name: cf.Ref) callconv(.c) ?cf.Ref;
extern fn CGEventCreateKeyboardEvent(?cf.Ref, u16, u8) callconv(.c) ?cf.Ref;

const signature = std.mem.readInt(u32, "gpzi", .big);
const class_keyboard = std.mem.readInt(u32, "keyb", .big);
const kind_pressed: u32 = 5;
const parameter_direct = std.mem.readInt(u32, "----", .big);
const type_key_id = std.mem.readInt(u32, "hkid", .big);
const type_key_down: usize = 10;
const alone: u32 = 1;
/// `eventNotHandledErr`: whoever else listens hears it too.
const not_ours: i32 = -9874;
/// `NSNotificationSuspensionBehaviorDeliverImmediately`, also while another app is in use.
const at_once: usize = 4;

/// Where a key is, and what has to be held with it.
pub const Place = struct {
    code: u16,
    held: stdx.Modifiers,

    /// The bits of the system for what is held, which are not the ones of AppKit.
    fn bits(place: Place) u32 {
        const held = place.held;
        return @as(u32, @intFromBool(held.super)) << 8 | @as(u32, @intFromBool(held.shift)) << 9 |
            @as(u32, @intFromBool(held.alt)) << 11 | @as(u32, @intFromBool(held.ctrl)) << 12;
    }

    /// Whether this is what the list of the system says of the same key. For the ones that a small
    /// keyboard only has with the key `fn`, the system says that it is held too.
    fn is_held_as(place: Place, said: u32) bool {
        const rest = if (is_with_fn(place.code)) said & ~held_fn else said;
        return rest == place.bits();
    }
};

/// `kEventKeyModifierFnMask`.
const held_fn: u32 = 0x20000;

/// F1 to F20, the arrows, and the ones that go to the start, to the end, and by pages.
fn is_with_fn(code: u16) bool {
    return switch (code) {
        // F5, F6, F7, F3, F8, F9, F11, F13, F16, F14, F10, F12 and F15.
        96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113 => true,
        // Help, home, page up, the delete that goes forward, F4, end, F2, page down, F1, arrows.
        114...126 => true,
        // F17, F18, F19 and F20.
        64, 79, 80, 90 => true,
        else => false,
    };
}

/// What the system is asked for. A test puts its own, so that no key is taken.
pub const Calls = struct {
    /// Null when nobody can write it with this keyboard.
    find: *const fn (stdx.Stroke) ?Place = &find_place,
    /// Null when somebody else has it.
    take: *const fn (Place, number: u32, of_system: ?cf.Ref) ?Taken = &take_keys,
    let_go: *const fn (Taken) void = &let_keys_go,
    listen: *const fn (hearer: Id) ?Listening = &listen_to_keys,
    stop: *const fn (Listening) void = &stop_listening,
};

pub const MacGlobalShortcuts = struct {
    calls: Calls = .{},
    taken: [count_max]?Taken = @splat(null),
    listening: ?Listening = null,
    /// Who hears the layout change, and leads a press to the app. It stays for a late one when all
    /// this is gone.
    hearer: Id = null,
    /// How many times they were asked for, so that a late press of an old one is not of a new one.
    round: u8 = 0,
    /// The app asked for others, or the keys changed their places.
    is_late: bool = false,

    pub fn deinit(shortcuts: *MacGlobalShortcuts) void {
        shortcuts.let_all_go();
        if (shortcuts.listening) |listening| shortcuts.calls.stop(listening);
        if (shortcuts.hearer) |hearer| {
            send(void, layout_center(), "removeObserver:", .{hearer});
            objc.set_owner(hearer, null);
            objc.release(hearer);
        }
        shortcuts.* = undefined;
    }

    fn let_all_go(shortcuts: *MacGlobalShortcuts) void {
        for (&shortcuts.taken) |*slot| {
            shortcuts.calls.let_go(slot.* orelse continue);
            slot.* = null;
        }
    }

    /// Takes the ones of the books, once for each time that they change. In the first thread.
    pub fn take(shortcuts: *MacGlobalShortcuts, books: *ShortcutBooks) void {
        if (!shortcuts.is_late) return;
        shortcuts.is_late = false;
        shortcuts.let_all_go();
        shortcuts.round +%= 1;
        if (books.count == 0) return;
        if (!shortcuts.listen()) return books.answer_all(.missing);
        // Asked once for all of them.
        const of_system = list_of_system();
        defer if (of_system) |list| cf.CFRelease(list);
        for (books.asked(), shortcuts.taken[0..books.count], 0..) |one, *slot, index| {
            slot.* = shortcuts.take_one(one.stroke, shortcuts.number_of(index), of_system);
            if (slot.* == null) {
                books.answer(index, .refused, "");
                continue;
            }
            var room: [text_max]u8 = undefined;
            books.answer(index, .ready, write(one.stroke, &room));
        }
    }

    fn number_of(shortcuts: *const MacGlobalShortcuts, index: usize) u32 {
        return @as(u32, shortcuts.round) << 8 | @as(u32, @intCast(index));
    }

    fn take_one(
        shortcuts: *const MacGlobalShortcuts,
        stroke: stdx.Stroke,
        number: u32,
        of_system: ?cf.Ref,
    ) ?Taken {
        if (!leaves_writing(stroke)) return null;
        const place = shortcuts.calls.find(stroke) orelse return null;
        return shortcuts.calls.take(place, number, of_system);
    }

    fn listen(shortcuts: *MacGlobalShortcuts) bool {
        if (shortcuts.listening != null) return true;
        if (shortcuts.hearer == null) shortcuts.hear_layout();
        shortcuts.listening = shortcuts.calls.listen(shortcuts.hearer);
        return shortcuts.listening != null;
    }

    /// Whatever app has the focus. The other notice of the system about it only comes to the one
    /// that has it.
    fn hear_layout(shortcuts: *MacGlobalShortcuts) void {
        const class = objc.define("GpuziGlobalShortcuts", "NSObject", &.{
            .{ .name = "layoutChanged:", .types = "v@:@", .function = @ptrCast(&on_layout) },
        });
        shortcuts.hearer = send(Id, send(Id, class, "alloc", .{}), "init", .{});
        const add = "addObserver:selector:name:object:suspensionBehavior:";
        send(void, layout_center(), add, .{
            shortcuts.hearer,
            objc.selector("layoutChanged:"),
            kTISNotifySelectedKeyboardInputSourceChanged,
            @as(Id, null),
            at_once,
        });
    }

    /// Somebody pressed the one with this number.
    fn press(shortcuts: *const MacGlobalShortcuts, books: *ShortcutBooks, number: u32) bool {
        const index = number & 0xff;
        if (index >= books.count or number != shortcuts.number_of(index)) return false;
        if (shortcuts.taken[index] == null) return false;
        books.press(index);
        return true;
    }
};

/// Where every program hears that the person changed the layout.
fn layout_center() Id {
    return send(Id, objc.class("NSDistributedNotificationCenter"), "defaultCenter", .{});
}

/// A letter without anything held, or only with shift, would be taken from whoever writes in any
/// app.
fn leaves_writing(stroke: stdx.Stroke) bool {
    const held = stroke.modifiers;
    if (held.ctrl or held.alt or held.super) return true;
    const number = @backingInt(stroke.symbol);
    return number >= @backingInt(stdx.Symbol.f1) and number <= @backingInt(stdx.Symbol.f12);
}

/// The keys with numbers at the side write what others do too, and are not in every keyboard.
const pad_first = 65;
const pad_last = 92;

/// Asks what each key writes, as a window does with the one that is pressed, until one of them is
/// it.
fn find_place(stroke: stdx.Stroke) ?Place {
    const pool: objc.Pool = .start();
    defer pool.end();
    var with_shift = stroke.modifiers;
    with_shift.shift = true;
    // First without more than what it says. The plus of many keyboards needs shift, and the
    // shortcut does not say it.
    for ([_]stdx.Modifiers{ stroke.modifiers, with_shift }) |held| {
        for (0..128) |index| {
            const code: u16 = @intCast(index);
            if (code >= pad_first and code <= pad_last) continue;
            if (keys.key_of(code) == null) continue;
            const written = stroke_at(code, held) orelse continue;
            if (std.meta.eql(written, stroke)) return .{ .code = code, .held = held };
        }
    }
    return null;
}

fn stroke_at(code: u16, held: stdx.Modifiers) ?stdx.Stroke {
    // Made to be asked, and never sent to anybody.
    const pressed = CGEventCreateKeyboardEvent(null, code, 1) orelse return null;
    defer cf.CFRelease(pressed);
    const event = send(Id, objc.class("NSEvent"), "eventWithCGEvent:", .{pressed}) orelse
        return null;
    // Shift and the ones like it are something else, which writes nothing.
    if (send(usize, event, "type", .{}) != type_key_down) return null;
    return written_stroke(event, code, held);
}

/// The stroke of an event of a key, whose number the caller has.
pub fn written_stroke(event: Id, code: u16, held: stdx.Modifiers) ?stdx.Stroke {
    const own = given_with(event, .{ .shift = held.shift });
    const layout: keys.Layout = if (!has_latin())
        .other
    else if (!held.super)
        return keys.stroke_of(code, own, null, held)
    else if (is_moved_with_command()) .latin_moved else .latin;
    const command = given_with(event, .{ .shift = held.shift, .super = true });
    return keys.stroke_in(layout, code, own, command, held);
}

/// As in "Dvorak - QWERTY ⌘", whose letters are the ones of QWERTY while command is held.
fn is_moved_with_command() bool {
    const pressed = CGEventCreateKeyboardEvent(null, keys.code_of_c, 1) orelse return false;
    defer cf.CFRelease(pressed);
    const event = send(Id, objc.class("NSEvent"), "eventWithCGEvent:", .{pressed}) orelse
        return false;
    const own = given_with(event, .{});
    return !std.mem.eql(u8, own.alone, given_with(event, .{ .super = true }).alone);
}

fn given_with(event: Id, flags: keys.Flags) keys.Given {
    const apply = "charactersByApplyingModifiers:";
    var alone_flags = flags;
    alone_flags.shift = false;
    const without_shift: usize = @intCast(@as(u64, @bitCast(alone_flags)));
    const with_shift: usize = @intCast(@as(u64, @bitCast(flags)));
    return .{
        .alone = objc.bytes_of(send(Id, event, apply, .{without_shift})),
        .shifted = objc.bytes_of(send(Id, event, apply, .{with_shift})),
    };
}

/// Whether the layout in use has the letters of ASCII. Under an input method, that is the layout
/// that it writes with.
fn has_latin() bool {
    const layout = TISCopyCurrentKeyboardLayoutInputSource() orelse return true;
    defer cf.CFRelease(layout);
    const said = TISGetInputSourceProperty(layout, kTISPropertyInputSourceIsASCIICapable);
    return cf.CFBooleanGetValue(said orelse return true) != 0;
}

fn take_keys(place: Place, number: u32, of_system: ?cf.Ref) ?Taken {
    // The system says yes to one of its own, and goes on hearing it alone.
    if (of_system) |list| if (is_in(list, place)) return null;
    var taken: ?Taken = null;
    const id: KeyId = .{ .signature = signature, .number = number };
    const target = GetEventDispatcherTarget();
    const failure = RegisterEventHotKey(place.code, place.bits(), id, target, alone, &taken);
    return if (failure == 0) taken else null;
}

/// The keys that the person has for things of the system, such as looking for files.
fn list_of_system() ?cf.Ref {
    var all: ?cf.Ref = null;
    return if (CopySymbolicHotKeys(&all) == 0) all else null;
}

pub fn is_in(list: cf.Ref, place: Place) bool {
    // They are the same objects for the system, and this way there is one way to ask.
    const each: Id = @ptrCast(@constCast(list));
    for (0..send(usize, each, "count", .{})) |index| {
        const one = send(Id, each, "objectAtIndex:", .{index});
        const is_on = send(Id, one, "objectForKey:", .{objc.string("kHISymbolicHotKeyEnabled")});
        if (!objc.is_yes(send(objc.Bool, is_on, "boolValue", .{}))) continue;
        const code = send(Id, one, "objectForKey:", .{objc.string("kHISymbolicHotKeyCode")});
        if (send(c_uint, code, "unsignedIntValue", .{}) != place.code) continue;
        const held = send(Id, one, "objectForKey:", .{
            objc.string("kHISymbolicHotKeyModifiers"),
        });
        if (place.is_held_as(send(c_uint, held, "unsignedIntValue", .{}))) return true;
    }
    return false;
}

fn let_keys_go(taken: Taken) void {
    _ = UnregisterEventHotKey(taken);
}

fn listen_to_keys(hearer: Id) ?Listening {
    var listening: ?Listening = null;
    const kind: EventKind = .{ .class = class_keyboard, .kind = kind_pressed };
    // Also while a menu is open, when the events of the app wait.
    const target = GetEventDispatcherTarget();
    const failure = InstallEventHandler(target, &on_press, 1, &kind, hearer, &listening);
    return if (failure == 0) listening else null;
}

fn stop_listening(listening: Listening) void {
    _ = RemoveEventHandler(listening);
}

fn on_press(_: ?*anyopaque, event: Event, context: ?*anyopaque) callconv(.c) i32 {
    const desktop = objc.owner_of(MacDesktop, @ptrCast(context)) orelse return not_ours;
    var id: KeyId = undefined;
    const size = @sizeOf(KeyId);
    const name = parameter_direct;
    if (GetEventParameter(event, name, type_key_id, null, size, null, &id) != 0) return not_ours;
    if (id.signature != signature) return not_ours;
    if (!desktop.shortcuts.press(&desktop.books.shortcuts, id.number)) return not_ours;
    post_wake(shared_application());
    return 0;
}

fn on_layout(hearer: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.shortcuts.is_late = true;
    post_wake(shared_application());
}

const text_max = 64;

/// As the menus of a Mac write it, in the order that they do.
fn write(stroke: stdx.Stroke, room: *[text_max]u8) []const u8 {
    const pool: objc.Pool = .start();
    defer pool.end();
    var text: std.Io.Writer = .fixed(room);
    const held = stroke.modifiers;
    if (held.ctrl) text.writeAll("⌃") catch unreachable;
    if (held.alt) text.writeAll("⌥") catch unreachable;
    if (held.shift) text.writeAll("⇧") catch unreachable;
    if (held.super) text.writeAll("⌘") catch unreachable;
    const name = switch (stroke.symbol) {
        .backspace => "⌫",
        .tab => "⇥",
        .enter => "↩",
        .escape => "⎋",
        .delete => "⌦",
        .home => "↖",
        .end => "↘",
        .page_up => "⇞",
        .page_down => "⇟",
        .left => "←",
        .right => "→",
        .up => "↑",
        .down => "↓",
        else => name: {
            var written: [stdx.Stroke.text_max]u8 = undefined;
            const only: stdx.Stroke = .{ .symbol = stroke.symbol };
            // It was found in the keyboard, so it has one.
            const small = only.write(&written) orelse "";
            if (std.mem.eql(u8, small, "space")) break :name "Space";
            break :name objc.bytes_of(send(Id, objc.text_of(small), "uppercaseString", .{}));
        },
    };
    text.writeAll(name[0..@min(name.len, text_max - text.end)]) catch unreachable;
    return text.buffered();
}

const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

test "mac global shortcuts: every key is found where the keyboard has it" {
    var found_count: u32 = 0;
    for (0..128) |index| {
        const code: u16 = @intCast(index);
        if (keys.key_of(code) == null) continue;
        const pool: objc.Pool = .start();
        defer pool.end();
        const held: stdx.Modifiers = .{ .ctrl = true, .alt = true };
        const stroke = stroke_at(code, held) orelse continue;
        const place = find_place(stroke).?;
        // Another one may write the same, such as the ones at the side.
        try expect_equal(stroke, stroke_at(place.code, place.held).?);
        try expect(place.code < pad_first or place.code > pad_last);
        found_count += 1;
    }
    // The letters, the digits and the ones that no layout changes.
    try expect(found_count > 60);
    // No keyboard of a Mac has it.
    try expect_equal(null, find_place(.{ .symbol = @fromBackingInt(0x1008ff14) }));
}

test "mac global shortcuts: what is held, as the system counts it" {
    const place: Place = .{ .code = 0, .held = .{ .super = true } };
    try expect_equal(0x100, place.bits());
    try expect_equal(0x200, (Place{ .code = 0, .held = .{ .shift = true } }).bits());
    try expect_equal(0x800, (Place{ .code = 0, .held = .{ .alt = true } }).bits());
    try expect_equal(0x1000, (Place{ .code = 0, .held = .{ .ctrl = true } }).bits());
}

test "mac global shortcuts: nobody who writes loses a letter" {
    for ([_]struct { []const u8, bool }{
        .{ "a", false },
        .{ "shift+a", false },
        .{ "space", false },
        .{ "enter", false },
        .{ "f5", true },
        .{ "shift+f5", true },
        .{ "alt+space", true },
        .{ "ctrl+a", true },
        .{ "super+shift+a", true },
    }) |case| try expect_equal(case[1], leaves_writing(try .parse(case[0])));
}

test "mac global shortcuts: the keys as a menu writes them" {
    for ([_][2][]const u8{
        .{ "super+shift+alt+ctrl+n", "⌃⌥⇧⌘N" },
        .{ "alt+space", "⌥Space" },
        .{ "ctrl+ñ", "⌃Ñ" },
        .{ "f12", "F12" },
        .{ "super+page_down", "⌘⇟" },
        .{ "ctrl++", "⌃+" },
    }) |case| {
        var room: [text_max]u8 = undefined;
        try std.testing.expectEqualStrings(case[1], write(try .parse(case[0]), &room));
    }
}
