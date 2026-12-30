//! What each key means with the layout of the keyboard, as xkbcommon understands it: the stroke
//! that a shortcut compares and the text that it writes (ADR 0020).
//!
//! The layout comes whole from the compositor, so no file of the system is read for it. The table
//! of dead keys does come from a file, the one of the language of the user.
//!
//! xkbcommon asks for memory each time that the layout changes. ADR 0022 writes that exception.

const std = @import("std");
const c = @import("libraries");
const stdx = @import("stdx");
const Key = @import("input.zig").Key;
const strokes = @import("strokes.zig");
const assert = stdx.assert;

/// xkbcommon numbers the keys as X11 did, which left the first ones out.
const code_first = 8;
/// More than any keyboard has. The queue does not know more either.
const key_count = 768;
/// What one key may write at once. A line of a file of dead keys has at most 255 bytes.
const text_size_max = 512;

/// What a key means at this moment. The text stays until the next key.
pub const Meaning = struct {
    stroke: ?stdx.Stroke = null,
    text: []const u8 = "",
    repeats: bool = false,
};

pub const Keymap = struct {
    context: *c.xkb_context,
    /// The two, or none until the compositor says which layout there is.
    layout: ?Layout = null,
    /// Null without a table for the language, and then dead keys write nothing.
    composer: ?*c.xkb_compose_state = null,
    text: [text_size_max]u8 = undefined,

    /// Much larger than any layout. One text with three of them has some 40 KB.
    pub const size_max = 1 << 20;

    pub const LoadError = error{ OutOfMemory, BrokenKeymap };

    /// `locale` as the system names it, such as "es_DO.UTF-8".
    pub fn init(locale: [*:0]const u8) error{OutOfMemory}!Keymap {
        // Without the directories of the system, because a machine may not have them, and the
        // layout of the compositor does not need them.
        const flags = c.XKB_CONTEXT_NO_DEFAULT_INCLUDES;
        const context = c.xkb_context_new(flags) orelse return error.OutOfMemory;
        errdefer c.xkb_context_unref(context);
        // What another program sends is not worth a page of errors in the terminal of the user.
        c.xkb_context_set_log_level(context, c.XKB_LOG_LEVEL_CRITICAL);
        const table = find_table(context, locale) orelse {
            stdx.log.warn("there are no dead keys: no table was found for {s}", .{locale});
            return .{ .context = context };
        };
        defer c.xkb_compose_table_unref(table);
        const composer = c.xkb_compose_state_new(table, c.XKB_COMPOSE_STATE_NO_FLAGS);
        return .{ .context = context, .composer = composer orelse return error.OutOfMemory };
    }

    pub fn deinit(keymap: *Keymap) void {
        if (keymap.layout) |*layout| layout.deinit();
        if (keymap.composer) |composer| c.xkb_compose_state_unref(composer);
        c.xkb_context_unref(keymap.context);
        keymap.* = undefined;
    }

    /// The language of the user, from the same places and in the same order as the C library.
    pub fn locale_of_user() [*:0]const u8 {
        for ([_][*:0]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
            const value = std.c.getenv(name) orelse continue;
            if (value[0] != 0) return value;
        }
        return locale_usual;
    }

    /// From a file of the compositor. Whoever calls keeps the descriptor and closes it.
    pub fn load_file(keymap: *Keymap, descriptor: std.c.fd_t, size: u32) LoadError!void {
        if (size == 0 or size > size_max) return error.BrokenKeymap;
        // Reading after the end of a file that was mapped kills the process.
        const size_real = size_of(descriptor) orelse return error.BrokenKeymap;
        if (size_real < size) return error.BrokenKeymap;
        const bytes = std.posix.mmap(
            null,
            size,
            .{ .READ = true },
            .{ .TYPE = .PRIVATE },
            descriptor,
            0,
        ) catch return error.BrokenKeymap;
        defer std.posix.munmap(bytes);
        // It ends with a zero, which the size may count or not.
        const end = std.mem.indexOfScalar(u8, bytes, 0) orelse bytes.len;
        try keymap.load(bytes[0..end]);
    }

    /// When it fails, the layout from before stays.
    pub fn load(keymap: *Keymap, text: []const u8) LoadError!void {
        if (text.len == 0) return error.BrokenKeymap;
        const layout = try Layout.init(keymap.context, text);
        keymap.unload();
        keymap.layout = layout;
    }

    /// For a keyboard without a layout. Its keys still have a place.
    pub fn unload(keymap: *Keymap) void {
        keymap.cancel();
        if (keymap.layout) |*layout| layout.deinit();
        keymap.layout = null;
    }

    /// As `wl_keyboard.modifiers` says it. xkbcommon accepts any number.
    pub fn set_modifiers(
        keymap: *Keymap,
        masks: struct { depressed: u32, latched: u32, locked: u32, group: u32 },
    ) void {
        const layout = keymap.layout orelse return;
        _ = c.xkb_state_update_mask(
            layout.state,
            masks.depressed,
            masks.latched,
            masks.locked,
            0,
            0,
            masks.group,
        );
    }

    /// Of those that shortcuts know, the ones held now. None without a keymap.
    pub fn held(keymap: *const Keymap) stdx.Modifiers {
        const layout = &(keymap.layout orelse return .{});
        return layout.modifiers(0);
    }

    /// Whether the key that keeps the capitals on is on.
    pub fn has_caps_lock(keymap: *const Keymap) bool {
        const layout = &(keymap.layout orelse return false);
        const index = c.xkb_keymap_mod_get_index(layout.keymap, "Lock");
        return c.xkb_state_mod_index_is_active(layout.state, index, c.XKB_STATE_MODS_LOCKED) > 0;
    }

    /// Of the layout that writes now, for people. Empty when it has none.
    pub fn layout_name(keymap: *const Keymap) []const u8 {
        const layout = &(keymap.layout orelse return "");
        const effective = c.XKB_STATE_LAYOUT_EFFECTIVE;
        const index = c.xkb_state_serialize_layout(layout.state, effective);
        const name = c.xkb_keymap_layout_get_name(layout.keymap, index);
        return if (name == null) "" else std.mem.span(name);
    }

    /// Forgets a dead key that still waits for its letter.
    pub fn cancel(keymap: *Keymap) void {
        c.xkb_compose_state_reset(keymap.composer orelse return);
    }

    /// For a key that goes down.
    pub fn press(keymap: *Keymap, key: Key) Meaning {
        const layout = &(keymap.layout orelse return .{});
        const code = code_of(key) orelse return .{};
        const repeats = c.xkb_keymap_key_repeats(layout.keymap, code) != 0;
        // A command ends what was being composed, as a click does.
        if (layout.is_command()) keymap.cancel() else if (keymap.feed(layout, code)) |text| {
            // The letter that closes "´" is part of "á", not a shortcut.
            return .{ .text = text, .repeats = repeats };
        }
        return .{
            .stroke = layout.stroke(code),
            .text = layout.write(code, &keymap.text),
            .repeats = repeats,
        };
    }

    /// For a key that is still held, with the modifiers of now. It does not touch a dead key that
    /// waits: holding "´" down is still one "´".
    pub fn repeat(keymap: *Keymap, key: Key) Meaning {
        const layout = &(keymap.layout orelse return .{});
        const code = code_of(key) orelse return .{};
        return .{
            .stroke = layout.stroke(code),
            .text = layout.write(code, &keymap.text),
            .repeats = true,
        };
    }

    /// What the dead keys write with this one, which may be nothing yet. Null when they do not
    /// want it.
    fn feed(keymap: *Keymap, layout: *const Layout, code: u32) ?[]const u8 {
        const composer = keymap.composer orelse return null;
        const symbol = c.xkb_state_key_get_one_sym(layout.state, code);
        // Modifiers are not part of it: capital letters need one.
        const is_taken = c.xkb_compose_state_feed(composer, symbol);
        if (is_taken != c.XKB_COMPOSE_FEED_ACCEPTED) return null;
        switch (c.xkb_compose_state_get_status(composer)) {
            c.XKB_COMPOSE_COMPOSING, c.XKB_COMPOSE_CANCELLED => return "",
            c.XKB_COMPOSE_COMPOSED => {},
            else => return null,
        }
        const size = c.xkb_compose_state_get_utf8(composer, &keymap.text, keymap.text.len);
        return written(&keymap.text, size);
    }
};

