//! Letters without a font, for tests: every byte is a glyph half as wide as the size of the text.
//! A line may end after a space or a hyphen, and ends after a line break.

const text = @import("text");
const TextMaker = @import("texts.zig").TextMaker;

pub const PlainText = struct {
    /// How many texts were turned into glyphs, to see that none is without need.
    count: u32 = 0,

    pub const advance = 0.5;
    pub const measures: text.Measures = .{ .ascent = 0.75, .descent = 0.25, .line_gap = 0 };

    pub fn maker(plain: *PlainText) TextMaker {
        return .{ .context = plain, .compose = &compose, .measures = &measures_of };
    }

    fn compose(
        context: *anyopaque,
        bytes: []const u8,
        family: u8,
        storage: []text.Glyph,
    ) error{GlyphsFull}!u32 {
        const plain: *PlainText = @ptrCast(@alignCast(context));
        plain.count += 1;
        if (bytes.len > storage.len) return error.GlyphsFull;
        for (bytes, storage[0..bytes.len]) |byte, *glyph| glyph.* = .{
            .name = .{ .index = byte, .font = family },
            .advance = advance,
            .x = 0,
            .y = 0,
            .flags = .{
                .is_space = byte == ' ' or byte == '\n',
                .may_end = byte == ' ' or byte == '-',
                .must_end = byte == '\n',
                .is_break = byte == '\n',
            },
            .level = 0,
            .size = 1,
        };
        return @intCast(bytes.len);
    }

    fn measures_of(_: *anyopaque, _: u8) text.Measures {
        return measures;
    }
};
