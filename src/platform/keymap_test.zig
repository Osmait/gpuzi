//! The keyboard with the layouts that people have. xkbcommon makes them from the data of the
//! system, the same that a compositor uses, so a machine without it fails here and says why.

const std = @import("std");
const c = @import("libraries");
const stdx = @import("stdx");
const Key = @import("input.zig").Key;
const Keymap = @import("keymap.zig").Keymap;
const Meaning = @import("keymap.zig").Meaning;
const Stroke = stdx.Stroke;

/// The places of some keys, as the kernel numbers them and as a keyboard of the US names them.
const place = struct {
    const escape = 1;
    const digit_1 = 2;
    const digit_3 = 4;
    const equal = 13;
    const backspace = 14;
    const tab = 15;
    const q = 16;
    const e = 18;
    const u = 22;
    const i = 23;
    const o = 24;
    const p = 25;
    /// "´" in a latam keyboard.
    const bracket_left = 26;
    const enter = 28;
    const a = 30;
    const f = 33;
    /// "ñ" in Spanish, "ж" in Russian and "ö" in German.
    const semicolon = 39;
    const shift = 42;
    const c_key = 46;
    const n = 49;
    const slash = 53;
    const space = 57;
    const f1 = 59;
    const keypad_7 = 71;
    const keypad_plus = 78;
    const keypad_enter = 96;
    const alt_right = 100;
    const left = 105;
    const last = 767;
};

/// A few keys held at once, by the names of xkbcommon.
const Held = struct {
    names: []const [*:0]const u8 = &.{},
    locked: []const [*:0]const u8 = &.{},
    group: u32 = 0,
};

const shift_held: Held = .{ .names = &.{"Shift"} };
const ctrl_held: Held = .{ .names = &.{"Control"} };
const altgr_held: Held = .{ .names = &.{"Mod5"} };

/// A table of our own, to say exactly what is joined.
const table_text =
    \\<dead_acute> <a> : "á"
    \\<dead_acute> <dead_acute> : "´"
    \\<dead_acute> <e> : "0123456789abcde"
    \\<dead_acute> <i> : "0123456789abcdef"
    \\<dead_acute> <o> : "0123456789abcdefñ"
    \\<dead_acute> <u> : "\x0a"
    \\
;

/// The layout as a compositor sends it: one text with everything.
fn text_of(layouts: [*:0]const u8, options: [*:0]const u8) ![*:0]u8 {
    const context = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return explain();
    defer c.xkb_context_unref(context);
    const names: c.xkb_rule_names = .{
        .rules = "evdev",
        .model = "pc105",
        .layout = layouts,
        .variant = "",
        .options = options,
    };
    const flags = c.XKB_KEYMAP_COMPILE_NO_FLAGS;
    const keymap = c.xkb_keymap_new_from_names(context, &names, flags) orelse return explain();
    defer c.xkb_keymap_unref(keymap);
    return c.xkb_keymap_get_as_string(keymap, c.XKB_KEYMAP_FORMAT_TEXT_V1) orelse
        error.OutOfMemory;
}

fn explain() error{KeyboardDataMissing} {
    std.debug.print("these tests need the keyboards of the system: install xkb-data " ++
        "(xkeyboard-config in Arch)\n", .{});
    return error.KeyboardDataMissing;
}

fn create(layouts: [*:0]const u8) !Keymap {
    const text = try text_of(layouts, "");
    defer std.c.free(text);
    var keymap: Keymap = try .init("en_US.UTF-8");
    errdefer keymap.deinit();
    try keymap.load(std.mem.span(text));
    return keymap;
}