/// Of the languages without a table, and of the ones that cannot write most letters.
const locale_usual = "en_US.UTF-8";

fn find_table(context: *c.xkb_context, locale: [*:0]const u8) ?*c.xkb_compose_table {
    const flags = c.XKB_COMPOSE_COMPILE_NO_FLAGS;
    const name = std.mem.span(locale);
    for ([_][]const u8{ "UTF-8", "utf8" }) |coding| {
        if (std.ascii.findIgnoreCase(name, coding) == null) continue;
        if (c.xkb_compose_table_new_from_locale(context, locale, flags)) |table| return table;
    }
    return c.xkb_compose_table_new_from_locale(context, locale_usual, flags);
}

/// The layouts that the user may change between, and which one is used with which modifiers.
const Layout = struct {
    keymap: *c.xkb_keymap,
    state: *c.xkb_state,
    /// The first one with Latin letters. Null when none has them.
    latin: ?u32,
    /// Those that have them, by their number. Asked once, because it looks at every key.
    latin_ones: std.StaticBitSet(layouts_max),
    /// The number of each modifier of `modifier_names`. Finding them by name takes most of the time
    /// of a key.
    modifier_places: ModifierPlaces,

    /// No keymap has more groups than these.
    const layouts_max = 32;

    const modifier_names = .{
        .ctrl = c.XKB_MOD_NAME_CTRL,
        .shift = c.XKB_MOD_NAME_SHIFT,
        .alt = c.XKB_MOD_NAME_ALT,
        .super = c.XKB_MOD_NAME_LOGO,
    };

    const ModifierPlaces = struct { ctrl: u32, shift: u32, alt: u32, super: u32 };

    fn init(context: *c.xkb_context, text: []const u8) Keymap.LoadError!Layout {
        const keymap = c.xkb_keymap_new_from_buffer(
            context,
            text.ptr,
            text.len,
            c.XKB_KEYMAP_FORMAT_TEXT_V1,
            c.XKB_KEYMAP_COMPILE_NO_FLAGS,
        ) orelse return error.BrokenKeymap;
        errdefer c.xkb_keymap_unref(keymap);
        const state = c.xkb_state_new(keymap) orelse return error.OutOfMemory;
        var latin_ones: std.StaticBitSet(layouts_max) = .empty;
        for (0..@min(layouts_max, c.xkb_keymap_num_layouts(keymap))) |index| {
            latin_ones.setValue(index, has_latin(keymap, @intCast(index)));
        }
        const first = latin_ones.findFirstSet();
        var places: ModifierPlaces = undefined;
        inline for (@typeInfo(ModifierPlaces).@"struct".field_names) |field| {
            const name = @field(modifier_names, field);
            @field(places, field) = c.xkb_keymap_mod_get_index(keymap, name);
        }
        return .{
            .keymap = keymap,
            .state = state,
            .latin = if (first) |index| @intCast(index) else null,
            .latin_ones = latin_ones,
            .modifier_places = places,
        };
    }

    fn deinit(layout: *Layout) void {
        c.xkb_state_unref(layout.state);
        c.xkb_keymap_unref(layout.keymap);
        layout.* = undefined;
    }

    fn is_command(layout: *const Layout) bool {
        const held = layout.modifiers(0);
        return held.ctrl or held.alt or held.super;
    }

    /// What is held or locked, without the ones of `consumed`.
    fn modifiers(layout: *const Layout, consumed: u32) stdx.Modifiers {
        var result: stdx.Modifiers = .{};
        const active = c.XKB_STATE_MODS_EFFECTIVE;
        inline for (@typeInfo(@TypeOf(modifier_names)).@"struct".field_names) |field| {
            const index = @field(layout.modifier_places, field);
            const is_held = c.xkb_state_mod_index_is_active(layout.state, index, active) > 0;
            const is_used = index < 32 and consumed >> @intCast(index) & 1 != 0;
            @field(result, field) = is_held and !is_used;
        }
        return result;
    }

    /// Null for a modifier, a dead key and a key that means nothing.
    fn stroke(layout: *const Layout, code: u32) ?stdx.Stroke {
        const own = c.xkb_state_key_get_one_sym(layout.state, code);
        const mode = c.XKB_CONSUMED_MODE_GTK;
        const consumed = c.xkb_state_key_get_consumed_mods2(layout.state, code, mode);
        var used = layout.modifiers(consumed);
        const everything = layout.modifiers(0);
        const latin = layout.latin_symbol(code, own);
        const symbol = if (latin) |found| found.symbol else own;
        if (latin) |found| used.shift = everything.shift and !found.needs_shift;
        // A capital letter is a small one with shift, and so is the tab that goes back.
        const small = c.xkb_keysym_to_lower(symbol);
        const has_case = small != symbol or c.xkb_keysym_to_upper(symbol) != symbol;
        if (has_case or symbol == c.XKB_KEY_ISO_Left_Tab) used.shift = everything.shift;
        return .{ .symbol = symbol_of(small) orelse return null, .modifiers = used };
    }

    const Latin = struct { symbol: u32, needs_shift: bool };

    /// What the key has in the first layout with Latin letters, when the one in use has none. Null
    /// when it is called by what it writes.
    fn latin_symbol(layout: *const Layout, code: u32, own: u32) ?Latin {
        const latin = layout.latin orelse return null;
        const current = c.xkb_state_key_get_layout(layout.state, code);
        if (current < layouts_max and layout.latin_ones.isSet(current)) return null;
        const level = c.xkb_state_key_get_level(layout.state, code, latin);
        const symbol = symbol_at(layout.keymap, code, latin, level) orelse return null;
        const latin_code = c.xkb_keysym_to_utf32(symbol);
        const held = layout.modifiers(0);
        if (!strokes.gives_way(c.xkb_keysym_to_utf32(own), latin_code, held)) return null;
        const alone = symbol_at(layout.keymap, code, latin, 0) orelse symbol;
        return .{ .symbol = symbol, .needs_shift = symbol != alone };
    }

    fn write(layout: *const Layout, code: u32, buffer: []u8) []const u8 {
        if (layout.is_command()) return "";
        const size = c.xkb_state_key_get_utf8(layout.state, code, buffer.ptr, buffer.len);
        return written(buffer, size);
    }
};

