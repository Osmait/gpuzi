//! What is written with the fonts that a Mac has. No other system runs it.

const std = @import("std");
const text = @import("text");
const AppFonts = @import("app_fonts.zig").AppFonts;

test "mac only: the letters of other languages are seen with the fonts of the computer" {
    var fonts: AppFonts = undefined;
    try fonts.init(std.testing.allocator, .{});
    defer fonts.deinit(std.testing.allocator);
    // The first ones have a font of the system that nobody can draw with, several times.
    for ([_][]const u8{
        "这是我们今天在北京写的一句话",
        "這是我們今天在臺北寫的一句話",
        "今日は東京で手紙を書きました",
        "오늘 서울에서 편지를 썼습니다",
        "كتبت رسالة اليوم",
        "आज मैंने पत्र लिखा",
        "วันนี้ฉันเขียนจดหมาย",
        "Сегодня я написал письмо",
        // These are in no list of the system, which only gives them for a letter.
        "ދިވެހިރާއްޖެ",
        "ⵜⴰⵎⴰⵣⵉⵖⵜ",
        "ᱥᱟᱱᱛᱟᱲᱤ",
        "ꯃꯤꯇꯩꯂꯣꯟ",
        "ꆈꌠꉙ",
        "ߒߞߏ",
        "搭𨋢上樓",
    }) |bytes| {
        var room: [256]text.Glyph = undefined;
        const written: text.Written = .{ .bytes = bytes };
        const count = try fonts.composer.compose(written, &room);
        for (room[0..count]) |glyph| {
            if (glyph.name.index != 0) continue;
            std.debug.print("a letter is missing in: {s}\n", .{bytes});
            return error.LetterMissing;
        }
    }
}

test "mac only: no circle is added to a word of Marathi that is well written" {
    var fonts: AppFonts = undefined;
    try fonts.init(std.testing.allocator, .{});
    defer fonts.deinit(std.testing.allocator);
    var room: [16]text.Glyph = undefined;
    // A mark without its letter has one, which is how the circle of this font is known.
    const mark = "\u{945}";
    try std.testing.expectEqual(2, try fonts.composer.compose(.{ .bytes = mark }, &room));
    const circle = room[0].name;
    for ([_]struct { []const u8, bool }{
        .{ "\u{905}\u{945}\u{92a}", false },
        .{ "\u{905}\u{200d}\u{945}\u{915}", false },
        .{ "\u{915}\u{945}", false },
        // These are mistakes, and are seen as ones.
        .{ "\u{905}\u{93e}", true },
        .{ "\u{90f}\u{945}", true },
    }) |case| {
        const count = try fonts.composer.compose(.{ .bytes = case[0] }, &room);
        const has_circle = for (room[0..count]) |glyph| {
            if (std.meta.eql(glyph.name, circle)) break true;
        } else false;
        try std.testing.expectEqual(case[1], has_circle);
    }
}
