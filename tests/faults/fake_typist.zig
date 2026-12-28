//! Somebody who writes in the window of the fake compositor, and copies and pastes between it and
//! a second program, which is sometimes slow and sometimes hostile.
//!
//! It does one thing in each turn. `Typing` in `faults.zig` is the app that hears it.

const std = @import("std");
const system = &@import("fake_system.zig").system;
const fake_wayland = @import("fake_wayland.zig");
const Argument = fake_wayland.Argument;
const Proxy = fake_wayland.Proxy;
const find = fake_wayland.find;
const send = fake_wayland.send;

pub const Typist = struct {
    /// Whether it is there at all. Without it the mouse moves.
    writes: bool = false,
    /// Whether the compositor also sends layouts that are broken, before and after the good one.
    is_hostile: bool = false,
    turn: u32 = 0,
    /// What the app offers.
    copied: ?*Proxy = null,
    /// The end of a pipe where the app waits for a text.
    asked: ?std.c.fd_t = null,
    /// Grows with each key and button.
    serial: u32 = 5,
    /// The app copied something without naming the last thing that the user did.
    copied_without_proof: bool = false,
    /// The app asked for a name of the text that is not the best one.
    asked_for_less: bool = false,
    /// What was offered, with the names as they were said.
    offers: [offers_max]Offer = undefined,
    offers_used: u32 = 0,
    /// The app asked for a name that is not, byte by byte, one of those that were offered.
    asked_for_another: bool = false,
    /// What came out when the picture of the app was asked for, by its name and by one of a text.
    pictures_passed: u32 = 0,
    pictures_whole: u32 = 0,
    /// The app gave a pipe that fails instead of waiting. Simple programs would lose the rest.
    asked_in_a_hurry: bool = false,
    /// Pipes that are full, to ask for a text and never read it.
    full: [full_count][2]std.c.fd_t = undefined,
    full_used: u32 = 0,
    /// What came out of one of them, after what filled it.
    read_late: enum { not_read, nothing, something } = .not_read,
    method: Method = .{},
    drag: Drag = .{},

    /// One more than the app serves at once.
    const full_count = 9;
    const offers_max = 16;
};

const Offer = struct { object: *Proxy, kinds: []const [*:0]const u8 };

/// Files that go to the app, and others that come from it.
const Drag = struct {
    offered: ?*Proxy = null,
    serial: u32 = 77,
    is_accepted: bool = false,
    finished: u32 = 0,
    source: ?*Proxy = null,
    /// With the button that is held.
    started: u32 = 0,
    /// One, or many when what came out was something else.
    taken: u32 = 0,
};

/// What an input method knows of the app.
const Method = struct {
    commits: u32 = 0,
    /// Before they are committed, and after.
    wants: bool = false,
    is_enabled: bool = false,
    enabled_count: u32 = 0,
    /// Set again without another field.
    place_count: u32 = 0,
    place: [4]i32 = @splat(0),
    hint: u32 = 0,
    purpose: u32 = 0,
    /// What the first field said is a password that nobody may keep nor show.
    is_first_private: bool = false,
    /// The app said something while the window did not have the focus, or before enabling.
    spoke_to_nobody: bool = false,
    has_focus: bool = false,
};

pub var typist: Typist = .{};
/// The layouts as a compositor sends them: latam and ru. Made once, before any run.
pub var layouts: []const u8 = "";
/// How many turns there is something to do.
pub const turns = std.enums.values(Turn).len;

const key = struct {
    const acute = 26;
    const a = 30;
    const x = 45;
    const c = 46;
    const v = 47;
    /// The same with a picture.
    const d = 32;
    const b = 48;
};
const ctrl = 4;