/// Looks at the letters themselves, because a layout may have any name.
fn has_latin(keymap: *c.xkb_keymap, layout: u32) bool {
    // Not from the first key that it says, which may be after the last one of ours.
    for (code_first..code_first + key_count) |code| {
        const symbol = symbol_at(keymap, @intCast(code), layout, 0) orelse continue;
        if (symbol >= 'a' and symbol <= 'z') return true;
    }
    return false;
}

fn symbol_at(keymap: *c.xkb_keymap, code: u32, layout: u32, level: u32) ?u32 {
    if (layout >= c.xkb_keymap_num_layouts_for_key(keymap, code)) return null;
    var symbols: [*c]const c.xkb_keysym_t = null;
    const count = c.xkb_keymap_key_get_syms_by_level(keymap, code, layout, level, &symbols);
    return if (count == 1) symbols[0] else null;
}

/// The key of the keypad and the one of the rest of the keyboard are the same for a shortcut. Its
/// digits and signs need nothing, because they are characters.
const keypad = [_][2]u32{
    .{ c.XKB_KEY_KP_Enter, c.XKB_KEY_Return },
    .{ c.XKB_KEY_KP_Tab, c.XKB_KEY_Tab },
    .{ c.XKB_KEY_KP_Home, c.XKB_KEY_Home },
    .{ c.XKB_KEY_KP_Left, c.XKB_KEY_Left },
    .{ c.XKB_KEY_KP_Up, c.XKB_KEY_Up },
    .{ c.XKB_KEY_KP_Right, c.XKB_KEY_Right },
    .{ c.XKB_KEY_KP_Down, c.XKB_KEY_Down },
    .{ c.XKB_KEY_KP_Page_Up, c.XKB_KEY_Page_Up },
    .{ c.XKB_KEY_KP_Page_Down, c.XKB_KEY_Page_Down },
    .{ c.XKB_KEY_KP_End, c.XKB_KEY_End },
    .{ c.XKB_KEY_KP_Insert, c.XKB_KEY_Insert },
    .{ c.XKB_KEY_KP_Delete, c.XKB_KEY_Delete },
    .{ c.XKB_KEY_ISO_Left_Tab, c.XKB_KEY_Tab },
};

