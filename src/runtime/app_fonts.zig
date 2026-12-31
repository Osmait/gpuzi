//! The fonts of an app: those that it names, and those of the computer that have what they lack.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const FontSearch = @import("font_search.zig").FontSearch;
const assert = stdx.assert;

pub const Family = struct {
    /// As Fontconfig knows it. Also says which fonts of the computer go best with `bytes`.
    name: [:0]const u8,
    /// From 100, thin, to 900, black. 400 is the usual one. Also of `bytes`, when that file has
    /// several weights.
    weight: u16 = 400,
    is_italic: bool = false,
    /// A font that comes with the app, such as `@embedFile("inter.ttf")`. They have to stay. The
    /// computer gives only the characters that it lacks.
    bytes: ?[]const u8 = null,
    /// Families of the computer that are asked, in order, for the characters that this one lacks,
    /// before the ones that the computer would choose.
    fallbacks: []const [:0]const u8 = &.{},
    /// What is asked of its fonts, such as `.{ .tag = "tnum".* }` for digits that are all as wide.
    /// They have to stay too, and there may be 16.
    features: []const text.FontFeature = &.{},
};

pub const Options = struct {
    /// A text chooses one by its position in this list.
    families: []const Family = &.{.{ .name = "sans" }},
    /// Instead of the fonts of the computer. `families` then only says how many there are.
    source: ?text.FontSource = null,
    limits: text.ComposerLimits = .{},
};

pub const png_reader: text.PngReader = .{ .measure = &measure_png, .read = &read_png };

fn measure_png(file: []const u8) ?text.PngReader.Measured {
    const header = scene.png.read_header(file) catch return null;
    return .{
        .width = header.width,
        .height = header.height,
        .room_size = scene.png.room_size(header, file.len),
    };
}

fn read_png(file: []const u8, room: []u8, pixels: []u8) bool {
    // One that is damaged is only missing, as with the reader of FreeType.
    _ = scene.png.decode(file, room, pixels) catch return false;
    scene.png.premultiply(pixels);
    return true;
}

pub const AppFonts = struct {
    composer: text.Composer,
    search: ?FontSearch,
    families: []Own,

    /// What came with the app for each family.
    const Own = struct {
        bytes: ?[]const u8,
        weight: u16,
        is_open: bool = false,
        features: []const text.FontFeature,
    };

    /// Marks the number of a font that came with the app. The rest is its family.
    const own_first = 0xffff_0000;

    pub const Error = text.Composer.Error || FontSearch.Error;

    /// Takes some 10 ms, most of them in Fontconfig. In place, because its parts keep pointers.
    pub fn init(fonts: *AppFonts, allocator: std.mem.Allocator, options: Options) Error!void {
        const count = options.families.len;
        assert(count > 0);
        assert(count < std.math.maxInt(u8));
        fonts.families = try stdx.reserve(allocator, Own, count);
        errdefer stdx.release(allocator, fonts.families);
        var all_have_bytes = true;
        for (options.families, fonts.families) |family, *own| {
            assert(family.features.len <= text.font_features_max);
            own.* = .{
                .bytes = family.bytes,
                .weight = family.weight,
                .features = family.features,
            };
            all_have_bytes = all_have_bytes and family.bytes != null;
        }
        fonts.search = null;
        if (options.source == null) try fonts.start_search(allocator, options, all_have_bytes);
        errdefer if (fonts.search) |*search| search.deinit(allocator);
        const source = options.source orelse text.FontSource{
            .context = fonts,
            .find = &find,
            .load = &load,
            .features = &features_of,
        };
        try fonts.composer.init(allocator, source, .{
            .families = @intCast(count),
            .limits = options.limits,
        });
        fonts.composer.fonts.png = png_reader;
    }

    /// Without fonts in the computer the app has only its own ones, which is enough if it brought
    /// them all. Then nobody waits for the others either.
    fn start_search(
        fonts: *AppFonts,
        allocator: std.mem.Allocator,
        options: Options,
        all_have_bytes: bool,
    ) FontSearch.Error!void {
        const count = options.families.len;
        const families = try stdx.reserve(allocator, platform.FontFamily, count + 1);
        defer stdx.release(allocator, families);
        for (options.families, families[0..count]) |family, *wanted| {
            wanted.* = .{
                .name = family.name,
                .weight = family.weight,
                .is_italic = family.is_italic,
                .fallbacks = family.fallbacks,
                .is_brought = family.bytes != null,
            };
        }
        families[count] = .{ .name = "emoji" };
        fonts.search = @as(FontSearch, undefined);
        const search = &fonts.search.?;
        errdefer fonts.search = null;
        try search.init(allocator, .{
            .families = families,
            .files_max = options.limits.fonts.fonts,
        });
        errdefer search.deinit(allocator);
        if (all_have_bytes) search.start() else try search.run();
    }

    pub fn deinit(fonts: *AppFonts, allocator: std.mem.Allocator) void {
        fonts.composer.deinit(allocator);
        // After the fonts, which read the files.
        if (fonts.search) |*search| search.deinit(allocator);
        stdx.release(allocator, fonts.families);
        fonts.* = undefined;
    }

    /// For `core.Frame`.
    pub fn text_maker(fonts: *AppFonts) core.TextMaker {
        return .{
            .context = fonts,
            .compose = &compose,
            .ellipsis = &ellipsis,
            .measures = &measures,
        };
    }

    fn compose(
        context: *anyopaque,
        written: text.Written,
        storage: []text.Glyph,
    ) error{GlyphsFull}!u32 {
        const fonts: *AppFonts = @ptrCast(@alignCast(context));
        return fonts.composer.compose(written, storage);
    }

    fn ellipsis(context: *anyopaque, family: u8) text.Glyph {
        const fonts: *AppFonts = @ptrCast(@alignCast(context));
        return fonts.composer.ellipsis(family);
    }

    fn measures(context: *anyopaque, family: u8) text.Measures {
        const fonts: *const AppFonts = @ptrCast(@alignCast(context));
        return fonts.composer.measures(family);
    }

    // The fonts of the computer. For an emoji, first the ones made for that.

    fn find(context: *anyopaque, wanted: text.FontSource.Wanted, previous: ?u32) ?u32 {
        const fonts: *AppFonts = @ptrCast(@alignCast(context));
        const own = fonts.families[wanted.family];
        // Once it is open, the composer looks in it before it asks here.
        if (own.bytes != null and !own.is_open) return own_first | @as(u32, wanted.family);
        const search = if (fonts.search) |*some| some else return null;
        const finder = search.wait() orelse return null;
        const emoji: u32 = @intCast(fonts.families.len);
        const is_after_own = previous != null and previous.? >= own_first;
        var last = if (previous == null or is_after_own) null else unpack(previous.?);
        if (wanted.is_emoji and (last == null or last.?.family == emoji)) {
            if (finder.find(emoji, wanted.code, last)) |candidate| return pack(candidate);
            last = null;
        }
        const candidate = finder.find(wanted.family, wanted.code, last) orelse return null;
        return pack(candidate);
    }

    fn features_of(context: *anyopaque, family: u8) []const text.FontFeature {
        const fonts: *const AppFonts = @ptrCast(@alignCast(context));
        return fonts.families[family].features;
    }

    fn load(context: *anyopaque, number: u32) ?text.FontFile {
        const fonts: *AppFonts = @ptrCast(@alignCast(context));
        if (number >= own_first) {
            const own = &fonts.families[number - own_first];
            own.is_open = true;
            const instance = platform.font_instances.nearest(own.bytes.?, 0, own.weight);
            return .{ .bytes = own.bytes.?, .index = instance << 16 };
        }
        const file = fonts.search.?.wait().?.open(unpack(number)) orelse return null;
        return .{ .bytes = file.bytes, .index = file.index };
    }

    fn pack(candidate: platform.FontCandidate) u32 {
        return candidate.family << 16 | candidate.position;
    }

    fn unpack(number: u32) platform.FontCandidate {
        return .{ .family = number >> 16, .position = number & 0xffff };
    }
};

