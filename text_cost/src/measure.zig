const std = @import("std");
const c = @import("c");
const heap = @import("heap.zig");

const sans_path = "/usr/share/fonts/noto/NotoSans-Regular.ttf";
const arabic_path = "/usr/share/fonts/noto/NotoSansArabic-Regular.ttf";
const emoji_path = "/usr/share/fonts/noto/NotoColorEmoji.ttf";
const pixels = 14;

const words = [_][]const u8{
    "window",
    "tiếng",
    "Việt",
    "file",
    "settings",
    "affix",
    "naïve",
    "Archive",
    "reply",
    "to",
    "AVATAR",
    "today",
    "draft",
    "Österreich",
    "invoice",
    "number",
    "in",
    "project",
    "folder",
    "the",
    "shared",
    "copy",
    "Ngôn",
    "ngữ",
};
const words_arabic = [_][]const u8{ "مرحبا", "العالم", "نافذة", "رسالة", "جديدة", "الملف", "اليوم", "إلى" };

var samples: [4096]u64 = undefined;
var sink: u64 = 0;

fn now() u64 {
    var time: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &time);
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

fn report(name: []const u8, count: usize, used: heap.Mark) void {
    const values = samples[0..count];
    std.mem.sort(u64, values, {}, std.sort.asc(u64));
    std.debug.print("| {s} | {d:.2} | {d:.2} | {d:.2} | {d} | {d} |\n", .{
        name,
        us(values[count / 2]),
        us(values[count * 99 / 100]),
        us(values[count - 1]),
        used.calls,
        used.bytes,
    });
}

fn us(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1000;
}

const Face = struct {
    font: *c.hb_font_t,

    fn init(path: [*:0]const u8) !Face {
        const blob = c.hb_blob_create_from_file_or_fail(path) orelse return error.NoFont;
        defer c.hb_blob_destroy(blob);
        const face = c.hb_face_create(blob, 0).?;
        defer c.hb_face_destroy(face);
        const font = c.hb_font_create(face).?;
        c.hb_font_set_scale(font, pixels * 64, pixels * 64);
        return .{ .font = font };
    }
};

/// About `length` characters, different for each `seed`.
fn text_of(buffer: []u8, list: []const []const u8, seed: u32, length: usize) []const u8 {
    var prng: std.Random.DefaultPrng = .init(seed);
    var used: usize = 0;
    var characters: usize = 0;
    while (characters < length) {
        const word = list[prng.random().uintLessThan(usize, list.len)];
        @memcpy(buffer[used..][0..word.len], word);
        used += word.len;
        buffer[used] = ' ';
        used += 1;
        characters += (std.unicode.utf8CountCodepoints(word) catch unreachable) + 1;
    }
    return buffer[0 .. used - 1];
}

fn shape(buffer: *c.hb_buffer_t, face: Face, text: []const u8) u32 {
    c.hb_buffer_clear_contents(buffer);
    c.hb_buffer_add_utf8(buffer, text.ptr, @intCast(text.len), 0, @intCast(text.len));
    c.hb_buffer_guess_segment_properties(buffer);
    c.hb_shape(face.font, buffer, null, 0);
    return c.hb_buffer_get_length(buffer);
}

/// What an atlas does: find the place of each glyph, and write an instance of 64 bytes.
const Atlas = struct {
    places: std.AutoHashMapUnmanaged(u32, [4]f32) = .empty,
    instances: [16_384][16]f32 = undefined,
    used: u32 = 0,

    fn write(atlas: *Atlas, buffer: *c.hb_buffer_t, line: u32) void {
        var count: c_uint = 0;
        const infos = c.hb_buffer_get_glyph_infos(buffer, &count);
        const positions = c.hb_buffer_get_glyph_positions(buffer, null);
        var x: i32 = 0;
        for (infos[0..count], positions[0..count]) |info, position| {
            const place = atlas.places.getOrPutAssumeCapacity(info.codepoint);
            if (!place.found_existing) place.value_ptr.* = @splat(1);
            const left: f32 = @floatFromInt(x + position.x_offset);
            atlas.instances[atlas.used] = .{
                left,               @floatFromInt(line), place.value_ptr[0], place.value_ptr[1],
                place.value_ptr[2], place.value_ptr[3],  0,                  0,
                0,                  0,                   0,                  0,
                0,                  0,                   0,                  0,
            };
            atlas.used += 1;
            x += position.x_advance;
        }
    }
};

var shared_atlas: Atlas = .{};

