//! The shortcuts in each layout that comes with a Mac. They are asked for what they write, and none
//! is chosen, so the one of the person stays.

const std = @import("std");
const stdx = @import("stdx");
const cf = @import("core_foundation.zig");
const keys = @import("keys.zig");
const objc = stdx.objc;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// The layouts of the system, asked without choosing any of them.
const AllLayouts = struct {
    list: cf.Ref,
    bytes: [*]const u8 = undefined,
    name: [120]u8 = undefined,
    kind: keys.Layout = undefined,

    extern fn TISCreateInputSourceList(?cf.Ref, u8) callconv(.c) ?cf.Ref;
    extern fn TISGetInputSourceProperty(cf.Ref, cf.Ref) callconv(.c) ?cf.Ref;
    extern const kTISPropertyUnicodeKeyLayoutData: cf.Ref;
    extern const kTISPropertyInputSourceID: cf.Ref;
    extern const kTISPropertyInputSourceIsASCIICapable: cf.Ref;
    extern fn CFDataGetBytePtr(cf.Ref) callconv(.c) [*]const u8;
    extern fn LMGetKbdType() callconv(.c) u8;
    extern fn UCKeyTranslate(
        layout: [*]const u8,
        code: u16,
        action: u16,
        held: u32,
        keyboard: u32,
        options: u32,
        dead: *u32,
        room: usize,
        count: *usize,
        units: [*]u16,
    ) callconv(.c) i32;

    const command: u32 = 1;
    const shift: u32 = 2;

    /// False for an input method, which writes with the layout of another.
    fn read(all: *AllLayouts, index: isize) bool {
        const source = cf.CFArrayGetValueAtIndex(all.list, index);
        const data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) orelse
            return false;
        all.bytes = CFDataGetBytePtr(data);
        const name = TISGetInputSourceProperty(source, kTISPropertyInputSourceID).?;
        _ = cf.CFStringGetCString(name, &all.name, all.name.len, cf.string_utf8);
        const said = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable);
        const has_latin = cf.CFBooleanGetValue(said orelse return false) != 0;
        var rooms: [2][16]u8 = undefined;
        const code = keys.code_of_c;
        const is_moved = !std.mem.eql(
            u8,
            all.given(code, 0, &rooms[0]),
            all.given(code, command, &rooms[1]),
        );
        all.kind = if (!has_latin) .other else if (is_moved) .latin_moved else .latin;
        return true;
    }

    fn given(all: *const AllLayouts, code: u16, held: u32, room: *[16]u8) []const u8 {
        const no_dead_keys = 1;
        var dead: u32 = 0;
        var count: usize = 0;
        var units: [4]u16 = undefined;
        const keyboard = LMGetKbdType();
        const failure = UCKeyTranslate(
            all.bytes,
            code,
            0,
            held,
            keyboard,
            no_dead_keys,
            &dead,
            units.len,
            &count,
            &units,
        );
        if (failure != 0) return "";
        return room[0 .. std.unicode.utf16LeToUtf8(room, units[0..count]) catch return ""];
    }

    fn expect_stroke(all: *const AllLayouts, code: u16) !void {
        var rooms: [4][16]u8 = undefined;
        const own: keys.Given = .{
            .alone = all.given(code, 0, &rooms[0]),
            .shifted = all.given(code, 0, &rooms[1]),
        };
        const asked: keys.Given = .{
            .alone = all.given(code, command, &rooms[2]),
            .shifted = all.given(code, command, &rooms[3]),
        };
        if (asked.alone.len != 1 or asked.alone[0] <= ' ' or asked.alone[0] > '~') return;
        const sign = std.ascii.toLower(asked.alone[0]);
        // A sign that everybody can write is its own in all of them (ADR 0020), but not where the
        // whole layout is another one.
        const is_sign = own.alone.len == 1 and !std.ascii.isAlphabetic(own.alone[0]);
        const stays = is_sign and !std.ascii.isAlphabetic(sign) and all.kind != .latin_moved;
        const held: stdx.Modifiers = .{ .super = true };
        const wanted: stdx.Stroke = .{
            .symbol = .of(if (stays) own.alone[0] else sign),
            .modifiers = held,
        };
        const heard = keys.stroke_in(all.kind, code, own, asked, held);
        errdefer std.debug.print("{s}, the key {d} that writes {s}: with command {s}\n", .{
            std.mem.sliceTo(&all.name, 0), code, own.alone, asked.alone,
        });
        try expect_equal(wanted, heard orelse return error.NotHeard);
        // Without command it is what it was.
        const ctrl: stdx.Modifiers = .{ .ctrl = true };
        if (all.kind != .other) {
            try expect_equal(
                keys.stroke_of(code, own, null, ctrl),
                keys.stroke_in(all.kind, code, own, asked, ctrl),
            );
        }
    }
};

