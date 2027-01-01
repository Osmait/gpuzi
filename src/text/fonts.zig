//! The fonts that are open: their measures, the glyphs of a piece of text, and the picture of each
//! glyph. HarfBuzz and FreeType are known only here (ADR 0015).
//!
//! Lengths are in "em", the size of the font, so nothing here changes with the size of a text.

const std = @import("std");
const c = @import("libraries");
const kept_glyphs = @import("kept_glyphs.zig");
const mirrored = @import("mirrored.zig");
const pictures = @import("pictures.zig");
const stdx = @import("stdx");
const KeptGlyphs = kept_glyphs.KeptGlyphs;
const assert = stdx.assert;

/// Bytes of one piece. Longer ones are cut by whoever calls, where a word ends if possible.
pub const piece_size_max = 1_024;
/// In pixels, of a picture. Larger ones would not fit in the atlas anyway: `Fonts.trace` gives the
/// outline of a letter, which has no size.
pub const size_max = 512;
/// Places between two pixels where a glyph may start.
pub const steps_per_pixel = 4;

pub const Limits = struct {
    /// Fonts open at the same time, those of the app and those that fill in what they lack.
    fonts: u32 = 32,
    /// What FreeType may use for all of them, in bytes.
    heap_size: u32 = 4 << 20,
    /// What is remembered of the glyphs of texts that left the screen, in bytes. The oldest are
    /// forgotten first. A letter takes some 18, and nothing is remembered with zero.
    kept_size: u32 = 1 << 20,
};

/// What each one takes.
pub const limit_rules = .{
    .fonts = stdx.LimitRule{ .most = std.math.maxInt(u8) },
    .heap_size = stdx.LimitRule{
        .least = stdx.BoundedHeap.size_least,
        .most = stdx.BoundedHeap.size_most,
    },
    .kept_size = stdx.LimitRule.any,
};

/// The bytes of a font file. They have to stay while the font is open.
pub const FontFile = struct {
    bytes: []const u8,
    /// Which font of the file, and in the upper 16 bits which style of it, as Fontconfig says.
    index: u32 = 0,
};

pub const FontId = enum(u8) { _ };

/// Reads the pictures of a font, which are PNG files inside of it. This layer has no reader, and a
/// FreeType may have been built without one, as the one that gpuzi compiles is (ADR 0143).
pub const PngReader = struct {
    /// Null when it is not a file that it can read.
    measure: *const fn (file: []const u8) ?Measured,
    /// Red, green, blue and alpha, with the colors multiplied by it. False when it is damaged.
    read: *const fn (file: []const u8, room: []u8, pixels: []u8) bool,

    pub const Measured = struct { width: u32, height: u32, room_size: u64 };
};

pub const Direction = enum { left_to_right, right_to_left };

/// One glyph to draw, in pixels of the screen.
pub const Sketch = struct {
    glyph: u32,
    /// Size of the font, in 64ths of a pixel.
    size_64: u32,
    /// How far from a whole pixel it starts, in steps to the right.
    step: u2 = 0,
    /// Three columns for each pixel: its red, its green and its blue stripe. Not for pictures.
    is_striped: bool = false,
};

/// The picture of a glyph. Its bytes are good until the next call.
pub const Bitmap = struct {
    /// In columns, of which a striped letter has three for each pixel.
    width: u32,
    height: u32,
    /// From the place of the glyph on its line to the corner of the picture: right and down.
    left: i32,
    top: i32,
    /// Red, green, blue and alpha, with the colors multiplied by it. If not, one byte of coverage.
    is_picture: bool,
    pixels: []const u8,
};

/// Above and below the line where the letters stand, both positive.
pub const Measures = struct { ascent: f32, descent: f32, line_gap: f32 };

pub const Piece = struct {
    /// Everything around it too: the shape of a letter may depend on its neighbours.
    text: []const u8,
    offset: u32,
    size: u32,
    direction: Direction,
    /// Of ISO 15924, such as "Latn".
    script: [4]u8,
    features: []const Feature = &.{},
};

/// Something that a font can do and that a text turns on or off, by its name in OpenType: "tnum"
/// for digits that are all as wide, or "calt" with a zero for a font of code without its joined
/// arrows. A font without it stays as it was.
pub const Feature = struct {
    tag: [4]u8,
    /// Zero turns it off. Some have more than one form, and this says which.
    value: u32 = 1,
};

/// More than any font needs at once.
pub const features_max = 16;
/// And the ones that the letters of a text with space between them cannot have.
pub const piece_features_max = features_max + 3;