fn measure_labels(name: []const u8, buffer: *c.hb_buffer_t, face: Face, list: []const []const u8) void {
    var storage: [1024]u8 = undefined;
    // Warm: the plan of the script is made once, and the buffer has its memory.
    for (0..64) |seed| _ = shape(buffer, face, text_of(&storage, list, @intCast(seed), 60));
    const mark: heap.Mark = .now();
    const count = 3000;
    for (samples[0..count], 1000..) |*sample, seed| {
        const text = text_of(&storage, list, @intCast(seed), 30);
        shared_atlas.used = 0;
        const begin = now();
        _ = shape(buffer, face, text);
        shared_atlas.write(buffer, 0);
        sample.* = now() - begin;
        sink += shared_atlas.used;
    }
    report(name, count, mark.since());
}

fn measure_window(name: []const u8, buffer: *c.hb_buffer_t, face: Face) void {
    const count = 300;
    var storage: [60][1024]u8 = undefined;
    var lines: [60][]const u8 = undefined;
    const mark: heap.Mark = .now();
    for (samples[0..count], 0..) |*sample, round| {
        for (&lines, &storage, 0..) |*line, *place, index| {
            line.* = text_of(place, &words, @intCast(round * 60 + index), 240);
        }
        shared_atlas.used = 0;
        const begin = now();
        for (lines, 0..) |line, index| {
            _ = shape(buffer, face, line);
            shared_atlas.write(buffer, @intCast(index));
        }
        sample.* = now() - begin;
        sink += shared_atlas.used;
    }
    const glyphs = shared_atlas.used;
    report(name, count, mark.since());
    std.debug.print("  ({d} glyphs in the last window)\n", .{glyphs});
}

const Ours = struct {
    calls: u64 = 0,
    live: u64 = 0,
    live_max: u64 = 0,

    fn alloc(memory: ?*c.struct_FT_MemoryRec_, size: c_long) callconv(.c) ?*anyopaque {
        return take(memory, @intCast(size));
    }

    fn take(memory: ?*c.struct_FT_MemoryRec_, size: usize) ?*anyopaque {
        const ours: *Ours = @ptrCast(@alignCast(memory.?.user));
        ours.calls += 1;
        ours.live += size;
        ours.live_max = @max(ours.live_max, ours.live);
        const block = heap.raw_alloc(size + 16) orelse return null;
        std.mem.writeInt(u64, block[0..8], size, .little);
        return block + 16;
    }

    fn free(memory: ?*c.struct_FT_MemoryRec_, block: ?*anyopaque) callconv(.c) void {
        const ours: *Ours = @ptrCast(@alignCast(memory.?.user));
        const start: [*]u8 = @as([*]u8, @ptrCast(block.?)) - 16;
        ours.live -= std.mem.readInt(u64, start[0..8], .little);
        heap.raw_free(start);
    }

    fn realloc(memory: ?*c.struct_FT_MemoryRec_, old: c_long, new: c_long, block: ?*anyopaque) callconv(.c) ?*anyopaque {
        const fresh = take(memory, @intCast(new)) orelse return null;
        const size: usize = @intCast(@min(old, new));
        if (block) |source| {
            @memcpy(@as([*]u8, @ptrCast(fresh))[0..size], @as([*]u8, @ptrCast(source))[0..size]);
            free(memory, source);
        }
        return fresh;
    }
};

fn measure_glyphs(name: []const u8, face: c.FT_Face, ours: *Ours, flags: c_int, count: u32) !void {
    const mark: heap.Mark = .now();
    const ours_before = ours.calls;
    var bitmap_bytes: u64 = 0;
    for (samples[0..count], 0..) |*sample, index| {
        const begin = now();
        if (c.FT_Load_Glyph(face, @intCast(30 + index), flags) != 0) return error.BadGlyph;
        const slot = face.*.glyph;
        if (slot.*.format != c.FT_GLYPH_FORMAT_BITMAP) {
            if (c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) return error.BadGlyph;
        }
        const bitmap = slot.*.bitmap;
        const size = @as(u32, @intCast(@abs(bitmap.pitch))) * bitmap.rows;
        if (size > 0) sink += bitmap.buffer[size / 2];
        sample.* = now() - begin;
        bitmap_bytes += size;
    }
    report(name, count, mark.since());
    std.debug.print("  ({d} calls to our allocator, {d} bytes at most at once, {d} bytes per glyph)\n", .{
        ours.calls - ours_before, ours.live_max, bitmap_bytes / count,
    });
}