const Turn = enum {
    plug,
    give_layout,
    enter,
    hold,
    wait_held,
    wait_held_more,
    release,
    rest,
    rest_more,
    accent,
    copy,
    paste_at_once,
    come_back,
    paste_own,
    own_arrives,
    own_arrives_later,
    select_and_click,
    copy_before_others,
    others_copy,
    paste_others,
    others_say_half,
    others_say_the_rest,
    others_arrive,
    paste_slow,
    others_are_slow,
    others_still_slow,
    offer_a_picture,
    paste_a_picture,
    paste_the_picture,
    the_picture_arrives,
    copy_a_picture,
    paste_own_picture,
    paste_it_as_a_text,
    pass_the_picture,
    offer_nothing,
    paste_nothing,
    drag_over,
    drag_files_over,
    drag_them_out_and_back,
    let_them_go,
    files_arrive,
    drag_out,
    others_take_them,
    copy_again,
    ask_and_not_read,
    copy_over,
    read_at_last,
    leave_and_come_back,
    paste_unannounced,
    others_say_more,
    others_arrive_again,
    tap_before_a_stall,
    release_after_it,
    hold_again,
    change_layout,
    wait_changed,
    unplug_held,
    rest_again,
    plug_again,
    come_back_held,
    copy_without_layout,
    method_comes,
    compose_at_first,
    compose,
    compose_the_same,
    choose,
    late_answer,
    compose_nonsense,
    write_a_lot,
    compose_again,
    method_leaves,
    answer_after_leaving,
};

/// Called by the compositor each time that it is heard.
pub fn act() void {
    const seat = find("wl_seat") orelse return;
    if (typist.turn >= turns) return;
    const turn = std.enums.values(Turn)[typist.turn];
    typist.turn += 1;
    switch (turn) {
        .plug, .plug_again => send(seat, 0, &.{.{ .number = 3 }}),
        .unplug_held => {
            send(seat, 0, &.{.{ .number = 0 }});
            system.is_key_held = false;
        },
        .select_and_click => {
            command(key.x);
            click_middle();
        },
        .others_copy, .offer_a_picture, .offer_nothing, .drag_over => offer(turn),
        .come_back, .leave_and_come_back => come_back(turn),
        .own_arrives, .own_arrives_later => pass_own(),
        .ask_and_not_read => ask_and_not_read(),
        .read_at_last => read_at_last(),
        .drag_files_over => drag_files_over(1),
        .drag_them_out_and_back => {
            if (find("wl_data_device")) |device| send(device, 2, &.{});
            typist.drag.is_accepted = false;
            drag_files_over(5);
        },
        .let_them_go => if (find("wl_data_device")) |device| send(device, 4, &.{}),
        .files_arrive => {
            say("# of a manager of files\r\nfile:///a%20b\r\nhttps://a/b\r\n");
            hang_up();
        },
        .drag_out => drag_out(),
        .others_take_them => others_take_them(),
        .others_say_half => say("from "),
        .others_say_the_rest => {
            say("outside");
            hang_up();
        },
        .the_picture_arrives => {
            say("\xffpicture");
            hang_up();
        },
        .pass_the_picture => pass_the_picture(),
        .others_say_more => {
            say("more");
            hang_up();
        },
        .method_comes,
        .compose_at_first,
        .compose,
        .compose_the_same,
        .choose,
        .late_answer,
        .compose_nonsense,
        .write_a_lot,
        .compose_again,
        .method_leaves,
        .answer_after_leaving,
        => write_with_method(turn),
        .others_are_slow => system.now_ns += 11 * std.time.ns_per_s,
        .others_still_slow => hang_up(),
        else => type_keys(turn),
    }
}