test "app fonts: a file of the app with all the weights is opened with the one that it says" {
    var room: [256]u8 = undefined;
    const bytes = platform.font_instances.sample(&room, 400);
    var own: [3]AppFonts.Own = undefined;
    for (&own, [_]u16{ 300, 400, 700 }) |*one, weight| {
        one.* = .{ .bytes = bytes, .weight = weight, .features = &.{} };
    }
    var fonts: AppFonts = .{ .composer = undefined, .search = null, .families = &own };
    for ([_]u32{ 1, 0, 3 }, 0..) |instance, family| {
        const file = AppFonts.load(&fonts, AppFonts.own_first + @as(u32, @intCast(family))).?;
        try std.testing.expectEqual(instance << 16, file.index);
    }
}

test "mac only: the letters of other languages are seen with the fonts of the computer" {
    if (comptime @import("builtin").os.tag != .macos) return;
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
        const count = try AppFonts.compose(&fonts, written, &room);
        for (room[0..count]) |glyph| {
            if (glyph.name.index != 0) continue;
            std.debug.print("a letter is missing in: {s}\n", .{bytes});
            return error.LetterMissing;
        }
    }
}

test "mac only: no circle is added to a word of Marathi that is well written" {
    if (comptime @import("builtin").os.tag != .macos) return;
    var fonts: AppFonts = undefined;
    try fonts.init(std.testing.allocator, .{});
    defer fonts.deinit(std.testing.allocator);
    var room: [16]text.Glyph = undefined;
    // A mark without its letter has one, which is how the circle of this font is known.
    const mark = "\u{945}";
    try std.testing.expectEqual(2, try AppFonts.compose(&fonts, .{ .bytes = mark }, &room));
    const circle = room[0].name;
    for ([_]struct { []const u8, bool }{
        .{ "\u{905}\u{945}\u{92a}", false },
        .{ "\u{905}\u{200d}\u{945}\u{915}", false },
        .{ "\u{915}\u{945}", false },
        // These are mistakes, and are seen as ones.
        .{ "\u{905}\u{93e}", true },
        .{ "\u{90f}\u{945}", true },
    }) |case| {
        const count = try AppFonts.compose(&fonts, .{ .bytes = case[0] }, &room);
        const has_circle = for (room[0..count]) |glyph| {
            if (std.meta.eql(glyph.name, circle)) break true;
        } else false;
        try std.testing.expectEqual(case[1], has_circle);
    }
}