/// With the dead keys of `table_text`, whatever the system has.
fn create_joining(layouts: [*:0]const u8) !Keymap {
    var keymap = try create(layouts);
    errdefer keymap.deinit();
    if (keymap.composer) |composer| c.xkb_compose_state_unref(composer);
    keymap.composer = null;
    const table = c.xkb_compose_table_new_from_buffer(
        keymap.context,
        table_text,
        table_text.len,
        "en_US.UTF-8",
        c.XKB_COMPOSE_FORMAT_TEXT_V1,
        c.XKB_COMPOSE_COMPILE_NO_FLAGS,
    ) orelse return error.BrokenTable;
    defer c.xkb_compose_table_unref(table);
    keymap.composer = c.xkb_compose_state_new(table, c.XKB_COMPOSE_STATE_NO_FLAGS);
    return keymap;
}

fn key_at(code: u32) Key {
    return @fromBackingInt(code);
}

fn hold(keymap: *Keymap, held: Held) void {
    keymap.set_modifiers(.{
        .depressed = mask_of(keymap, held.names),
        .latched = 0,
        .locked = mask_of(keymap, held.locked),
        .group = held.group,
    });
}

fn mask_of(keymap: *const Keymap, names: []const [*:0]const u8) u32 {
    var mask: u32 = 0;
    for (names) |name| {
        const index = c.xkb_keymap_mod_get_index(keymap.layout.?.keymap, name);
        mask |= @as(u32, 1) << @intCast(index);
    }
    return mask;
}

/// `stroke` as a person writes it, or null when the key is for no shortcut.
fn expect(
    keymap: *Keymap,
    held: Held,
    code: u32,
    stroke: ?[]const u8,
    text: []const u8,
) !void {
    hold(keymap, held);
    const meaning = keymap.press(key_at(code));
    errdefer std.debug.print("key {d} should be {?s}\n", .{ code, stroke });
    const expected = if (stroke) |written| try Stroke.parse(written) else null;
    try std.testing.expectEqual(expected, meaning.stroke);
    try std.testing.expectEqualStrings(text, meaning.text);
}

test "keymap: letters, capital letters and commands of a keyboard of the US" {
    var keymap = try create("us");
    defer keymap.deinit();
    const both: Held = .{ .names = &.{ "Control", "Shift" } };
    try expect(&keymap, .{}, place.p, "p", "p");
    try expect(&keymap, shift_held, place.p, "shift+p", "P");
    try expect(&keymap, ctrl_held, place.p, "ctrl+p", "");
    try expect(&keymap, both, place.p, "ctrl+shift+p", "");
    try expect(&keymap, .{ .names = &.{"Mod1"} }, place.p, "alt+p", "");
    try expect(&keymap, .{ .names = &.{"Mod4"} }, place.p, "super+p", "");
    // The sign has used the shift already.
    try expect(&keymap, shift_held, place.equal, "+", "+");
    try expect(&keymap, both, place.equal, "ctrl++", "");
    try expect(&keymap, ctrl_held, place.equal, "ctrl+=", "");
    try expect(&keymap, .{}, place.space, "space", " ");
    try expect(&keymap, shift_held, place.space, "shift+space", " ");
}

test "keymap: caps lock writes capital letters and changes no shortcut" {
    var keymap = try create("us");
    defer keymap.deinit();
    const caps: []const [*:0]const u8 = &.{"Lock"};
    try expect(&keymap, .{ .locked = caps }, place.p, "p", "P");
    try expect(&keymap, .{ .locked = caps, .names = &.{"Shift"} }, place.p, "shift+p", "p");
    try expect(&keymap, .{ .locked = caps, .names = &.{"Control"} }, place.p, "ctrl+p", "");
    try expect(&keymap, .{ .locked = caps }, place.digit_1, "1", "1");
}