fn type_keys(turn: Turn) void {
    const keyboard = find("wl_keyboard") orelse return;
    switch (turn) {
        .give_layout => give_layout(keyboard),
        .enter => {
            enter(keyboard);
            // It went down in another window.
            press(keyboard, key.v, .up);
        },
        .come_back_held => enter(keyboard),
        .hold, .hold_again => {
            repeat_after(keyboard, 3);
            press(keyboard, key.a, .down);
            system.is_key_held = true;
        },
        // The key is up by the time that the app looks at the clock again.
        .tap_before_a_stall => {
            repeat_after(keyboard, 1_000);
            press(keyboard, key.a, .down);
            system.stall_ns = 2 * std.time.ns_per_s;
        },
        .release_after_it => press(keyboard, key.a, .up),
        .release => {
            press(keyboard, key.a, .up);
            system.is_key_held = false;
        },
        .accent => for ([_]u32{ key.acute, key.a }) |code| {
            // The second one makes no sense, because it is down.
            for (0..2) |_| press(keyboard, code, .down);
            press(keyboard, code, .up);
        },
        .change_layout => modify(keyboard, 0, 1),
        .copy, .copy_before_others, .copy_again, .copy_over => command(key.c),
        .copy_without_layout => command(key.c),
        .paste_the_picture, .paste_own_picture => command(key.b),
        .copy_a_picture => command(key.d),
        .paste_it_as_a_text => command(key.v),
        .paste_at_once, .paste_own, .paste_others => command(key.v),
        .paste_slow, .paste_a_picture, .paste_nothing, .paste_unannounced => command(key.v),
        // The app does what it has to do, or nothing.
        else => {},
    }
}

/// How the layout comes: in no format at all, or as xkbcommon writes it.
const no_format = 0;
const xkb = 1;

fn give_nothing(keyboard: *Proxy, format: u32, size: u32) void {
    const nothing = std.c.open("/dev/null", .{});
    send(keyboard, 0, &.{ .{ .number = format }, of(nothing), .{ .number = size } });
}

fn give_layout(keyboard: *Proxy) void {
    give_nothing(keyboard, no_format, 0);
    if (typist.is_hostile) give_nothing(keyboard, xkb, 70_000);
    const file = std.c.memfd_create("layouts", 0);
    const size = std.c.write(file, layouts.ptr, layouts.len);
    if (size != layouts.len) @panic("the layouts do not fit in a file");
    send(keyboard, 0, &.{ .{ .number = xkb }, of(file), .{ .number = @intCast(size) } });
    if (typist.is_hostile) for ([_]u32{ 0, 1, std.math.maxInt(u32) }) |wrong| {
        give_nothing(keyboard, xkb, wrong);
        // A speed below zero, and one that nobody can read.
        send(keyboard, 5, &.{ .{ .number = std.math.maxInt(u32) }, .{ .number = wrong } });
        send(keyboard, 5, &.{ .{ .number = std.math.maxInt(i32) }, .{ .number = wrong } });
    };
}

/// As often as it may be.
fn repeat_after(keyboard: *Proxy, delay_ms: u32) void {
    send(keyboard, 5, &.{ .{ .number = 1_000 }, .{ .number = delay_ms } });
}

fn of(descriptor: std.c.fd_t) Argument {
    return .{ .number = @intCast(descriptor) };
}

const zero: Argument = .{ .number = 0 };
/// For what is neither a key nor a button.
const serial: Argument = .{ .number = 1 };

fn next_serial() Argument {
    typist.serial += 1;
    return .{ .number = typist.serial };
}

fn enter(keyboard: *Proxy) void {
    const held = [_]u32{ key.v, key.a };
    const list: [3]u64 = .{ @sizeOf(@TypeOf(held)), @sizeOf(@TypeOf(held)), @intFromPtr(&held) };
    send(keyboard, 1, &.{ serial, .{ .pointer = keyboard }, .{ .pointer = &list } });
    modify(keyboard, 0, 0);
}

const Way = enum(u32) { up, down };

fn press(keyboard: *Proxy, code: u32, way: Way) void {
    const state: Argument = .{ .number = @backingInt(way) };
    send(keyboard, 3, &.{ next_serial(), zero, .{ .number = code }, state });
}

