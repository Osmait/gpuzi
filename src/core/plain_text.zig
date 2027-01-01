//! Letters without a font, for tests: every byte is a glyph half as wide as the size of the text.
//! A line may end after a space or a hyphen, and ends where a paragraph does.

const text = @import("text");
const ends_paragraph = @import("sections.zig").ends_paragraph;
const TextMaker = @import("texts.zig").TextMaker;

pub const PlainText = struct {
    /// How many texts were turned into glyphs, to see that none is without need.
    count: u32 = 0,
    /// And how many bytes, all together.
    bytes_count: u64 = 0,
    /// Every letter, and the paragraphs.
    is_right_to_left: bool = false,

    pub const advance = 0.5;
    pub const measures: text.Measures = .{ .ascent = 0.75, .descent = 0.25, .line_gap = 0 };

    pub fn maker(plain: *PlainText) TextMaker {
        return .{
            .context = plain,
            .compose = &compose,
            .ellipsis = &ellipsis,
            .measures = &measures_of,
        };
    }

    fn compose(
        context: *anyopaque,
        written: text.Written,
        storage: []text.Glyph,
    ) error{GlyphsFull}!u32 {
        const plain: *PlainText = @ptrCast(@alignCast(context));
        plain.count += 1;
        const bytes = written.bytes;
        plain.bytes_count += bytes.len;
        if (bytes.len > storage.len) return error.GlyphsFull;
        for (bytes, storage[0..bytes.len], 0..) |byte, *glyph, offset| glyph.* = .{
            .name = .{ .index = byte, .font = look_at(written, offset)[0] },
            .advance = advance * look_at(written, offset)[1] + written.spacing,
            .x = 0,
            .y = 0,
            .flags = .{
                .is_space = byte == ' ' or ends_paragraph(bytes, @intCast(offset + 1)),
                .may_end = byte == ' ' or byte == '-',
                .must_end = ends_paragraph(bytes, @intCast(offset + 1)),
                .is_break = ends_paragraph(bytes, @intCast(offset + 1)),
                .is_right_to_left = plain.is_right_to_left,
            },
            .level = @intFromBool(plain.is_right_to_left),
            .size = 1,
        };
        return @intCast(bytes.len);
    }

    fn look_at(written: text.Written, offset: usize) struct { u8, f32 } {
        const place = written.base + offset;
        for (written.spans) |span| {
            if (place >= span.start and place < span.end) return .{ span.family, span.scale };
        }
        return .{ written.family, 1 };
    }

    /// As wide as any other letter.
    fn ellipsis(_: *anyopaque, family: u8) text.Glyph {
        return .{
            .name = .{ .index = '~', .font = family },
            .advance = advance,
            .x = 0,
            .y = 0,
            .flags = .{},
            .level = 0,
        };
    }

    fn measures_of(_: *anyopaque, _: u8) text.Measures {
        return measures;
    }
};
