//! The emoji of Apple that look to the other side, such as a person who runs to the right. Their
//! font has only one of both, and says of the other that it is the first one turned around.
//! FreeType knows that mark and HarfBuzz does not.

const std = @import("std");

const header_size = 8;
/// Of a strike, before the places of its glyphs.
const strike_header_size = 4;
/// Of a glyph: where it goes, and of which kind its picture is.
const glyph_header_size = 8;
/// A glyph may only say that it is as another one, which says it too.
const steps_max = 8;
/// The font of Apple has nine.
const strikes_max = 64;

/// The glyph whose picture has to be turned around, or null for one that has its own or none.
/// `table` is the `sbix` of a font, where any byte may be wrong.
pub fn source_of(table: []const u8, glyph: u32) ?u32 {
    const strike = largest_strike(table) orelse return null;
    var found = glyph;
    var is_turned = false;
    for (0..steps_max) |_| {
        const at = @as(u64, strike_header_size) + @as(u64, found) * 4;
        const start = read(u32, strike, at) orelse return null;
        const end = read(u32, strike, at + 4) orelse return null;
        if (end < start or end - start < glyph_header_size) return null;
        const kind = read(u32, strike, @as(u64, start) + 4) orelse return null;
        switch (kind) {
            tag("flip") => is_turned = !is_turned,
            tag("dupe") => {},
            else => return if (is_turned) found else null,
        }
        found = read(u16, strike, @as(u64, start) + glyph_header_size) orelse return null;
    }
    return null;
}

/// From where it starts to the end of the table. HarfBuzz gives the pictures of the same one.
fn largest_strike(table: []const u8) ?[]const u8 {
    const count = read(u32, table, 4) orelse return null;
    var best: ?[]const u8 = null;
    var size_best: u16 = 0;
    for (0..@min(count, strikes_max)) |index| {
        const start = read(u32, table, header_size + @as(u64, index) * 4) orelse return null;
        const size = read(u16, table, start) orelse return null;
        if (size <= size_best) continue;
        size_best = size;
        best = table[start..];
    }
    return best;
}

fn tag(comptime name: *const [4]u8) u32 {
    return comptime std.mem.readInt(u32, name, .big);
}

fn read(comptime Number: type, bytes: []const u8, at: u64) ?Number {
    if (at + @sizeOf(Number) > bytes.len) return null;
    return std.mem.readInt(Number, bytes[@intCast(at)..][0..@sizeOf(Number)], .big);
}

const expect_equal = std.testing.expectEqual;

/// A table with a large strike that has these glyphs, between two small ones that have nothing.
fn table_of(room: []u8, glyphs: []const struct { *const [4]u8, u16 }) []const u8 {
    var table: std.ArrayList(u8) = .initBuffer(room);
    const small = header_size + 3 * 4;
    const large = small + strike_header_size;
    for ([_]u32{ 1 << 16 | 1, 3, small, large, small }) |word| put(&table, u32, word);
    put(&table, u32, 20 << 16 | 72);
    put(&table, u32, 160 << 16 | 72);
    const places = strike_header_size + (glyphs.len + 1) * 4;
    for (0..glyphs.len + 1) |index| put(&table, u32, @intCast(places + index * 10));
    for (glyphs) |glyph| {
        put(&table, u32, 0);
        table.appendSliceAssumeCapacity(glyph[0]);
        put(&table, u16, glyph[1]);
    }
    return table.items;
}

fn put(table: *std.ArrayList(u8), comptime Number: type, value: Number) void {
    std.mem.writeInt(Number, table.addManyAsArrayAssumeCapacity(@sizeOf(Number)), value, .big);
}

test "mirrored: a glyph that is another one turned around says which one" {
    var room: [256]u8 = undefined;
    const table = table_of(&room, &.{
        .{ "png ", 0 }, // 0
        .{ "flip", 0 }, // 1
        .{ "dupe", 0 }, // 2, whose picture HarfBuzz finds
        .{ "dupe", 1 }, // 3
        .{ "flip", 2 }, // 4
        .{ "flip", 1 }, // 5, turned twice
        .{ "flip", 6 }, // 6, of itself
        .{ "flip", 99 }, // 7
    });
    const expected = [_]?u32{ null, 0, null, 0, 0, null, null, null, null };
    for (expected, 0..) |source, glyph| {
        try expect_equal(source, source_of(table, @intCast(glyph)));
    }
    try expect_equal(null, source_of(table, std.math.maxInt(u32)));
    // Cut anywhere, it has less and nothing else happens.
    for (0..table.len) |size| for (0..expected.len) |glyph| {
        const source = source_of(table[0..size], @intCast(glyph)) orelse continue;
        try expect_equal(0, source);
    };
}

test "mirrored: no byte of a table can break it" {
    var room: [256]u8 = undefined;
    const table = table_of(&room, &.{ .{ "png ", 0 }, .{ "flip", 0 }, .{ "dupe", 1 } });
    const bytes = room[0..table.len];
    for (bytes) |*byte| {
        const before = byte.*;
        defer byte.* = before;
        for ([_]u8{ 0, 1, 0x7f, 0xff }) |wrong| {
            byte.* = wrong;
            for (0..5) |glyph| _ = source_of(bytes, @intCast(glyph));
        }
    }
}