pub const Glyph = struct {
    /// Inside its font. Zero is the box that says that something is missing.
    index: u32,
    /// Where the bytes that it draws start in the text. Several glyphs may share them.
    cluster: u32,
    advance: f32,
    /// From where it would be, to the right and up.
    x: f32,
    y: f32,
};

const Font = struct {
    shaping: *c.hb_font_t,
    drawing: c.FT_Face,
    units_per_em: f32,
    measures: Measures,
    /// It has pictures of one size instead of outlines.
    has_pictures: bool,
    /// The last size asked to FreeType, in 64ths of a pixel.
    size_64: u32 = 0,
};

/// How far an outline reaches from where its letter stands, for a font of size one.
pub const Reach = struct {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    /// What it covers twice is empty.
    is_even_odd: bool,
};

/// Passes on to a pen what FreeType says of an outline.
fn OutlineFollower(comptime Pen: type) type {
    return struct {
        pen: Pen,
        /// The size of a unit of the font.
        part: f32,
        failure: ?Failure = null,

        const Self = @This();
        const Failure = @typeInfo(@typeInfo(
            @TypeOf(@typeInfo(Pen).pointer.child.close),
        ).@"fn".return_type.?).error_union.error_set;

        const functions: c.FT_Outline_Funcs = .{
            .move_to = &move,
            .line_to = &line,
            .conic_to = &quadratic,
            .cubic_to = &cubic,
            .shift = 0,
            .delta = 0,
        };

        fn point(follower: *const Self, at: *const c.FT_Vector) [2]f32 {
            const across: f32 = @floatFromInt(at.x);
            const up: f32 = @floatFromInt(at.y);
            return .{ across * follower.part, -up * follower.part };
        }

        fn from(user: ?*anyopaque) *Self {
            return @ptrCast(@alignCast(user.?));
        }

        /// Anything but zero ends the walk.
        fn pass(follower: *Self, result: Failure!void) c_int {
            result catch |failure| {
                follower.failure = failure;
                return 1;
            };
            return 0;
        }

        fn move(to: [*c]const c.FT_Vector, user: ?*anyopaque) callconv(.c) c_int {
            const follower = from(user);
            if (follower.pass(follower.pen.close()) != 0) return 1;
            return follower.pass(follower.pen.move(follower.point(to)));
        }

        fn line(to: [*c]const c.FT_Vector, user: ?*anyopaque) callconv(.c) c_int {
            const follower = from(user);
            return follower.pass(follower.pen.line(follower.point(to)));
        }

        fn quadratic(
            by: [*c]const c.FT_Vector,
            to: [*c]const c.FT_Vector,
            user: ?*anyopaque,
        ) callconv(.c) c_int {
            const follower = from(user);
            return follower.pass(follower.pen.quadratic(follower.point(by), follower.point(to)));
        }

        fn cubic(
            first: [*c]const c.FT_Vector,
            second: [*c]const c.FT_Vector,
            to: [*c]const c.FT_Vector,
            user: ?*anyopaque,
        ) callconv(.c) c_int {
            const follower = from(user);
            return follower.pass(follower.pen.cubic(
                follower.point(first),
                follower.point(second),
                follower.point(to),
            ));
        }
    };
}

/// How many letters HarfBuzz looks at on each side of a piece.
const neighbours_max = 5;

/// All that decides the glyphs of a piece, as bytes that can be compared: this, its features, and
/// its text with its neighbours. Where it is in the paragraph changes nothing.
const KeyHead = extern struct {
    font: u8,
    direction: u8,
    script: [4]u8,
    /// Bytes of the neighbours before it. Those after it are the rest.
    before: u8,
    features_count: u8,
    size: u16,

    const neighbours_size_max = 4 * neighbours_max;
    const size_max_all = @sizeOf(KeyHead) + piece_features_max * feature_size +
        neighbours_size_max + piece_size_max + neighbours_size_max;
    const feature_size = 8;

    comptime {
        // Nothing between them that nobody wrote.
        assert(@sizeOf(KeyHead) == 10);
    }

    fn write(storage: *[size_max_all]u8, id: FontId, piece: Piece) []const u8 {
        assert(piece.features.len <= piece_features_max);
        const start = neighbours_before(piece.text, piece.offset);
        const end = neighbours_after(piece.text, piece.offset + piece.size);
        const head: KeyHead = .{
            .font = @backingInt(id),
            .direction = @backingInt(piece.direction),
            .script = piece.script,
            .before = @intCast(piece.offset - start),
            .features_count = @intCast(piece.features.len),
            .size = @intCast(piece.size),
        };
        storage[0..@sizeOf(KeyHead)].* = std.mem.toBytes(head);
        var size: u32 = @sizeOf(KeyHead);
        for (piece.features) |feature| {
            storage[size..][0..4].* = feature.tag;
            std.mem.writeInt(u32, storage[size + 4 ..][0..4], feature.value, .little);
            size += feature_size;
        }
        const around = piece.text[start..end];
        @memcpy(storage[size..][0..around.len], around);
        return storage[0 .. size + around.len];
    }

    /// Where the letters that are looked at before a piece start. In bytes that are not text it is
    /// more than what HarfBuzz reads, and never less.
    fn neighbours_before(text: []const u8, offset: u32) u32 {
        var start = offset;
        for (0..neighbours_max) |_| {
            const end = start;
            while (start > 0) {
                start -= 1;
                if (!continues(text[start]) or end - start == 4) break;
            }
        }
        assert(offset - start <= neighbours_size_max);
        return start;
    }

    fn neighbours_after(text: []const u8, offset: u32) u32 {
        var end = offset;
        for (0..neighbours_max) |_| {
            const start = end;
            while (end < text.len) {
                end += 1;
                if (end - start == 4 or end == text.len or !continues(text[end])) break;
            }
        }
        assert(end - offset <= neighbours_size_max);
        return end;
    }

    /// Whether it is not the first byte of a letter.
    fn continues(byte: u8) bool {
        return byte & 0xc0 == 0x80;
    }
};