fn modify(keyboard: *Proxy, modifiers: u32, group: u32) void {
    send(keyboard, 4, &.{ serial, .{ .number = modifiers }, zero, zero, .{ .number = group } });
}

fn command(code: u32) void {
    const keyboard = find("wl_keyboard") orelse return;
    modify(keyboard, ctrl, 0);
    press(keyboard, code, .down);
    press(keyboard, code, .up);
    modify(keyboard, 0, 0);
}

fn click_middle() void {
    const pointer = find("wl_pointer") orelse return;
    const middle = 0x112;
    send(pointer, 0, &.{ serial, .{ .pointer = pointer }, zero, zero });
    for ([_]u32{ 1, 0 }) |state| {
        send(pointer, 3, &.{ next_serial(), zero, .{ .number = middle }, .{ .number = state } });
    }
}

/// The last thing that was copied, in this program or in another one.
fn offer(turn: Turn) void {
    const device = find("wl_data_device") orelse return;
    if (turn == .drag_over) {
        // One that is never explained, and one that comes with the mouse.
        const dragged = say_hello(device, &.{"text/plain"});
        send(device, 1, &.{ serial, .{ .pointer = device }, zero, zero, .{ .pointer = dragged } });
        _ = say_hello(device, &.{"text/plain"});
        _ = say_hello(device, &.{"text/plain"});
        return;
    }
    // Cancelled once. Asking again would be about something that is gone.
    if (typist.copied) |source| if (source.alive) send(source, 2, &.{});
    typist.copied = null;
    switch (turn) {
        .offer_nothing => {
            const nothing: Argument = .{ .pointer = null };
            for (0..2) |_| send(device, 5, &.{nothing});
        },
        .offer_a_picture => _ = introduce(device, &.{"image/PNG"}),
        else => {
            const offered = introduce(device, &.{ "text/plain", "utf8_string", "TEXT" });
            // The same one again.
            send(device, 5, &.{.{ .pointer = offered }});
        },
    }
}

/// The user goes to another window and back. The second time somebody copied there, and the
/// compositor forgot to say that what the app had is no longer offered.
fn come_back(turn: Turn) void {
    const device = find("wl_data_device") orelse return;
    const keyboard = find("wl_keyboard") orelse return;
    // An accent that never gets its letter.
    for ([_]Way{ .down, .up }) |way| press(keyboard, key.acute, way);
    send(keyboard, 2, &.{ serial, .{ .pointer = keyboard } });
    _ = introduce(device, &.{ "text/html", "UTF8_STRING", "TEXT" });
    enter(keyboard);
    for ([_]Way{ .down, .up }) |way| press(keyboard, key.a, way);
    if (turn == .leave_and_come_back) typist.copied = null;
}

/// Something else was copied since it was asked, and it must not come out in the middle.
fn read_at_last() void {
    if (typist.full_used == 0) return;
    const descriptor = typist.full[0][0];
    typist.read_late = .nothing;
    var bytes: [4_096]u8 = undefined;
    while (true) {
        const size = std.c.read(descriptor, &bytes, bytes.len);
        if (size <= 0) {
            // Still open: whoever reads would wait for ever.
            if (size < 0) typist.read_late = .something;
            return;
        }
        for (bytes[0..@intCast(size)]) |byte| if (byte != 'a') {
            typist.read_late = .something;
        };
    }
}

fn introduce(device: *Proxy, kinds: []const [*:0]const u8) *Proxy {
    const offered = say_hello(device, kinds);
    send(device, 5, &.{.{ .pointer = offered }});
    return offered;
}

pub fn say_hello(device: *Proxy, kinds: []const [*:0]const u8) *Proxy {
    const offered = fake_wayland.create("wl_data_offer");
    typist.offers[typist.offers_used] = .{ .object = offered, .kinds = kinds };
    typist.offers_used += 1;
    send(device, 0, &.{.{ .pointer = offered }});
    for (kinds) |kind| send(offered, 0, &.{.{ .pointer = kind }});
    return offered;
}

