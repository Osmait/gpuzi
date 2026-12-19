//! Text, from bytes to glyphs: what the user sees as a character, directions, lines and shapes
//! (ADR 0015). It knows neither the window nor the graphics card, and gives the same for the same
//! bytes and the same fonts.

pub const Chain = @import("glyph_store.zig").Chain;
pub const Fonts = @import("fonts.zig").Fonts;
pub const Glyph = @import("glyph_store.zig").Glyph;
pub const GlyphStore = @import("glyph_store.zig").GlyphStore;
pub const Lines = @import("lines.zig").Lines;
pub const Measures = @import("fonts.zig").Measures;
pub const Utf8 = @import("utf8.zig").Utf8;
pub const Widths = @import("lines.zig").Widths;
pub const blocks_for = @import("glyph_store.zig").blocks_for;
pub const count = @import("lines.zig").count;
pub const glyphs_per_block = @import("glyph_store.zig").glyphs_per_block;
pub const line_glyphs_max = @import("lines.zig").line_glyphs_max;
pub const parts_per_em = @import("glyph_store.zig").parts_per_em;
pub const size_max = @import("fonts.zig").size_max;
pub const visual = @import("lines.zig").visual;
pub const widths = @import("lines.zig").widths;

test {
    _ = @import("fonts_test.zig");
    _ = @import("glyph_store.zig");
    _ = @import("lines.zig");
    _ = @import("pictures.zig");
    _ = @import("utf8.zig");
}
