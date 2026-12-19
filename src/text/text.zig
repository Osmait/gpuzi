//! Text, from bytes to glyphs: what the user sees as a character, directions, lines and shapes
//! (ADR 0015). It knows neither the window nor the graphics card, and gives the same for the same
//! bytes and the same fonts.

pub const Fonts = @import("fonts.zig").Fonts;
pub const Utf8 = @import("utf8.zig").Utf8;

test {
    _ = @import("fonts_test.zig");
    _ = @import("glyph_store.zig");
    _ = @import("lines.zig");
    _ = @import("pictures.zig");
    _ = @import("utf8.zig");
}