/// Many programs compare the names exactly, and send nothing for one that they did not offer.
fn check_offered(object: *const Proxy, name: []const u8) void {
    for (typist.offers[0..typist.offers_used]) |offered| {
        if (offered.object != object) continue;
        for (offered.kinds) |kind| if (std.mem.eql(u8, std.mem.span(kind), name)) return;
    }
    typist.asked_for_another = true;
}

/// The app pastes what it copied, so it is asked for it.
fn pass_own() void {
    const descriptor = typist.asked orelse return;
    const source = typist.copied orelse return hang_up();
    typist.asked = null;
    const kind: Argument = .{ .pointer = @as([*:0]const u8, "UTF8_STRING") };
    send(source, 1, &.{ kind, of(descriptor) });
}

/// Two moves, and the second one is where the app takes them.
fn drag_files_over(x: u32) void {
    const device = find("wl_data_device") orelse return;
    const surface: Argument = .{ .pointer = device };
    const offered = say_hello(device, &.{ "UTF8_STRING", "Text/URI-List" });
    typist.drag.offered = offered;
    const start: Argument = .{ .number = x << 8 };
    const enter_serial: Argument = .{ .number = typist.drag.serial };
    send(device, 1, &.{ enter_serial, surface, start, start, .{ .pointer = offered } });
    send(device, 3, &.{ zero, .{ .number = 5 << 8 }, .{ .number = 6 << 8 } });
}

/// The button goes down over the app, which drags something out of itself.
fn drag_out() void {
    const pointer = find("wl_pointer") orelse return;
    const left: Argument = .{ .number = 0x110 };
    send(pointer, 0, &.{ serial, .{ .pointer = pointer }, zero, zero });
    send(pointer, 3, &.{ next_serial(), zero, left, .{ .number = 1 } });
}

fn others_take_them() void {
    // From here on the pointer is of the compositor.
    if (find("wl_pointer")) |pointer| send(pointer, 1, &.{ serial, .{ .pointer = pointer } });
    const source = typist.drag.source orelse return;
    for ([_][*:0]const u8{ "text/plain", "text/uri-list" }) |kind| {
        var ends: [2]std.c.fd_t = undefined;
        if (std.os.linux.pipe2(&ends, .{ .NONBLOCK = true }) != 0) @panic("there are no pipes");
        defer _ = std.c.close(ends[0]);
        send(source, 1, &.{ .{ .pointer = kind }, of(ends[1]) });
        var bytes: [64]u8 = undefined;
        const size = std.c.read(ends[0], &bytes, bytes.len);
        if (size <= 0) continue;
        const is_whole = std.mem.eql(u8, bytes[0..@intCast(size)], "file:///c%20d\r\n");
        typist.drag.taken += if (is_whole) 1 else 100;
    }
    send(source, 3, &.{});
    send(source, 4, &.{});
    typist.drag.source = null;
}

fn hear_drag(proxy: *Proxy, opcode: u32, arguments: ?[*]Argument) void {
    const drag = &typist.drag;
    if (std.mem.eql(u8, proxy.name, "wl_data_device") and opcode == 0) {
        drag.source = @ptrCast(@alignCast(@constCast(arguments.?[0].pointer)));
        if (arguments.?[3].number == typist.serial) drag.started += 1;
    }
    if (proxy != drag.offered) return;
    switch (opcode) {
        0 => {
            const kind: ?[*:0]const u8 = @ptrCast(arguments.?[1].pointer);
            const name = if (kind) |some| std.mem.span(some) else "";
            if (kind != null) check_offered(proxy, name);
            drag.is_accepted = std.ascii.eqlIgnoreCase(name, "text/uri-list") and
                arguments.?[0].number == drag.serial;
        },
        2 => drag.offered = null,
        3 => drag.finished += 1,
        else => {},
    }
}

