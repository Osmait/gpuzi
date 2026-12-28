//! The fonts of the tests. README.md says where they come from.

pub const latin = @embedFile("latin.ttf");
pub const arabic = @embedFile("arabic.ttf");
pub const emoji = @embedFile("emoji.ttf");
/// Its letters are pictures of 16 pixels in black and white, as in the `.otb` of Terminus.
pub const bits = @embedFile("bits.otb");

/// By their number in `find`.
pub const all = [_][]const u8{ latin, arabic, emoji };

/// Plays the part of the fonts of a computer: the first one after `previous` with the character.
pub fn find(code: u21, is_emoji: bool, previous: ?u32) ?u32 {
    const order: [3]u32 = if (is_emoji) .{ 2, 0, 1 } else .{ 0, 1, 2 };
    var is_after = previous == null;
    for (order) |font| {
        if (is_after and has(font, code)) return font;
        if (previous == font) is_after = true;
    }
    return null;
}

/// Close to what is in each file. A character that is missing there shows as a box.
fn has(font: u32, code: u21) bool {
    return switch (font) {
        0 => code < 0x250 or (code >= 0x1ea0 and code <= 0x1ef9),
        1 => code == ' ' or (code >= 0x600 and code <= 0x6ff),
        2 => code < 0x40 or code == 0x2764 or code >= 0x1f000,
        else => unreachable,
    };
}