test "keymap: keys that write nothing have a name, and modifiers alone mean nothing" {
    var keymap = try create("us");
    defer keymap.deinit();
    const alt_f1: Held = .{ .names = &.{"Mod1"} };
    const numbers: Held = .{ .locked = &.{"Mod2"} };
    try expect(&keymap, .{}, place.enter, "enter", "");
    try expect(&keymap, .{}, place.keypad_enter, "enter", "");
    try expect(&keymap, .{}, place.escape, "escape", "");
    try expect(&keymap, .{}, place.backspace, "backspace", "");
    // Its symbol could change with shift, and does not.
    try expect(&keymap, shift_held, place.backspace, "shift+backspace", "");
    try expect(&keymap, .{}, place.tab, "tab", "");
    try expect(&keymap, shift_held, place.tab, "shift+tab", "");
    try expect(&keymap, shift_held, place.left, "shift+left", "");
    try expect(&keymap, ctrl_held, place.f1, "ctrl+f1", "");
    try expect(&keymap, alt_f1, place.f1, "alt+f1", "");
    try expect(&keymap, .{}, place.keypad_7, "home", "");
    try expect(&keymap, numbers, place.keypad_7, "7", "7");
    try expect(&keymap, numbers, place.keypad_plus, "+", "+");
    try expect(&keymap, .{}, place.shift, null, "");
    try expect(&keymap, .{}, place.last, null, "");
    for ([_]u32{ place.last + 1, std.math.maxInt(u32) }) |code| {
        try expect(&keymap, .{}, code, null, "");
        try std.testing.expect(!keymap.press(key_at(code)).repeats);
    }
    try std.testing.expect(!keymap.press(key_at(place.shift)).repeats);
    try std.testing.expect(keymap.press(key_at(place.left)).repeats);
}

test "keymap: AltGr writes and is not alt" {
    var keymap = try create("es");
    defer keymap.deinit();
    try expect(&keymap, altgr_held, place.e, "€", "€");
    try expect(&keymap, altgr_held, place.digit_3, "#", "#");
    try expect(&keymap, .{ .names = &.{ "Mod5", "Control" } }, place.digit_3, "ctrl+#", "");
    try expect(&keymap, .{}, place.semicolon, "ñ", "ñ");
    try expect(&keymap, shift_held, place.semicolon, "shift+ñ", "Ñ");
    try expect(&keymap, ctrl_held, place.semicolon, "ctrl+ñ", "");
    try expect(&keymap, .{}, place.alt_right, null, "");
    var german = try create("de");
    defer german.deinit();
    try expect(&german, altgr_held, place.q, "@", "@");
    try expect(&german, .{}, place.semicolon, "ö", "ö");
}

/// Two keys, one after the other, and what the second one writes.
fn expect_joined(keymap: *Keymap, dead: Held, code: u32, text: []const u8) !void {
    try expect(keymap, dead, place.bracket_left, null, "");
    // Nothing of a letter that is joined is for a shortcut.
    try expect(keymap, .{}, code, null, text);
}

test "keymap: the accents of a latam keyboard" {
    var keymap = try create("latam");
    defer keymap.deinit();
    if (keymap.composer == null) {
        std.debug.print("this test needs the dead keys of the system: install libx11-data " ++
            "(libx11 in Arch)\n", .{});
        return error.DeadKeyDataMissing;
    }
    for ([_]u32{ place.a, place.e, place.i, place.o, place.u }, [_][]const u8{
        "á",
        "é",
        "í",
        "ó",
        "ú",
    }) |code, text| try expect_joined(&keymap, .{}, code, text);
    try expect_joined(&keymap, shift_held, place.u, "ü");
    try expect(&keymap, .{}, place.semicolon, "ñ", "ñ");
    // A capital letter needs a modifier in the middle.
    try expect(&keymap, .{}, place.bracket_left, null, "");
    try expect(&keymap, .{}, place.shift, null, "");
    try expect(&keymap, shift_held, place.a, null, "Á");
    // What cannot be joined writes nothing, and the next letter is a letter again.
    try expect_joined(&keymap, .{}, place.f, "");
    try expect(&keymap, .{}, place.f, "f", "f");
    try expect_joined(&keymap, .{}, place.backspace, "");
    try expect(&keymap, .{}, place.backspace, "backspace", "");
}

