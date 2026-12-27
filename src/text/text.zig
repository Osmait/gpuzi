//! Text, from bytes to glyphs: what the user sees as a character, directions, lines and shapes
//! (ADR 0015). It knows neither the window nor the graphics card, and gives the same for the same
//! bytes and the same fonts.

/// Makes a picture smaller, by the average of what each of its pixels covers.
pub const resize_picture = @import("pictures.zig").resize;
pub const PicturePart = @import("pictures.zig").Target.Part;
pub const PictureSource = @import("pictures.zig").Source;
pub const PictureTarget = @import("pictures.zig").Target;
pub const Bidi = @import("bidi.zig").Bidi;
pub const Chain = @import("glyph_store.zig").Chain;
pub const Composer = @import("composer.zig").Composer;
pub const ComposerLimits = @import("composer.zig").Limits;
pub const Direction = @import("bidi.zig").Direction;
pub const FontFeature = @import("fonts.zig").Feature;
pub const FontFile = @import("fonts.zig").FontFile;
pub const FontId = @import("fonts.zig").FontId;
pub const FontSource = @import("composer.zig").FontSource;
pub const Fonts = @import("fonts.zig").Fonts;
pub const Glyph = @import("glyph_store.zig").Glyph;
pub const GlyphStore = @import("glyph_store.zig").GlyphStore;
pub const Grapheme = @import("grapheme.zig").Grapheme;
pub const Graphemes = @import("grapheme.zig").Graphemes;
pub const grapheme_start_before = @import("grapheme.zig").start_before;
pub const Level = @import("bidi.zig").Level;
pub const LineBreak = @import("line_break.zig").LineBreak;
pub const LineBreaks = @import("line_break.zig").LineBreaks;
pub const Letters = @import("caret.zig").Letters;
pub const LettersStorage = @import("caret.zig").Storage;
pub const Line = @import("lines.zig").Line;
pub const Lines = @import("lines.zig").Lines;
pub const Bitmap = @import("fonts.zig").Bitmap;
pub const Measures = @import("fonts.zig").Measures;
pub const Name = @import("glyph_store.zig").Name;
pub const PngReader = @import("fonts.zig").PngReader;
pub const Paragraph = @import("bidi.zig").Paragraph;
pub const Run = @import("bidi.zig").Run;
pub const Script = @import("script.zig").Script;
pub const ScriptRun = @import("script.zig").ScriptRun;
pub const Scripts = @import("script.zig").Scripts;
pub const Span = @import("composer.zig").Span;
pub const Utf8 = @import("utf8.zig").Utf8;
pub const Widths = @import("lines.zig").Widths;
pub const Word = @import("word.zig").Word;
pub const Words = @import("word.zig").Words;
pub const Written = @import("composer.zig").Written;
pub const blocks_for = @import("glyph_store.zig").blocks_for;
pub const count = @import("lines.zig").count;
pub const ends_with_break = @import("caret.zig").ends_with_break;
pub const glyphs_per_block = @import("glyph_store.zig").glyphs_per_block;
pub const is_emoji = @import("emoji.zig").is_emoji;
pub const level_max = @import("bidi.zig").level_max;
pub const letters_of = @import("caret.zig").letters_of;
pub const line_glyphs_max = @import("lines.zig").line_glyphs_max;
pub const letter_at = @import("caret.zig").letter_at;
pub const offset_at = @import("caret.zig").offset_at;
pub const parts_per_em = @import("glyph_store.zig").parts_per_em;
pub const reorder = @import("lines.zig").reorder;
pub const shortened = @import("lines.zig").shortened;
pub const shortened_before = @import("lines.zig").shortened_before;
pub const font_features_max = @import("fonts.zig").features_max;
pub const size_max = @import("fonts.zig").size_max;
pub const steps_per_pixel = @import("fonts.zig").steps_per_pixel;
pub const unicode_version = @import("unicode.zig").version;
pub const visual = @import("lines.zig").visual;
pub const widths = @import("lines.zig").widths;
pub const x_of = @import("caret.zig").x_of;

test {
    _ = @import("bidi.zig");
    _ = @import("bidi_sequence.zig");
    _ = @import("caret.zig");
    _ = @import("composer_test.zig");
    _ = @import("emoji.zig");
    _ = @import("fonts_test.zig");
    _ = @import("glyph_store.zig");
    _ = @import("grapheme.zig");
    _ = @import("kept_glyphs.zig");
    _ = @import("line_break.zig");
    _ = @import("lines.zig");
    _ = @import("mirrored.zig");
    _ = @import("pictures.zig");
    _ = @import("properties.zig");
    _ = @import("script.zig");
    _ = @import("unicode.zig");
    _ = @import("utf8.zig");
    _ = @import("word.zig");
}