/// To another program, and nothing to one that asks for a text.
fn pass_the_picture() void {
    const source = typist.copied orelse return;
    for ([_][*:0]const u8{ "UTF8_STRING", "image/png" }) |kind| {
        var ends: [2]std.c.fd_t = undefined;
        if (std.os.linux.pipe2(&ends, .{ .NONBLOCK = true }) != 0) @panic("there are no pipes");
        defer _ = std.c.close(ends[0]);
        send(source, 1, &.{ .{ .pointer = kind }, of(ends[1]) });
        var bytes: [32]u8 = undefined;
        const size = std.c.read(ends[0], &bytes, bytes.len);
        if (size > 0) typist.pictures_passed += 1;
        if (size > 0 and std.mem.eql(u8, bytes[0..@intCast(size)], "\xffdrawn here")) {
            typist.pictures_whole += 1;
        }
    }
}

fn ask_and_not_read() void {
    const source = typist.copied orelse return;
    const kind: Argument = .{ .pointer = @as([*:0]const u8, "text/plain") };
    for (&typist.full) |*ends| {
        const flags: std.os.linux.O = .{ .NONBLOCK = true };
        if (std.os.linux.pipe2(ends, flags) != 0) @panic("there are no pipes");
        typist.full_used += 1;
        const bytes: [4_096]u8 = @splat('a');
        while (std.c.write(ends[1], &bytes, bytes.len) > 0) {}
        send(source, 1, &.{ kind, of(ends[1]) });
    }
    // A kind that nobody offered.
    const picture: Argument = .{ .pointer = @as([*:0]const u8, "image/png") };
    send(source, 1, &.{ picture, of(std.c.open("/dev/null", .{})) });
}

pub fn say(text: []const u8) void {
    const descriptor = typist.asked orelse return;
    if (std.c.write(descriptor, text.ptr, text.len) != text.len) @panic("the pipe is full");
}

pub fn hang_up() void {
    const descriptor = typist.asked orelse return;
    _ = std.c.close(descriptor);
    typist.asked = null;
}

/// More letters than the app takes, as many as it takes, and some that are no letters.
const much = "ab" ++ @as([3 * 1_023]u8, @bitCast(@as([1_023][3]u8, @splat("漢".*))));
const too_much = much ++ "漢";
const nonsense: [400:0]u8 = @splat(0x80);

fn write_with_method(turn: Turn) void {
    const input = find("zwp_text_input_v3") orelse return;
    const method = &typist.method;
    const surface: Argument = .{ .pointer = input };
    switch (turn) {
        .method_comes => {
            // Nobody has asked for it yet, so it is for nobody.
            compose(input, "early", 0, 0);
            answer(input, 0);
            send(input, 0, &.{surface});
            method.has_focus = true;
        },
        .compose_at_first, .compose => {
            compose(input, "にほ", 3, 6);
            if (turn == .compose) answer(input, method.commits);
        },
        .compose_the_same => {
            compose(input, "に", -1, -1);
            compose(input, "にほ", 3, 6);
            answer(input, method.commits);
        },
        .choose => {
            // In this order, which is not the one in which they count.
            compose(input, "ご", 0, 0);
            write(input, "日本");
            answer(input, method.commits);
        },
        // To what it knew of the last field, and to what nobody has said yet.
        .late_answer => for ([_]u32{ method.commits -% 2, method.commits +% 1, 0 }) |old| {
            compose(input, "late", 0, 0);
            write(input, "late");
            answer(input, old);
        },
        .compose_nonsense => {
            const lowest = std.math.minInt(i32);
            compose(input, &nonsense, std.math.maxInt(i32), lowest);
            send(input, 4, &.{ .{ .number = 9 }, .{ .number = 9 } });
            answer(input, method.commits);
        },
        .write_a_lot => {
            for ([_][*:0]const u8{ too_much, much }) |text| {
                write(input, text);
                answer(input, method.commits);
            }
        },
        .compose_again => {
            compose(input, "x", 1, 1);
            answer(input, method.commits);
        },
        .method_leaves => {
            send(input, 1, &.{surface});
            method.has_focus = false;
            method.is_enabled = false;
        },
        .answer_after_leaving => {
            write(input, "late");
            answer(input, method.commits);
        },
        else => unreachable,
    }
}