pub fn main() !void {
    const gpa = std.heap.smp_allocator;
    try shared_atlas.places.ensureTotalCapacity(gpa, 1 << 16);

    std.debug.print("| What | p50 us | p99 us | max us | calls | bytes |\n| --- | --- | --- | --- | --- | --- |\n", .{});
    var mark: heap.Mark = .now();
    var begin = now();
    const sans: Face = try .init(sans_path);
    const buffer = c.hb_buffer_create().?;
    _ = shape(buffer, sans, "Hello");
    samples[0] = now() - begin;
    report("Open Noto Sans and shape a first word", 1, mark.since());

    mark = .now();
    begin = now();
    const arabic: Face = try .init(arabic_path);
    _ = shape(buffer, arabic, words_arabic[0]);
    samples[0] = now() - begin;
    report("Open Noto Sans Arabic and shape a first word", 1, mark.since());

    measure_labels("A label of 30 characters, Latin and Vietnamese", buffer, sans, &words);
    measure_labels("A label of 30 characters, Arabic", buffer, arabic, &words_arabic);
    measure_window("A window of 60 lines of 240", buffer, sans);

    var ours: Ours = .{};
    var memory: c.struct_FT_MemoryRec_ = .{
        .user = &ours,
        .alloc = &Ours.alloc,
        .free = &Ours.free,
        .realloc = &Ours.realloc,
    };
    var library: c.FT_Library = null;
    mark = .now();
    begin = now();
    if (c.FT_New_Library(&memory, &library) != 0) return error.NoFreeType;
    c.FT_Add_Default_Modules(library);
    var face: c.FT_Face = null;
    if (c.FT_New_Face(library, sans_path, 0, &face) != 0) return error.NoFont;
    if (c.FT_Set_Pixel_Sizes(face, 0, pixels) != 0) return error.NoSize;
    samples[0] = now() - begin;
    report("Open FreeType and Noto Sans", 1, mark.since());
    try measure_glyphs("A new glyph of 14 px, without hinting", face, &ours, c.FT_LOAD_NO_HINTING, 1000);
    try measure_glyphs("A new glyph of 14 px, light hinting", face, &ours, c.FT_LOAD_TARGET_LIGHT, 1000);

    var emoji: c.FT_Face = null;
    if (c.FT_New_Face(library, emoji_path, 0, &emoji) != 0) return error.NoFont;
    if (c.FT_Select_Size(emoji, 0) != 0) return error.NoSize;
    try measure_glyphs("An emoji, as the font has it", emoji, &ours, c.FT_LOAD_COLOR, 1000);
    std.debug.print("  (emoji {d} x {d}; check {d})\n", .{
        emoji.*.glyph.*.bitmap.width, emoji.*.glyph.*.bitmap.rows, sink,
    });
    try measure_fallback();
}

/// Which font has a character that the chosen one does not.
fn measure_fallback() !void {
    var mark: heap.Mark = .now();
    var begin = now();
    const config = c.FcInitLoadConfigAndFonts() orelse return error.NoFontconfig;
    samples[0] = now() - begin;
    report("Open Fontconfig", 1, mark.since());

    mark = .now();
    begin = now();
    const pattern = c.FcNameParse("sans").?;
    _ = c.FcConfigSubstitute(config, pattern, c.FcMatchPattern);
    c.FcDefaultSubstitute(pattern);
    var result: c.FcResult = undefined;
    const sorted = c.FcFontSort(config, pattern, c.FcTrue, null, &result) orelse return error.NoFonts;
    samples[0] = now() - begin;
    report("Sort the fonts for sans, without the ones that add nothing", 1, mark.since());
    const fonts = sorted.*.fonts[0..@intCast(sorted.*.nfont)];
    std.debug.print("  ({d} fonts)\n", .{fonts.len});

    mark = .now();
    const characters = [_]u21{ 0x0645, 0x4e2d, 0x3042, 0xd55c, 0x0939, 0x0e01, 0x05d0, 0x2764, 0x1f600, 0x10ffff };
    for (samples[0..1000], 0..) |*sample, index| {
        begin = now();
        for (fonts, 0..) |font, position| {
            var set: ?*c.FcCharSet = null;
            if (c.FcPatternGetCharSet(font, "charset", 0, &set) != c.FcResultMatch) continue;
            if (c.FcCharSetHasChar(set, characters[index % characters.len]) == 0) continue;
            sink += position;
            break;
        }
        sample.* = now() - begin;
    }
    report("Find the first font with a character", 1000, mark.since());
}