test "keymap: languages without a table have accents too" {
    for ([_][*:0]const u8{ "C", "POSIX", "", "es_ES", "xx_XX.UTF-8", "es_ES.UTF-8" }) |locale| {
        var keymap: Keymap = try .init(locale);
        defer keymap.deinit();
        try std.testing.expect(keymap.composer != null);
    }
}

test "keymap: dead keys with a table of our own, up to what does not fit" {
    var keymap = try create_joining("latam");
    defer keymap.deinit();
    try expect_joined(&keymap, .{}, place.a, "á");
    try expect_joined(&keymap, .{}, place.e, "0123456789abcde");
    try expect_joined(&keymap, .{}, place.i, "0123456789abcdef");
    try expect_joined(&keymap, .{}, place.o, "0123456789abcdefñ");
    // A table is a file of the user and may say anything.
    try expect_joined(&keymap, .{}, place.u, "");
    try expect_joined(&keymap, .{}, place.bracket_left, "´");
    // Held down it is still one, and what follows is joined with it.
    try expect(&keymap, .{}, place.bracket_left, null, "");
    for (0..3) |_| {
        const held = keymap.repeat(key_at(place.bracket_left));
        try std.testing.expectEqual(Meaning{ .repeats = true }, held);
    }
    try expect(&keymap, .{}, place.a, null, "á");
    // Held down, the letter repeats as it is.
    try std.testing.expectEqualStrings("a", keymap.repeat(key_at(place.a)).text);
    // A command and leaving the window forget it.
    try expect(&keymap, .{}, place.bracket_left, null, "");
    try expect(&keymap, ctrl_held, place.c_key, "ctrl+c", "");
    try expect(&keymap, .{}, place.a, "a", "a");
    try expect(&keymap, .{}, place.bracket_left, null, "");
    keymap.cancel();
    try expect(&keymap, .{}, place.a, "a", "a");
}

test "keymap: in Russian a shortcut has the letters of the next layout" {
    var keymap = try create("ru,us");
    defer keymap.deinit();
    const both: []const [*:0]const u8 = &.{ "Control", "Shift" };
    try expect(&keymap, ctrl_held, place.c_key, "ctrl+c", "");
    try expect(&keymap, .{ .names = both }, place.c_key, "ctrl+shift+c", "");
    try expect(&keymap, .{}, place.c_key, "c", "с");
    try expect(&keymap, shift_held, place.semicolon, ":", "Ж");
    try expect(&keymap, ctrl_held, place.semicolon, "ctrl+;", "");
    // It has this sign itself, in another place.
    try expect(&keymap, ctrl_held, place.slash, "ctrl+.", "");
    // The other layout, as when the user changes it with keys held.
    try expect(&keymap, .{ .group = 1 }, place.c_key, "c", "c");
    try expect(&keymap, .{ .group = 1 }, place.slash, "/", "/");
    // No group is too large.
    try expect(&keymap, .{ .group = std.math.maxInt(u32) }, place.enter, "enter", "");
    var alone = try create("ru");
    defer alone.deinit();
    try expect(&alone, ctrl_held, place.semicolon, "ctrl+ж", "");
}

test "keymap: in Greek a shortcut has the letter of a key that writes a sign" {
    var keymap = try create("gr,us");
    defer keymap.deinit();
    const both: Held = .{ .names = &.{ "Control", "Shift" } };
    try expect(&keymap, ctrl_held, place.q, "ctrl+q", "");
    try expect(&keymap, both, place.q, "ctrl+shift+q", "");
    try expect(&keymap, .{}, place.q, ";", ";");
    try expect(&keymap, ctrl_held, place.left, "ctrl+left", "");
}