/// Whether the second one is the first one with shift, as the system knows it in some language.
fn is_capital_of(small: []const u8, capital: []const u8) bool {
    if (small.len == 0 or std.mem.eql(u8, small, capital)) return false;
    var ended: [20]u8 = @splat(0);
    @memcpy(ended[0..capital.len], capital);
    const text = objc.send(objc.Id, objc.class("NSString"), "stringWithUTF8String:", .{
        @as([*:0]const u8, ended[0..capital.len :0]),
    });
    inline for (.{ "en", "tr" }) |language| {
        const locale = objc.send(objc.Id, objc.class("NSLocale"), "localeWithLocaleIdentifier:", .{
            objc.string(language),
        });
        const lower = objc.send(objc.Id, text, "lowercaseStringWithLocale:", .{locale});
        if (std.mem.eql(u8, small, objc.bytes_of(lower))) return true;
    }
    return false;
}

test "mac keys: the small letter of each capital one is the one that the system knows" {
    var known: u32 = 0;
    for (0..std.math.maxInt(u21)) |number| {
        const code: u21 = @intCast(number);
        const small = stdx.small_of(code);
        if (small == code) continue;
        const pool: objc.Pool = .start();
        defer pool.end();
        var rooms: [2][4]u8 = undefined;
        const capital = rooms[0][0..try std.unicode.utf8Encode(code, &rooms[0])];
        errdefer std.debug.print("{x} is not {x}\n", .{ code, small });
        const said = rooms[1][0..try std.unicode.utf8Encode(small, &rooms[1])];
        try expect(is_capital_of(said, capital));
        known += 1;
    }
    try expect(known > 500);
}

test "mac keys: in every layout a letter with shift is that letter, and shift counts" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var all: AllLayouts = .{ .list = AllLayouts.TISCreateInputSourceList(null, 1).? };
    defer cf.CFRelease(all.list);
    var count: u32 = 0;
    var wrong: u32 = 0;
    const held: stdx.Modifiers = .{ .ctrl = true, .shift = true };
    for (0..@intCast(cf.CFArrayGetCount(all.list))) |index| {
        if (!all.read(@intCast(index))) continue;
        for (0..51) |place| {
            const code: u16 = @intCast(place);
            if (keys.key_of(code) == null) continue;
            var rooms: [2][16]u8 = undefined;
            const own: keys.Given = .{
                .alone = all.given(code, 0, &rooms[0]),
                .shifted = all.given(code, AllLayouts.shift, &rooms[1]),
            };
            if (!is_capital_of(own.alone, own.shifted)) continue;
            if (try std.unicode.utf8CountCodepoints(own.alone) != 1) continue;
            count += 1;
            const letter = try std.unicode.utf8Decode(own.alone);
            const wanted: stdx.Stroke = .{ .symbol = .of(letter), .modifiers = held };
            const heard = keys.stroke_of(code, own, null, held);
            if (std.meta.eql(@as(?stdx.Stroke, wanted), heard)) continue;
            wrong += 1;
            std.debug.print("{s}: {s} and {s}\n", .{
                std.mem.sliceTo(&all.name, 0), own.alone, own.shifted,
            });
        }
    }
    try expect_equal(0, wrong);
    try expect(count > 1_000);
}

test "mac keys: in every layout a key with command is the one of the system" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var all: AllLayouts = .{ .list = AllLayouts.TISCreateInputSourceList(null, 1).? };
    defer cf.CFRelease(all.list);
    var count: u32 = 0;
    for (0..@intCast(cf.CFArrayGetCount(all.list))) |index| {
        if (!all.read(@intCast(index))) continue;
        count += 1;
        // The ones that write: the letters, the numbers and the signs.
        for (0..51) |code| {
            if (keys.key_of(@intCast(code)) != null) try all.expect_stroke(@intCast(code));
        }
    }
    try expect(count > 100);
}