/// The last dead key. Version 1.6 of xkbcommon, which Ubuntu 24.04 has, does not give it a name.
const dead_last = 0xfe93;

/// A character has one number here, also when X11 gave it an older one.
fn symbol_of(symbol: u32) ?stdx.Symbol {
    switch (symbol) {
        c.XKB_KEY_NoSymbol, c.XKB_KEY_Multi_key, c.XKB_KEY_Mode_switch, c.XKB_KEY_Num_Lock => {
            return null;
        },
        c.XKB_KEY_Shift_L...c.XKB_KEY_Hyper_R => return null,
        c.XKB_KEY_ISO_Lock...c.XKB_KEY_ISO_Level5_Lock => return null,
        c.XKB_KEY_dead_grave...dead_last => return null,
        else => {},
    }
    for (keypad) |pair| if (pair[0] == symbol) return @fromBackingInt(pair[1]);
    const code = std.math.cast(u21, c.xkb_keysym_to_utf32(symbol)) orelse return null;
    // The ones that erase, end a line or leave have a character too, but not one to write.
    if (code == 0 or is_control(code)) return @fromBackingInt(symbol);
    return .of(code);
}

/// What was written in the buffer, or nothing when it is not a text.
fn written(buffer: []const u8, size: c_int) []const u8 {
    if (size <= 0 or size >= buffer.len) return "";
    const text = buffer[0..@intCast(size)];
    const view = std.unicode.Utf8View.init(text) catch return "";
    var codes = view.iterator();
    while (codes.nextCodepoint()) |code| if (is_control(code)) return "";
    return text;
}

fn is_control(code: u21) bool {
    return code < 0x20 or (code >= 0x7f and code < 0xa0);
}

fn code_of(key: Key) ?u32 {
    const code = @backingInt(key);
    return if (code < key_count) code + code_first else null;
}

fn size_of(descriptor: std.c.fd_t) ?u64 {
    const linux = std.os.linux;
    var found: linux.Statx = undefined;
    const wanted: linux.STATX = .{ .SIZE = true };
    if (std.c.statx(descriptor, "", linux.AT.EMPTY_PATH, wanted, &found) != 0) return null;
    return found.size;
}