/// The largest picture of a glyph, with room for what leaves its size.
const picture_side_max = 2 * size_max;

pub const Error = error{ BadFont, TooManyFonts, OutOfMemory };

pub const Fonts = struct {
    heap: stdx.BoundedHeap,
    /// FreeType keeps its address.
    memory: c.struct_FT_MemoryRec_,
    library: c.FT_Library,
    buffer: *c.hb_buffer_t,
    fonts: []Font,
    count: u32 = 0,
    /// What HarfBuzz answered before. No font is closed while others are open, so what is here is
    /// always of the font that it says.
    kept: KeptGlyphs,
    /// For tests, which compare what is kept with a new answer.
    avoids_kept: bool = false,
    /// How many times HarfBuzz was asked, for tests.
    pieces_count: u64 = 0,
    /// The same with those that did not need HarfBuzz.
    wanted_count: u64 = 0,
    /// Where pictures are made smaller.
    pixels: []u8,
    /// What the numbers of those pictures have to be. In a font they are those of sRGB.
    colors: stdx.Colors = .srgb,
    /// For what FreeType cannot read.
    png: ?PngReader = null,
    /// For tests, which compare it with what FreeType reads.
    avoids_pictures_of_freetype: bool = false,

    /// In place, because FreeType keeps pointers to it.
    pub fn init(
        fonts: *Fonts,
        allocator: std.mem.Allocator,
        limits: Limits,
    ) std.mem.Allocator.Error!void {
        assert(limits.fonts > 0);
        assert(limits.fonts <= std.math.maxInt(u8));
        fonts.* = .{
            .heap = try .init(allocator, limits.heap_size),
            .memory = .{ .user = fonts, .alloc = &alloc, .free = &free, .realloc = &realloc },
            .library = null,
            .buffer = undefined,
            .kept = undefined,
            .fonts = undefined,
            .pixels = undefined,
        };
        errdefer fonts.heap.deinit(allocator);
        fonts.fonts = try stdx.reserve(allocator, Font, limits.fonts);
        errdefer stdx.release(allocator, fonts.fonts);
        fonts.pixels = try stdx.reserve(allocator, u8, picture_side_max * picture_side_max * 4);
        errdefer stdx.release(allocator, fonts.pixels);
        fonts.kept = try .init(allocator, limits.kept_size);
        errdefer fonts.kept.deinit(allocator);
        fonts.buffer = c.hb_buffer_create().?;
        errdefer c.hb_buffer_destroy(fonts.buffer);
        // A script may turn one letter into several glyphs.
        const glyphs_max = 4 * piece_size_max;
        const has_room = c.hb_buffer_pre_allocate(fonts.buffer, glyphs_max) != 0;
        if (!has_room) return error.OutOfMemory;
        // The only way in which starting FreeType fails.
        if (c.FT_New_Library(&fonts.memory, &fonts.library) != 0) return error.OutOfMemory;
        c.FT_Add_Default_Modules(fonts.library);
        // For letters with stripes. A FreeType that was built without this filter does not need it:
        // it draws each color where its own stripe is.
        _ = c.FT_Library_SetLcdFilter(fonts.library, c.FT_LCD_FILTER_LIGHT);
    }

    pub fn deinit(fonts: *Fonts, allocator: std.mem.Allocator) void {
        for (fonts.fonts[0..fonts.count]) |font| {
            c.hb_font_destroy(font.shaping);
            _ = c.FT_Done_Face(font.drawing);
        }
        _ = c.FT_Done_Library(fonts.library);
        // Whatever is left was forgotten by us, not by FreeType.
        assert(fonts.heap.taken_count == 0);
        c.hb_buffer_destroy(fonts.buffer);
        fonts.kept.deinit(allocator);
        stdx.release(allocator, fonts.pixels);
        stdx.release(allocator, fonts.fonts);
        fonts.heap.deinit(allocator);
        fonts.* = undefined;
    }

    fn alloc(memory: c.FT_Memory, size: c_long) callconv(.c) ?*anyopaque {
        const fonts: *Fonts = @ptrCast(@alignCast(memory.*.user));
        const piece = fonts.heap.take(@intCast(size)) orelse return null;
        return piece.ptr;
    }

    fn free(memory: c.FT_Memory, piece: ?*anyopaque) callconv(.c) void {
        const fonts: *Fonts = @ptrCast(@alignCast(memory.*.user));
        fonts.heap.give_back(piece.?);
    }

    fn realloc(
        memory: c.FT_Memory,
        size_old: c_long,
        size_new: c_long,
        piece: ?*anyopaque,
    ) callconv(.c) ?*anyopaque {
        const fonts: *Fonts = @ptrCast(@alignCast(memory.*.user));
        const old = piece orelse return alloc(memory, size_new);
        if (size_new <= fonts.heap.size_of(old)) return old;
        const new = fonts.heap.take(@intCast(size_new)) orelse return null;
        const source: [*]const u8 = @ptrCast(old);
        @memcpy(new[0..@intCast(size_old)], source[0..@intCast(size_old)]);
        fonts.heap.give_back(old);
        return new.ptr;
    }

    /// Asks the heap of libc for some 100 pieces of memory, also after `init`: it is one of the
    /// written exceptions of ADR 0015, and `Limits.fonts` says how many times it can happen.
    pub fn open(fonts: *Fonts, file: FontFile) Error!FontId {
        if (fonts.count == fonts.fonts.len) return error.TooManyFonts;
        const shaping = try open_shaping(file);
        errdefer c.hb_font_destroy(shaping);
        var drawing: c.FT_Face = null;
        const failure = c.FT_New_Memory_Face(
            fonts.library,
            file.bytes.ptr,
            @intCast(file.bytes.len),
            @intCast(file.index),
            &drawing,
        );
        if (failure == c.FT_Err_Out_Of_Memory) return error.OutOfMemory;
        if (failure != 0) return error.BadFont;
        errdefer _ = c.FT_Done_Face(drawing);
        const has_outlines = drawing.*.face_flags & c.FT_FACE_FLAG_SCALABLE != 0;
        // Pictures in black and white are not painted, and then another font has its turn.
        const has_colors = drawing.*.face_flags & c.FT_FACE_FLAG_COLOR != 0;
        const has_pictures_in_color = has_colors and drawing.*.num_fixed_sizes > 0;
        if (!has_outlines and !has_pictures_in_color) return error.BadFont;

        const units: f32 = @floatFromInt(c.hb_face_get_upem(c.hb_font_get_face(shaping)));
        if (units < 1) return error.BadFont;
        var extents: c.hb_font_extents_t = undefined;
        if (c.hb_font_get_h_extents(shaping, &extents) == 0) return error.BadFont;
        fonts.fonts[fonts.count] = .{
            .shaping = shaping,
            .drawing = drawing,
            .units_per_em = units,
            .measures = .{
                .ascent = in_em(extents.ascender, units),
                .descent = -in_em(extents.descender, units),
                .line_gap = @max(0, in_em(extents.line_gap, units)),
            },
            .has_pictures = !has_outlines,
        };
        fonts.count += 1;
        return @fromBackingInt(@as(u8, @intCast(fonts.count - 1)));
    }

    fn open_shaping(file: FontFile) Error!*c.hb_font_t {
        const blob = c.hb_blob_create_or_fail(
            file.bytes.ptr,
            @intCast(file.bytes.len),
            c.HB_MEMORY_MODE_READONLY,
            null,
            null,
        ) orelse return error.OutOfMemory;
        defer c.hb_blob_destroy(blob);
        const face = c.hb_face_create(blob, file.index & 0xffff) orelse return error.BadFont;
        defer c.hb_face_destroy(face);
        if (c.hb_face_get_glyph_count(face) == 0) return error.BadFont;
        const font = c.hb_font_create(face) orelse return error.OutOfMemory;
        const style = file.index >> 16;
        if (style > 0) c.hb_font_set_var_named_instance(font, style - 1);
        c.hb_font_make_immutable(font);
        return font;
    }

    fn get(fonts: *const Fonts, id: FontId) *Font {
        assert(@backingInt(id) < fonts.count);
        return &fonts.fonts[@backingInt(id)];
    }

    pub fn measures(fonts: *const Fonts, id: FontId) Measures {
        return fonts.get(id).measures;
    }

    /// Pictures instead of letters: they have colors, and only start at whole pixels.
    pub fn has_pictures(fonts: *const Fonts, id: FontId) bool {
        return fonts.get(id).has_pictures;
    }

    pub fn has_character(fonts: *const Fonts, id: FontId, code: u21) bool {
        var glyph: c.hb_codepoint_t = 0;
        return c.hb_font_get_nominal_glyph(fonts.get(id).shaping, code, &glyph) != 0;
    }

    /// The glyphs of a piece from left to right, also when it is read from right to left. The
    /// result is good until the next call.
    pub fn shape(fonts: *Fonts, id: FontId, piece: Piece) Shaped {
        assert(piece.size > 0);
        assert(piece.size <= piece_size_max);
        assert(piece.offset + piece.size <= piece.text.len);
        fonts.wanted_count += 1;
        const units_per_em = fonts.get(id).units_per_em;
        if (fonts.avoids_kept) {
            return .{ .glyphs = .{ .new = fonts.ask(id, piece) }, .units_per_em = units_per_em };
        }
        var storage: [KeyHead.size_max_all]u8 = undefined;
        const key = KeyHead.write(&storage, id, piece);
        const kept = fonts.kept.find(key) orelse kept: {
            const answer = fonts.ask(id, piece);
            break :kept fonts.keep(key, piece.offset, answer) orelse
                return .{ .glyphs = .{ .new = answer }, .units_per_em = units_per_em };
        };
        return .{
            .glyphs = .{ .kept = .{ .items = kept, .offset = piece.offset } },
            .units_per_em = units_per_em,
        };
    }

    /// Null when there is no room for so many.
    fn keep(
        fonts: *Fonts,
        key: []const u8,
        offset: u32,
        answer: Answer,
    ) ?[]const kept_glyphs.Glyph {
        const index_max = std.math.maxInt(@FieldType(kept_glyphs.Glyph.Name, "index"));
        for (answer.infos) |info| {
            // No good font has so many.
            if (info.codepoint > index_max) return null;
        }
        const kept = fonts.kept.add(key, @intCast(answer.infos.len)) orelse return null;
        for (kept, answer.infos, answer.positions) |*glyph, info, position| glyph.* = .{
            .name = .{
                .index = @intCast(info.codepoint),
                .cluster = @intCast(info.cluster - offset),
            },
            .advance = position.x_advance,
            .x = position.x_offset,
            .y = position.y_offset,
        };
        return kept;
    }

    /// Good until HarfBuzz is asked again.
    fn ask(fonts: *Fonts, id: FontId, piece: Piece) Answer {
        fonts.pieces_count += 1;
        const buffer = fonts.buffer;
        c.hb_buffer_clear_contents(buffer);
        c.hb_buffer_add_utf8(
            buffer,
            piece.text.ptr,
            @intCast(piece.text.len),
            piece.offset,
            @intCast(piece.size),
        );
        c.hb_buffer_set_direction(buffer, switch (piece.direction) {
            .left_to_right => c.HB_DIRECTION_LTR,
            .right_to_left => c.HB_DIRECTION_RTL,
        });
        // It has to be said each time, because emptying it does not forget them.
        c.hb_buffer_set_flags(buffer, if (has_open_a(piece))
            c.HB_BUFFER_FLAG_DO_NOT_INSERT_DOTTED_CIRCLE
        else
            c.HB_BUFFER_FLAG_DEFAULT);
        const tag = std.mem.readInt(u32, &piece.script, .big);
        c.hb_buffer_set_script(buffer, c.hb_script_from_iso15924_tag(tag));
        const font = fonts.get(id);
        assert(piece.features.len <= piece_features_max);
        var features: [piece_features_max]c.hb_feature_t = undefined;
        for (piece.features, features[0..piece.features.len]) |feature, *wanted| {
            wanted.* = .{
                .tag = std.mem.readInt(u32, &feature.tag, .big),
                .value = feature.value,
                .start = 0,
                .end = std.math.maxInt(c_uint),
            };
        }
        c.hb_shape(font.shaping, buffer, &features, @intCast(piece.features.len));
        var count: c_uint = 0;
        const infos = c.hb_buffer_get_glyph_infos(buffer, &count);
        const positions = c.hb_buffer_get_glyph_positions(buffer, null);
        return .{ .infos = infos[0..count], .positions = positions[0..count] };
    }

    /// Null when there is nothing to see, as in a space, and when the font is broken or asks for
    /// more than there is. A missing glyph must not stop a window.
    pub fn draw(fonts: *Fonts, id: FontId, sketch: Sketch) ?Bitmap {
        assert(sketch.size_64 > 0);
        assert(sketch.size_64 <= size_max * 64);
        const font = fonts.get(id);
        if (font.has_pictures) return fonts.draw_picture(font, sketch);
        const face = font.drawing;
        if (font.size_64 != sketch.size_64) {
            // In Windows a `long` has 32 bits, where the largest size fits too.
            const size: c_long = @intCast(sketch.size_64);
            // At 72 points per inch a point is a pixel.
            if (c.FT_Set_Char_Size(face, 0, size, 72, 72) != 0) return null;
            font.size_64 = sketch.size_64;
        }
        const flags = c.FT_LOAD_NO_HINTING | c.FT_LOAD_NO_BITMAP;
        if (c.FT_Load_Glyph(face, sketch.glyph, flags) != 0) return null;
        const slot = face.*.glyph;
        if (slot.*.format != c.FT_GLYPH_FORMAT_OUTLINE) return null;
        const shift = @as(c_long, sketch.step) * (64 / steps_per_pixel);
        c.FT_Outline_Translate(&slot.*.outline, shift, 0);
        const stripes = c.FT_RENDER_MODE_LCD;
        const mode = if (sketch.is_striped) stripes else c.FT_RENDER_MODE_NORMAL;
        if (c.FT_Render_Glyph(slot, @intCast(mode)) != 0) return null;
        return fonts.copy_letter(slot);
    }

    /// Writes the outline of a letter with a pen that has `move`, `line`, `quadratic`, `cubic` and
    /// `close`. One is the size of the font, and what is higher is less. Null when there is nothing
    /// to see, or when the font is broken or has pictures.
    pub fn trace(
        fonts: *Fonts,
        id: FontId,
        glyph: u32,
        pen: anytype,
    ) OutlineFollower(@TypeOf(pen)).Failure!?Reach {
        const font = fonts.get(id);
        if (font.has_pictures) return null;
        const flags = c.FT_LOAD_NO_SCALE | c.FT_LOAD_NO_HINTING | c.FT_LOAD_NO_BITMAP;
        if (c.FT_Load_Glyph(font.drawing, glyph, flags) != 0) return null;
        const slot = font.drawing.*.glyph;
        if (slot.*.format != c.FT_GLYPH_FORMAT_OUTLINE) return null;
        const outline = &slot.*.outline;
        if (outline.n_points == 0) return null;
        const Follower = OutlineFollower(@TypeOf(pen));
        var follower: Follower = .{ .pen = pen, .part = 1 / font.units_per_em };
        if (c.FT_Outline_Decompose(outline, &Follower.functions, &follower) != 0) {
            if (follower.failure) |failure| return failure;
            return null;
        }
        try pen.close();
        var box: c.FT_BBox = undefined;
        c.FT_Outline_Get_CBox(outline, &box);
        const low = follower.point(&.{ .x = box.xMin, .y = box.yMin });
        const high = follower.point(&.{ .x = box.xMax, .y = box.yMax });
        return .{
            .left = low[0],
            .top = high[1],
            .right = high[0],
            .bottom = low[1],
            .is_even_odd = outline.flags & c.FT_OUTLINE_EVEN_ODD_FILL != 0,
        };
    }

    /// Without the empty bytes that FreeType may leave at the end of each row.
    fn copy_letter(fonts: *Fonts, slot: c.FT_GlyphSlot) ?Bitmap {
        const bitmap = slot.*.bitmap;
        const width: u32 = bitmap.width;
        const height: u32 = bitmap.rows;
        if (width == 0 or height == 0) return null;
        if (width > 3 * picture_side_max or height > picture_side_max) return null;
        // It draws from the top down, as long as nobody asks for something else.
        assert(bitmap.pitch >= width);
        const pitch: u32 = @intCast(bitmap.pitch);
        for (0..height) |row| {
            const source = bitmap.buffer[row * pitch ..][0..width];
            @memcpy(fonts.pixels[row * width ..][0..width], source);
        }
        return .{
            .width = width,
            .height = height,
            .left = slot.*.bitmap_left,
            .top = -slot.*.bitmap_top,
            .is_picture = false,
            .pixels = fonts.pixels[0 .. width * height],
        };
    }

    /// Asks libpng for memory behind our back, and gives it back before returning: the other
    /// written exception of ADR 0015.
    fn draw_picture(fonts: *Fonts, font: *Font, sketch: Sketch) ?Bitmap {
        if (fonts.avoids_pictures_of_freetype) return fonts.read_picture(font, sketch);
        const face = font.drawing;
        const strike = best_strike(face, sketch.size_64);
        if (c.FT_Select_Size(face, @intCast(strike)) != 0) return null;
        // It does not say whether it lacks the reader or the glyph.
        const is_loaded = c.FT_Load_Glyph(face, sketch.glyph, c.FT_LOAD_COLOR) == 0;
        if (!is_loaded) return fonts.read_picture(font, sketch);
        const slot = face.*.glyph;
        const bitmap = slot.*.bitmap;
        if (bitmap.pixel_mode != c.FT_PIXEL_MODE_BGRA) return null;
        if (bitmap.width == 0 or bitmap.rows == 0 or bitmap.pitch < 4) return null;
        const strike_64 = face.*.available_sizes[strike].y_ppem;
        if (strike_64 <= 0) return null;
        const size: f32 = @floatFromInt(sketch.size_64);
        const scale = size / @as(f32, @floatFromInt(strike_64));
        return fonts.fit_picture(.{
            .bytes = bitmap.buffer[0 .. @as(usize, @intCast(bitmap.pitch)) * bitmap.rows],
            .pitch = @intCast(bitmap.pitch),
            .width = bitmap.width,
            .height = bitmap.rows,
        }, scale, .{
            @as(f32, @floatFromInt(slot.*.bitmap_left)) * scale,
            -@as(f32, @floatFromInt(slot.*.bitmap_top)) * scale,
        });
    }

    /// HarfBuzz knows where the picture is in the font. It gives the largest one that there is, and
    /// asks libc for the few bytes that say so, which are given back before returning.
    fn read_picture(fonts: *Fonts, font: *const Font, sketch: Sketch) ?Bitmap {
        const reader = fonts.png orelse return null;
        const source = mirrored_source(font, sketch.glyph);
        const glyph = source orelse sketch.glyph;
        const blob = c.hb_ot_color_glyph_reference_png(font.shaping, glyph) orelse return null;
        defer c.hb_blob_destroy(blob);
        const file = bytes_of(blob);
        const found = reader.measure(file) orelse return null;
        if (found.width > size_max or found.height > size_max) return null;
        var extents: c.hb_glyph_extents_t = undefined;
        if (c.hb_font_get_glyph_extents(font.shaping, glyph, &extents) == 0) return null;
        if (extents.width <= 0) return null;

        // Both together, so that it is there or is not. FreeType would take it from here too.
        const pixels_size = found.width * found.height * 4;
        const memory = fonts.heap.take(pixels_size + found.room_size) orelse return null;
        defer fonts.heap.give_back(memory.ptr);
        const pixels = memory[0..pixels_size];
        const room = memory[pixels_size..][0..@intCast(found.room_size)];
        if (!reader.read(file, room, pixels)) return null;
        if (source != null) {
            const colors: [][4]u8 = @ptrCast(pixels);
            for (0..found.height) |row| {
                std.mem.reverse([4]u8, colors[row * found.width ..][0..found.width]);
            }
        }
        const units = font.units_per_em;
        const size = @as(f32, @floatFromInt(sketch.size_64)) / 64;
        const width = in_em(extents.width, units) * size;
        return fonts.fit_picture(.{
            .bytes = pixels,
            .pitch = found.width * 4,
            .width = found.width,
            .height = found.height,
            .order = .rgba,
        }, width / @as(f32, @floatFromInt(found.width)), .{
            in_em(extents.x_bearing, units) * size,
            -in_em(extents.y_bearing, units) * size,
        });
    }

    fn mirrored_source(font: *const Font, glyph: u32) ?u32 {
        const face = c.hb_font_get_face(font.shaping);
        const table = c.hb_face_reference_table(face, std.mem.readInt(u32, "sbix", .big));
        defer c.hb_blob_destroy(table);
        return mirrored.source_of(bytes_of(table.?), glyph);
    }

    fn bytes_of(blob: *c.hb_blob_t) []const u8 {
        var size: c_uint = 0;
        const start = c.hb_blob_get_data(blob, &size) orelse return "";
        return start[0..size];
    }

    /// As large as the letters around it. `corner` is right and down of the place of the glyph.
    fn fit_picture(fonts: *Fonts, source: pictures.Source, scale: f32, corner: [2]f32) ?Bitmap {
        const width = scaled(source.width, scale);
        const height = scaled(source.height, scale);
        if (width > picture_side_max or height > picture_side_max) return null;
        for (corner) |side| if (@abs(side) > 2 * picture_side_max) return null;
        const pixels = fonts.pixels[0 .. width * height * 4];
        pictures.resize(source, .{ .pixels = pixels, .width = width, .height = height });
        fonts.colors.convert_srgb(pixels);
        return .{
            .width = width,
            .height = height,
            .left = @intFromFloat(@round(corner[0])),
            .top = @intFromFloat(@round(corner[1])),
            .is_picture = true,
            .pixels = pixels,
        };
    }
};