fn compose(input: *Proxy, text: [*:0]const u8, start: i32, end: i32) void {
    const places = [2]Argument{ .{ .number = @bitCast(start) }, .{ .number = @bitCast(end) } };
    send(input, 2, &.{ .{ .pointer = text }, places[0], places[1] });
}

fn write(input: *Proxy, text: [*:0]const u8) void {
    send(input, 3, &.{.{ .pointer = text }});
}

fn answer(input: *Proxy, commits: u32) void {
    send(input, 5, &.{.{ .number = commits }});
}

fn hear_method(opcode: u32, arguments: ?[*]Argument) void {
    const method = &typist.method;
    if (opcode == 0) return;
    if (!method.has_focus) method.spoke_to_nobody = true;
    switch (opcode) {
        1, 2 => {
            method.wants = opcode == 1;
            method.enabled_count += @intFromBool(method.wants);
        },
        5 => {
            if (!method.wants) method.spoke_to_nobody = true;
            method.hint = arguments.?[0].number;
            method.purpose = arguments.?[1].number;
            if (method.enabled_count != 1) return;
            method.is_first_private = method.hint == 0x40 | 0x80 and method.purpose == 8;
        },
        6 => {
            if (!method.wants) method.spoke_to_nobody = true;
            for (&method.place, 0..) |*number, index| {
                number.* = @bitCast(arguments.?[index].number);
            }
            method.place_count += 1;
        },
        7 => {
            method.commits += 1;
            method.is_enabled = method.wants;
        },
        else => method.spoke_to_nobody = true,
    }
}

fn last_turn() Turn {
    return std.enums.values(Turn)[typist.turn - 1];
}

/// What the app asks for. Nothing is answered before the next turn, as in a real desktop.
pub fn hear(proxy: *Proxy, opcode: u32, arguments: ?[*]Argument) void {
    if (std.mem.eql(u8, proxy.name, "zwp_text_input_v3")) hear_method(opcode, arguments);
    hear_drag(proxy, opcode, arguments);
    if (std.mem.eql(u8, proxy.name, "wl_data_device") and opcode == 1) {
        if (arguments.?[1].number != typist.serial) typist.copied_without_proof = true;
        typist.copied = @ptrCast(@alignCast(@constCast(arguments.?[0].pointer)));
    }
    if (std.mem.eql(u8, proxy.name, "wl_data_offer") and opcode == 1) {
        hang_up();
        const kind: [*:0]const u8 = @ptrCast(arguments.?[0].pointer.?);
        // All that is offered here has this one, and others before and after it.
        const best = if (typist.turn == 0) "" else switch (last_turn()) {
            .paste_the_picture => "image/png",
            .let_them_go => "text/uri-list",
            else => "UTF8_STRING",
        };
        if (!std.ascii.eqlIgnoreCase(std.mem.span(kind), best)) typist.asked_for_less = true;
        check_offered(proxy, std.mem.span(kind));
        const descriptor: std.c.fd_t = @intCast(arguments.?[1].number);
        typist.asked = std.c.dup(descriptor);
        const flags: std.os.linux.O = @bitCast(std.c.fcntl(descriptor, std.c.F.GETFL));
        if (flags.NONBLOCK) typist.asked_in_a_hurry = true;
    }
}

/// Before another run. Whoever did not read closes its side too.
pub fn start_again() void {
    hang_up();
    for (typist.full[0..typist.full_used]) |ends| _ = std.c.close(ends[0]);
    typist = .{};
}