test "keymap: of two layouts with Latin letters, a shortcut has what the one in use says" {
    var keymap = try create("us,de,ru");
    defer keymap.deinit();
    try expect(&keymap, ctrl_held, place.semicolon, "ctrl+;", "");
    const german: Held = .{ .names = ctrl_held.names, .group = 1 };
    try expect(&keymap, german, place.semicolon, "ctrl+ö", "");
    const russian: Held = .{ .names = ctrl_held.names, .group = 2 };
    try expect(&keymap, russian, place.semicolon, "ctrl+;", "");
}

test "keymap: a broken layout leaves the one from before, and none leaves only places" {
    var keymap = try create("us");
    defer keymap.deinit();
    for ([_][]const u8{ "", "xkb_keymap {", "\xff\xfe" }) |text| {
        try std.testing.expectError(error.BrokenKeymap, keymap.load(text));
        try expect(&keymap, .{}, place.a, "a", "a");
    }
    keymap.unload();
    try std.testing.expectEqual(Meaning{}, keymap.press(key_at(place.a)));
    try std.testing.expectEqual(Meaning{}, keymap.repeat(key_at(place.a)));
    keymap.set_modifiers(.{ .depressed = 1, .latched = 1, .locked = 1, .group = 1 });
}

test "keymap: a layout with no keys, or only with ones that nobody has, does no harm" {
    var keymap = try create("us");
    defer keymap.deinit();
    var loaded_count: u32 = 0;
    // Newer versions accept more of these than older ones, so either answer is right.
    for ([_][]const u8{ "xkb_keymap {};", far_text }) |text| {
        if (keymap.load(text)) loaded_count += 1 else |failure| {
            try std.testing.expectEqual(error.BrokenKeymap, failure);
            continue;
        }
        for ([_]u32{ 0, place.a, place.last, place.last + 1, 5_000 }) |code| {
            try std.testing.expectEqual(Meaning{}, keymap.press(key_at(code)));
        }
    }
    try std.testing.expect(loaded_count > 0);
}

const far_text =
    \\xkb_keymap {
    \\xkb_keycodes { minimum = 4999; maximum = 5001; <FAR> = 5000; };
    \\xkb_types { type "ONE_LEVEL" { modifiers = none; level_name[1] = "Any"; }; };
    \\xkb_compat { };
    \\xkb_symbols { key <FAR> { type = "ONE_LEVEL", [ a ] }; };
    \\};
;

test "keymap: a file of any size, and what is not a file" {
    const text = std.mem.span(try text_of("us", ""));
    defer std.c.free(text.ptr);
    const size: u32 = @intCast(text.len);
    const descriptor = std.c.memfd_create("keymap", 0);
    try std.testing.expect(descriptor >= 0);
    defer _ = std.c.close(descriptor);
    try std.testing.expectEqual(text.len, @as(usize, @intCast(
        std.c.write(descriptor, text.ptr, text.len),
    )));
    var keymap: Keymap = try .init("en_US.UTF-8");
    defer keymap.deinit();
    // With the zero at its end, without it, and one too many.
    try keymap.load_file(descriptor, size);
    try std.testing.expectError(error.BrokenKeymap, keymap.load_file(descriptor, size + 1));
    try std.testing.expectEqual(1, std.c.write(descriptor, "\x00", 1));
    try keymap.load_file(descriptor, size + 1);
    try expect(&keymap, .{}, place.a, "a", "a");
    const most = std.math.maxInt(u32);
    for ([_]u32{ 0, 1, size / 2, Keymap.size_max, Keymap.size_max + 1, most }) |bad| {
        try std.testing.expectError(error.BrokenKeymap, keymap.load_file(descriptor, bad));
    }
    var pipe: [2]std.c.fd_t = undefined;
    try std.testing.expectEqual(0, std.c.pipe2(&pipe, .{}));
    for (pipe) |end| {
        try std.testing.expectError(error.BrokenKeymap, keymap.load_file(end, size));
        _ = std.c.close(end);
    }
    try std.testing.expectError(error.BrokenKeymap, keymap.load_file(-1, size));
    try expect(&keymap, .{}, place.a, "a", "a");
}