/// The smallest one that is not smaller than what is wanted, or the largest one.
fn best_strike(face: c.FT_Face, size_64: u32) u32 {
    const count: u32 = @intCast(face.*.num_fixed_sizes);
    assert(count > 0);
    var best: u32 = 0;
    for (1..count) |index| {
        const size = face.*.available_sizes[index].y_ppem;
        const size_best = face.*.available_sizes[best].y_ppem;
        const is_enough = size >= size_64;
        const best_is_enough = size_best >= size_64;
        const is_better = if (is_enough and best_is_enough) size < size_best else size > size_best;
        if (is_better) best = @intCast(index);
    }
    return best;
}

fn scaled(length: u32, scale: f32) u32 {
    const result = @round(@as(f32, @floatFromInt(length)) * scale);
    return @intFromFloat(std.math.clamp(result, 1, picture_side_max + 1));
}

/// As HarfBuzz gives it.
const Answer = struct {
    infos: []const c.hb_glyph_info_t,
    positions: []const c.hb_glyph_position_t,
};

pub const Shaped = struct {
    glyphs: union(enum) {
        new: Answer,
        /// The offset is where the piece is now.
        kept: struct { items: []const kept_glyphs.Glyph, offset: u32 },
    },
    units_per_em: f32,

    pub fn count(shaped: Shaped) u32 {
        return switch (shaped.glyphs) {
            .new => |answer| @intCast(answer.infos.len),
            .kept => |kept| @intCast(kept.items.len),
        };
    }

    pub fn glyph(shaped: Shaped, index: u32) Glyph {
        const units = shaped.units_per_em;
        switch (shaped.glyphs) {
            .new => |answer| {
                const position = answer.positions[index];
                return .{
                    .index = answer.infos[index].codepoint,
                    .cluster = answer.infos[index].cluster,
                    .advance = in_em(position.x_advance, units),
                    .x = in_em(position.x_offset, units),
                    .y = in_em(position.y_offset, units),
                };
            },
            .kept => |kept| {
                const item = kept.items[index];
                return .{
                    .index = item.name.index,
                    .cluster = kept.offset + item.name.cluster,
                    .advance = in_em(item.advance, units),
                    .x = in_em(item.x, units),
                    .y = in_em(item.y, units),
                };
            },
        }
    }
};

/// Whether it has the "a" of "app" as Marathi writes it, with a letter and a mark. HarfBuzz takes
/// both together for a mistake, and shows it with a circle in the middle of the word.
fn has_open_a(piece: Piece) bool {
    if (!std.mem.eql(u8, &piece.script, "Deva")) return false;
    const bytes = piece.text[piece.offset..][0..piece.size];
    // The one in the middle joins them, and is not seen.
    for ([_][]const u8{ "\u{905}\u{945}", "\u{905}\u{200d}\u{945}" }) |written| {
        if (std.mem.find(u8, bytes, written) != null) return true;
    }
    return false;
}

test "fonts: the open a of Marathi is known inside of its piece, and nowhere else" {
    const word = "\u{905}\u{945}\u{92a}";
    var piece: Piece = .{
        .text = word,
        .offset = 0,
        .size = word.len,
        .direction = .left_to_right,
        .script = "Deva".*,
    };
    try std.testing.expect(has_open_a(piece));
    // Only the last letter.
    piece.offset = 6;
    piece.size = 3;
    try std.testing.expect(!has_open_a(piece));
    piece.text = "\u{905}\u{200d}\u{945}";
    piece.offset = 0;
    piece.size = 9;
    try std.testing.expect(has_open_a(piece));
    // Only that alphabet is written so. Of any other one nothing is looked at.
    piece.script = "Beng".*;
    try std.testing.expect(!has_open_a(piece));
    piece.script = "Deva".*;
    piece.text = "\u{905}\u{93e}\u{945}";
    try std.testing.expect(!has_open_a(piece));
}

fn in_em(value: c_int, units_per_em: f32) f32 {
    return @as(f32, @floatFromInt(value)) / units_per_em;
}
