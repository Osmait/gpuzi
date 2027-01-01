//! Which fonts this Mac has, in the order in which CoreText would use them. The files are drawn by
//! FreeType, as on Linux, so only the search is of the system.
//!
//! CoreText names the files of the fonts of the system too. What it adds when it draws them, such
//! as another width for small letters, is not in the file, so "sans" is a font without that.

const std = @import("std");
const cf = @import("core_foundation.zig");
const files = @import("../font_files.zig");
const font_instances = @import("../font_instances.zig");
const lists = @import("../font_lists.zig");
const Candidate = files.Candidate;
const Family = files.Family;
const FontLists = lists.FontLists;
const FoundFile = files.FoundFile;
const Names = files.Names;

/// The font itself and those that the system would use for what it lacks, which are some sixty.
const list_length_max = 256;
const path_size_max = 1_024;
const name_size_max = lists.name_size_max;

extern const kCTFontFamilyNameAttribute: cf.Ref;
extern const kCTFontTraitsAttribute: cf.Ref;
extern const kCTFontWeightTrait: cf.Ref;
extern const kCTFontSlantTrait: cf.Ref;
extern const kCTFontURLAttribute: cf.Ref;
extern const kCTFontNameAttribute: cf.Ref;
extern const kCTFontCharacterSetAttribute: cf.Ref;
extern fn CTFontManagerCopyAvailableFontFamilyNames() callconv(.c) ?cf.Ref;
extern fn CTFontDescriptorCreateWithAttributes(cf.Ref) callconv(.c) ?cf.Ref;
extern fn CTFontDescriptorCopyAttribute(cf.Ref, cf.Ref) callconv(.c) ?cf.Ref;
extern fn CTFontCreateWithFontDescriptor(cf.Ref, f64, ?*const anyopaque) callconv(.c) ?cf.Ref;
extern fn CTFontCopyFontDescriptor(cf.Ref) callconv(.c) ?cf.Ref;
extern fn CTFontCopyDefaultCascadeListForLanguages(cf.Ref, ?cf.Ref) callconv(.c) ?cf.Ref;
extern fn CTFontCopyVariation(cf.Ref) callconv(.c) ?cf.Ref;
extern fn CTFontDescriptorCreateWithNameAndSize(cf.Ref, f64) callconv(.c) ?cf.Ref;
extern fn CTFontCreateForString(cf.Ref, cf.Ref, cf.Range) callconv(.c) ?cf.Ref;
extern fn CTFontDescriptorCreateMatchingFontDescriptors(cf.Ref, ?cf.Ref) callconv(.c) ?cf.Ref;
extern fn CFCharacterSetCreateWithCharactersInString(?cf.Ref, cf.Ref) callconv(.c) ?cf.Ref;
extern fn CFEqual(cf.Ref, cf.Ref) callconv(.c) u8;
extern fn CFStringGetLength(cf.Ref) callconv(.c) cf.Index;
extern fn CFDictionaryGetValue(cf.Ref, cf.Ref) callconv(.c) ?cf.Ref;
extern fn CFNumberGetValue(cf.Ref, isize, *f64) callconv(.c) u8;

/// The families that this Mac has, in memory of `arena`.
pub fn list_families(arena: std.mem.Allocator) Names.Error![]const [:0]const u8 {
    const list = CTFontManagerCopyAvailableFontFamilyNames() orelse return error.FontsUnavailable;
    defer cf.CFRelease(list);
    var names: Names = .{};
    for (0..@intCast(cf.CFArrayGetCount(list))) |index| {
        var room: [name_size_max]u8 = undefined;
        const name = cf.CFArrayGetValueAtIndex(list, @intCast(index));
        if (cf.CFStringGetCString(name, &room, room.len, cf.string_utf8) == 0) continue;
        try names.add(arena, std.mem.sliceTo(&room, 0));
    }
    return names.sorted();
}

test "font finder: a Mac lists its families" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const names = try list_families(arena.allocator());
    const has_menlo = for (names) |name| {
        if (std.mem.eql(u8, name, "Menlo")) break true;
    } else false;
    try std.testing.expect(has_menlo);
}

const Font = struct {
    descriptor: cf.Ref,
    /// Asked for when a character is looked for, because it reads the file.
    characters: union(enum) { unknown, none, known: cf.Ref } = .unknown,
    /// The name that no other font has. Asked for when somebody looks for it.
    name: ?cf.Ref = null,
    use: Use = .listed,

    const Use = enum {
        /// For every letter that it has.
        listed,
        /// For the letters that the system says, one by one. If it took the others that it has, the
        /// font of a letter would depend on what was written before.
        asked,
        /// And for those that the system has in a font that nobody else can draw.
        spare,
    };
};

const Lists = FontLists(Font, let_go);
const List = Lists.List;

fn let_go(font: *Font) void {
    cf.CFRelease(font.descriptor);
    if (font.name) |name| cf.CFRelease(name);
    if (font.characters == .known) cf.CFRelease(font.characters.known);
}

pub const FontFinder = struct {
    inner: Lists,

    pub const Options = lists.Options;

    pub fn init(allocator: std.mem.Allocator, options: Options) lists.Error!FontFinder {
        return lists.init_filled(FontFinder, allocator, options);
    }

    /// With room for what `fill` finds.
    pub fn prepare(allocator: std.mem.Allocator, options: Options) lists.Error!FontFinder {
        return .{ .inner = try .prepare(allocator, options, list_length_max) };
    }

    /// Asks the system, once. It reserves nothing, so another thread may do it.
    pub fn fill(finder: *FontFinder, families: []const Family) lists.Error!void {
        try finder.inner.fill(families, CoreText{});
    }

    pub fn deinit(finder: *FontFinder, allocator: std.mem.Allocator) void {
        finder.inner.deinit(allocator);
    }

    /// The first font of the family that has the character, after `previous` if there is one.
    pub fn find(
        finder: *const FontFinder,
        family: u32,
        code: u21,
        previous: ?Candidate,
    ) ?Candidate {
        const rest = finder.inner.after(family, previous);
        const list = &finder.inner.lists[family];
        const last: Font.Use = if (previous) |found| finder.inner.font_of(found).use else .listed;
        const position = switch (last) {
            .listed => find_in(list, code, rest.first, .listed) orelse find_asked(list, code),
            .asked => find_in(list, code, 0, .spare),
            .spare => find_in(list, code, rest.first, .spare),
        };
        return .{ .family = family, .position = position orelse return null };
    }

    /// Null when the file is gone or cannot be read. Then the next candidate may do. Asking twice
    /// for the same one opens it twice, so whoever asks keeps what it got.
    pub fn open(finder: *FontFinder, candidate: Candidate) ?FoundFile {
        if (!finder.inner.has_room()) return null;
        const descriptor = finder.inner.font_of(candidate).descriptor;
        const map, const index = map_font(descriptor) orelse return null;
        finder.inner.keep(map);
        const weight = weight_in_file(descriptor) orelse return .{ .bytes = map, .index = index };
        const instance = font_instances.nearest_to(map, index, weight);
        return .{ .bytes = map, .index = instance << 16 | index };
    }
};

/// Its file, and which of the fonts of it. Null for one that nobody else may read or draw.
fn map_font(descriptor: cf.Ref) ?struct { files.Map, u32 } {
    const place = CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) orelse
        return null;
    defer cf.CFRelease(place);
    var path: [path_size_max]u8 = undefined;
    if (cf.CFURLGetFileSystemRepresentation(place, 1, &path, path.len) == 0) return null;
    var room: [name_size_max]u8 = undefined;
    const name = name_of(descriptor, &room) orelse return null;
    const map = files.map_file(@ptrCast(&path)) orelse return null;
    if (index_in(map, name)) |index| if (can_be_drawn(map, index)) return .{ map, index };
    files.unmap_file(map);
    return null;
}

fn find_in(list: *List, code: u21, first: u32, use: Font.Use) ?u32 {
    for (list.fonts[first..list.count], first..) |*font, position| {
        if (font.use == use and has_character(font, code)) return @intCast(position);
    }
    return null;
}

/// The list of the system leaves out the scripts that few people write, and some letters that it
/// only has in fonts that nobody else can draw. So once the list is over the system is asked for
/// the letter, and what it says stays at the end. Asking for all of its fonts takes too long.
fn find_asked(list: *List, code: u21) ?u32 {
    const chosen = chosen_for(list.fonts[0].descriptor, code) orelse return null;
    defer cf.CFRelease(chosen);
    // Nobody has it.
    if (is_last_resort(chosen)) return null;
    const known = place_of(list, chosen);
    if (known orelse add_new(list, chosen, code, .asked)) |position| {
        const font = &list.fonts[position];
        // One of the list had its turn already.
        if (font.use != .listed and has_character(font, code)) return position;
    }
    // It is one that nobody else can draw. The fonts of Chinese are such ones, and to look through
    // all of the others for each letter takes some ms, so it is done once for all the letters.
    if (list.searches == 0) add_spares(list);
    return find_in(list, code, 0, .spare);
}

fn add_spares(list: *List) void {
    list.searches += 1;
    // The number one, which every font of Chinese has.
    const code = 0x4e00;
    const others = all_with(code) orelse return;
    defer cf.CFRelease(others);
    for (0..@intCast(cf.CFArrayGetCount(others))) |index| {
        const found = cf.CFArrayGetValueAtIndex(others, @intCast(index));
        // What was found by a letter says that it has that one, and no other.
        const name = CTFontDescriptorCopyAttribute(found, kCTFontNameAttribute) orelse continue;
        defer cf.CFRelease(name);
        const other = CTFontDescriptorCreateWithNameAndSize(name, 0) orelse continue;
        defer cf.CFRelease(other);
        if (place_of(list, other)) |position| {
            const font = &list.fonts[position];
            if (font.use == .asked) font.use = .spare;
        } else _ = add_new(list, other, code, .spare);
    }
}

fn place_of(list: *List, descriptor: cf.Ref) ?u32 {
    const name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) orelse
        return null;
    defer cf.CFRelease(name);
    for (list.fonts[0..list.count], 0..) |*font, position| {
        if (font.name == null) {
            font.name = CTFontDescriptorCopyAttribute(font.descriptor, kCTFontNameAttribute);
        }
        if (CFEqual(font.name orelse continue, name) != 0) return @intCast(position);
    }
    return null;
}

/// Null for one that would not do.
fn add_new(list: *List, descriptor: cf.Ref, code: u21, use: Font.Use) ?u32 {
    if (list.is_full()) return null;
    const map, _ = map_font(descriptor) orelse return null;
    files.unmap_file(map);
    var font: Font = .{ .descriptor = cf.CFRetain(descriptor), .use = use };
    if (!has_character(&font, code)) {
        let_go(&font);
        return null;
    }
    list.append(font);
    return list.count - 1;
}

/// All the fonts of the system that have it.
fn all_with(code: u21) ?cf.Ref {
    const letter = string_of(code) orelse return null;
    defer cf.CFRelease(letter);
    const characters = CFCharacterSetCreateWithCharactersInString(null, letter) orelse return null;
    defer cf.CFRelease(characters);
    const attributes = cf.CFDictionaryCreate(
        null,
        &.{kCTFontCharacterSetAttribute},
        &.{characters},
        1,
        &cf.kCFTypeDictionaryKeyCallBacks,
        &cf.kCFTypeDictionaryValueCallBacks,
    ) orelse return null;
    defer cf.CFRelease(attributes);
    const wanted = CTFontDescriptorCreateWithAttributes(attributes) orelse return null;
    defer cf.CFRelease(wanted);
    return CTFontDescriptorCreateMatchingFontDescriptors(wanted, null);
}

/// Of a file with all the weights, the one that CoreText means, with 16 bits after the point. Null
/// for how the file is without choosing, and for a font with one weight.
fn weight_in_file(descriptor: cf.Ref) ?i64 {
    const font = CTFontCreateWithFontDescriptor(descriptor, 16, null) orelse return null;
    defer cf.CFRelease(font);
    const chosen = CTFontCopyVariation(font) orelse return null;
    defer cf.CFRelease(chosen);
    // It names each axis by its four letters, read as a number.
    const axis: f64 = @floatFromInt(comptime std.mem.readInt(u32, "wght", .big));
    const key = cf.CFNumberCreate(null, cf.number_f64, &axis) orelse return null;
    defer cf.CFRelease(key);
    var weight: f64 = 0;
    const value = CFDictionaryGetValue(chosen, key) orelse return null;
    if (CFNumberGetValue(value, cf.number_f64, &weight) == 0) return null;
    const largest = std.math.maxInt(i16);
    return @intFromFloat(@round(std.math.clamp(weight, -largest, largest) * (1 << 16)));
}

fn has_character(font: *Font, code: u21) bool {
    const characters = characters_of(font) orelse return false;
    return cf.CFCharacterSetIsLongCharacterMember(characters, code) != 0;
}

fn characters_of(font: *Font) ?cf.Ref {
    if (font.characters == .unknown) {
        const found = CTFontDescriptorCopyAttribute(font.descriptor, kCTFontCharacterSetAttribute);
        font.characters = if (found) |some| .{ .known = some } else .none;
    }
    return switch (font.characters) {
        .unknown => unreachable,
        .none => null,
        .known => |characters| characters,
    };
}

/// The names that every desktop with Fontconfig knows, and a Mac does not.
fn name_on_mac(name: [:0]const u8) [:0]const u8 {
    const pairs = [_][2][:0]const u8{
        .{ "sans", "Helvetica Neue" },      .{ "sans-serif", "Helvetica Neue" },
        .{ "system-ui", "Helvetica Neue" }, .{ "serif", "Times New Roman" },
        .{ "monospace", "Menlo" },          .{ "mono", "Menlo" },
        .{ "emoji", "Apple Color Emoji" },
    };
    for (pairs) |pair| if (std.ascii.eqlIgnoreCase(name, pair[0])) return pair[1];
    return name;
}

/// From the numbers of the web to the ones of CoreText, which go from -1 to 1.
fn weight_on_mac(weight: u16) f64 {
    const steps = [_]f64{ -0.8, -0.6, -0.4, 0, 0.23, 0.3, 0.4, 0.56, 0.62 };
    const hundreds = std.math.clamp((weight + 50) / 100, 1, steps.len);
    return steps[hundreds - 1];
}

/// What a list asks of the system.
const CoreText = struct {
    pub fn fill(_: CoreText, list: *List, family: Family) error{ OutOfMemory, NoFonts }!void {
        try fill_list(list, family);
    }

    pub fn used_by(_: CoreText, font: *const Font, room: *[name_size_max]u8) ?[]const u8 {
        return text_of(font.descriptor, kCTFontFamilyNameAttribute, room);
    }
};

fn fill_list(list: *List, family: Family) error{ OutOfMemory, NoFonts }!void {
    const wanted = try describe(family);
    defer cf.CFRelease(wanted);
    // Of any size: only its files are used.
    const font = CTFontCreateWithFontDescriptor(wanted, 16, null) orelse return error.NoFonts;
    defer cf.CFRelease(font);
    const first = CTFontCopyFontDescriptor(font) orelse return error.NoFonts;
    // For a name that it does not know CoreText gives a font too, with all the usual letters.
    const is_here = is_of(first, family.name);
    if (is_here) append_font(list, first);
    defer if (!is_here) cf.CFRelease(first);
    for (family.fallbacks) |name| {
        var other = family;
        other.name = name;
        const described = try describe(other);
        defer cf.CFRelease(described);
        const found = CTFontCreateWithFontDescriptor(described, 16, null) orelse continue;
        defer cf.CFRelease(found);
        if (list.count == list_length_max / 2) break;
        const descriptor = CTFontCopyFontDescriptor(found) orelse continue;
        if (is_of(descriptor, name)) append_font(list, descriptor) else cf.CFRelease(descriptor);
    }
    if (!is_here) append_font(list, cf.CFRetain(first));
    const others = CTFontCopyDefaultCascadeListForLanguages(font, null) orelse return;
    defer cf.CFRelease(others);
    const count: usize = @intCast(cf.CFArrayGetCount(others));
    for (0..@min(count, list_length_max - list.count)) |index| {
        append_font(list, cf.CFRetain(cf.CFArrayGetValueAtIndex(others, @intCast(index))));
    }
}

/// The font with which the system would write a letter that `base` lacks.
fn chosen_for(base: cf.Ref, code: u21) ?cf.Ref {
    const letter = string_of(code) orelse return null;
    defer cf.CFRelease(letter);
    const font = CTFontCreateWithFontDescriptor(base, 16, null) orelse return null;
    defer cf.CFRelease(font);
    const all: cf.Range = .{ .location = 0, .length = CFStringGetLength(letter) };
    const chosen = CTFontCreateForString(font, letter, all) orelse return null;
    defer cf.CFRelease(chosen);
    return CTFontCopyFontDescriptor(chosen);
}

fn string_of(code: u21) ?cf.Ref {
    var bytes: [5]u8 = @splat(0);
    _ = std.unicode.utf8Encode(code, bytes[0..4]) catch return null;
    return cf.CFStringCreateWithCString(null, @ptrCast(&bytes), cf.string_utf8);
}

/// It has a box for every character, which gpuzi draws by itself.
fn is_last_resort(descriptor: cf.Ref) bool {
    var room: [name_size_max]u8 = undefined;
    return std.mem.eql(u8, name_of(descriptor, &room) orelse return true, "LastResort");
}

fn is_of(descriptor: cf.Ref, name: [:0]const u8) bool {
    var room: [name_size_max]u8 = undefined;
    const family = text_of(descriptor, kCTFontFamilyNameAttribute, &room) orelse return false;
    return files.is_same_name(name_on_mac(name), family);
}

fn append_font(list: *List, descriptor: cf.Ref) void {
    if (is_last_resort(descriptor)) return cf.CFRelease(descriptor);
    list.append(.{ .descriptor = descriptor });
}

fn describe(family: Family) error{OutOfMemory}!cf.Ref {
    const weight = weight_on_mac(family.weight);
    const slant: f64 = if (family.is_italic) 1 else 0;
    const name = cf.CFStringCreateWithCString(null, name_on_mac(family.name), cf.string_utf8) orelse
        return error.OutOfMemory;
    defer cf.CFRelease(name);
    const heavy = cf.CFNumberCreate(null, cf.number_f64, &weight) orelse return error.OutOfMemory;
    defer cf.CFRelease(heavy);
    const leaning = cf.CFNumberCreate(null, cf.number_f64, &slant) orelse return error.OutOfMemory;
    defer cf.CFRelease(leaning);
    const traits = try dictionary(.{ kCTFontWeightTrait, kCTFontSlantTrait }, .{ heavy, leaning });
    defer cf.CFRelease(traits);
    const keys = .{ kCTFontFamilyNameAttribute, kCTFontTraitsAttribute };
    const attributes = try dictionary(keys, .{ name, traits });
    defer cf.CFRelease(attributes);
    return CTFontDescriptorCreateWithAttributes(attributes) orelse error.OutOfMemory;
}

fn dictionary(keys: [2]cf.Ref, values: [2]cf.Ref) error{OutOfMemory}!cf.Ref {
    return cf.CFDictionaryCreate(
        null,
        &keys,
        &values,
        keys.len,
        &cf.kCFTypeDictionaryKeyCallBacks,
        &cf.kCFTypeDictionaryValueCallBacks,
    ) orelse error.OutOfMemory;
}

fn name_of(descriptor: cf.Ref, room: *[name_size_max]u8) ?[]const u8 {
    return text_of(descriptor, kCTFontNameAttribute, room);
}

fn text_of(descriptor: cf.Ref, attribute: cf.Ref, room: *[name_size_max]u8) ?[]const u8 {
    const name = CTFontDescriptorCopyAttribute(descriptor, attribute) orelse return null;
    defer cf.CFRelease(name);
    if (cf.CFStringGetCString(name, room, room.len, cf.string_utf8) == 0) return null;
    return std.mem.sliceTo(room, 0);
}

/// Which font of the file has this name. CoreText does not say it, and FreeType asks for it. A file
/// with one font has no list, and a broken one gives null.
fn index_in(file: []const u8, name: []const u8) ?u32 {
    if (file.len < 12) return null;
    if (!std.mem.eql(u8, file[0..4], "ttcf")) return 0;
    const count = read(u32, file, 8) orelse return null;
    for (0..@min(count, list_length_max)) |index| {
        const start = read(u32, file, 12 + 4 * index) orelse return null;
        const names = table_of(file, start, "name") orelse continue;
        if (has_name(file, names, name)) return @intCast(index);
    }
    return null;
}

/// FreeType knows these ways to say a letter. Some fonts of the system, as the Chinese ones since
/// macOS 15, only have one that Apple reads, and then the next font has to do.
fn can_be_drawn(file: []const u8, index: u32) bool {
    const is_collection = std.mem.eql(u8, file[0..4], "ttcf");
    const font = if (is_collection) read(u32, file, 12 + 4 * @as(usize, index)) orelse 0 else 0;
    for ([_]*const [4]u8{ "glyf", "CFF ", "CFF2", "sbix", "CBDT" }) |way| {
        if (table_of(file, font, way) != null) return true;
    }
    return false;
}

fn read(comptime T: type, file: []const u8, at: usize) ?T {
    if (at > file.len or file.len - at < @sizeOf(T)) return null;
    return std.mem.readInt(T, file[at..][0..@sizeOf(T)], .big);
}

fn table_of(file: []const u8, font: usize, wanted: *const [4]u8) ?usize {
    const count = read(u16, file, font + 4) orelse return null;
    for (0..count) |index| {
        const record = font + 12 + 16 * index;
        const tag = read(u32, file, record) orelse return null;
        if (tag != std.mem.readInt(u32, wanted, .big)) continue;
        return read(u32, file, record + 8) orelse return null;
    }
    return null;
}

/// The name for PostScript is the sixth one. It is written with one byte for each letter, or two.
fn has_name(file: []const u8, table: usize, wanted: []const u8) bool {
    const postscript = 6;
    const count = read(u16, file, table + 2) orelse return false;
    const texts = table + (read(u16, file, table + 4) orelse return false);
    for (0..count) |index| {
        const record = table + 6 + 12 * index;
        if ((read(u16, file, record + 6) orelse return false) != postscript) continue;
        const size = read(u16, file, record + 8) orelse return false;
        const start = texts + (read(u16, file, record + 10) orelse return false);
        if (start > file.len or file.len - start < size) return false;
        const text = file[start..][0..size];
        if (std.mem.eql(u8, text, wanted)) return true;
        if (text.len != 2 * wanted.len) continue;
        const is_same = for (wanted, 0..) |letter, at| {
            if (text[2 * at] != 0 or text[2 * at + 1] != letter) break false;
        } else true;
        if (is_same) return true;
    }
    return false;
}

test "font finder: a Mac gives letters, other scripts and emoji, and opens their files" {
    const families = [_]Family{
        .{ .name = "sans" },
        .{ .name = "monospace", .weight = 700 },
        .{ .name = "serif", .is_italic = true },
        .{ .name = "emoji" },
    };
    const options: FontFinder.Options = .{ .families = &families, .files_max = 6 };
    var finder: FontFinder = try .init(std.testing.allocator, options);
    defer finder.deinit(std.testing.allocator);
    for ([_]struct { u32, u21 }{
        .{ 0, 'a' },     .{ 1, 'a' }, .{ 2, 'a' },
        .{ 0, 'م' },
        .{ 0, '漢' },
        .{ 3, 0x1f44d },
    }) |case| {
        var first = finder.find(case[0], case[1], null) orelse return error.NoFont;
        // Some have no file that anybody else may read.
        const file = for (0..list_length_max) |_| {
            if (finder.open(first)) |file| break file;
            first = finder.find(case[0], case[1], first) orelse return error.NoFile;
        } else return error.NoFile;
        try std.testing.expect(file.bytes.len > 1_000);
        if (finder.find(case[0], case[1], first)) |second| {
            try std.testing.expect(second.position > first.position);
        }
        // Nobody has a character that does not exist.
        try std.testing.expectEqual(null, finder.find(case[0], 0x10ffff, null));
    }
    // There is no place for another file.
    try std.testing.expectEqual(null, finder.open(finder.find(0, 'a', null).?));
}

test "font finder: on a Mac a fallback takes the place of a family that is not there" {
    const missing = "nobody has this one";
    const families = [_]Family{
        .{ .name = "Menlo", .fallbacks = &.{"serif"} },
        .{ .name = missing, .fallbacks = &.{ "nor this one", "monospace" } },
        .{ .name = missing },
    };
    const options: FontFinder.Options = .{ .families = &families, .files_max = 1 };
    var finder: FontFinder = try .init(std.testing.allocator, options);
    defer finder.deinit(std.testing.allocator);
    var room: [name_size_max]u8 = undefined;
    for (finder.inner.lists[0..2]) |*list| {
        const used = (CoreText{}).used_by(&list.fonts[0], &room);
        try std.testing.expectEqualStrings("Menlo", used orelse "");
    }
    const other = (CoreText{}).used_by(&finder.inner.lists[2].fonts[0], &room).?;
    try std.testing.expect(families[2].is_replaced_by(other));
}

test "font finder: a file that is broken has no font" {
    try std.testing.expectEqual(null, index_in("ttcf", "Some"));
    try std.testing.expectEqual(null, index_in("ttcf\x00\x01\x00\x00\x00\x00\x00\x02", "Some"));
    try std.testing.expectEqual(null, index_in("ttcf\x00\x01\x00\x00\x00\x00\x00\x01" ++
        "\xff\xff\xff\xf0", "Some"));
    try std.testing.expectEqual(0, index_in(&@as([12]u8, @splat(0)), "Some"));
}

test "font finder: on a Mac a file with all its weights is opened with the one that is asked for" {
    // Each one has all its weights in one file. Not every version of macOS brings both.
    var found: u32 = 0;
    for ([_][:0]const u8{ "STIX Two Text", "Kefa III" }) |name| {
        const families = [_]Family{ .{ .name = name }, .{ .name = name, .weight = 700 } };
        var finder: FontFinder = try .init(std.testing.allocator, .{
            .families = &families,
            .files_max = 2,
        });
        defer finder.deinit(std.testing.allocator);
        var room: [name_size_max]u8 = undefined;
        const used = (CoreText{}).used_by(&finder.inner.lists[0].fonts[0], &room).?;
        if (families[0].is_replaced_by(used)) continue;
        found += 1;
        var instances: [2]u32 = undefined;
        for (&instances, 0..) |*instance, index| {
            const family: u32 = @intCast(index);
            const file = finder.open(finder.find(family, 'a', null).?) orelse return error.NoFile;
            instance.* = file.index >> 16;
        }
        // The usual one is how the file is without choosing.
        try std.testing.expectEqual(0, instances[0]);
        try std.testing.expect(instances[1] != 0);
    }
    try std.testing.expect(found > 0);
}

test "font finder: on a Mac whatever the system can write has a font that can be opened" {
    var finder: FontFinder = try .init(std.testing.allocator, .{
        .families = &.{.{ .name = "sans" }},
        .files_max = 2_000,
    });
    defer finder.deinit(std.testing.allocator);
    // Letters of scripts that are in no list of the system, and of Hong Kong.
    for ([_]u21{ 0x780, 0x2d30, 0x1c5a, 0xabc0, 0xa000, 0x7ca, 0x282e2, 0x210c1 }) |code| {
        try expect_written(&finder, code);
    }
    // One font has both of the last ones, so the second one asked for no other.
    const last = opened_for(&finder, 0x210c1) orelse return error.LetterMissing;
    try std.testing.expectEqual(last, opened_for(&finder, 0x282e2));
    // Of what nobody else can draw, all the fonts are looked through once, whoever asks.
    for ([_]u21{ 0x1f210, 0x31e1, 0x1f211, 0x1f210 }) |code| _ = opened_for(&finder, code);
    try std.testing.expectEqual(1, finder.inner.lists[0].searches);
    // What was found for a letter takes no other that the system has somewhere else, as these of
    // Mongolian and of Lisu, which are in fonts that are in the list by now.
    for ([_]u21{ 0x1d2b, 0x2c7c, 0x1820, 0xa4d0 }) |code| try expect_same_font(&finder, code);
    // And some of everything else.
    var code: u21 = 0x61;
    while (code < 0x32000) : (code += 0x80) {
        if (code < 0xd800 or code >= 0xf900) try expect_written(&finder, code);
    }
}

fn expect_written(finder: *FontFinder, code: u21) !void {
    const list = &finder.inner.lists[0];
    const theirs = chosen_for(list.fonts[0].descriptor, code) orelse return;
    defer cf.CFRelease(theirs);
    if (is_last_resort(theirs)) return;
    // Some hundreds are only in one that nobody else can draw.
    const map, _ = map_font(theirs) orelse return;
    files.unmap_file(map);
    if (opened_for(finder, code) != null) return;
    var room: [name_size_max]u8 = undefined;
    std.debug.print("{x} is only in {s}\n", .{ code, name_of(theirs, &room) orelse "" });
    return error.LetterMissing;
}

fn expect_same_font(finder: *FontFinder, code: u21) !void {
    const list = &finder.inner.lists[0];
    const theirs = chosen_for(list.fonts[0].descriptor, code) orelse return error.LetterMissing;
    defer cf.CFRelease(theirs);
    const ours = opened_for(finder, code) orelse return error.LetterMissing;
    var rooms: [2][name_size_max]u8 = undefined;
    try std.testing.expectEqualStrings(
        name_of(theirs, &rooms[0]).?,
        name_of(finder.inner.font_of(ours).descriptor, &rooms[1]).?,
    );
}

fn opened_for(finder: *FontFinder, code: u21) ?Candidate {
    var found = finder.find(0, code, null);
    while (found) |candidate| : (found = finder.find(0, code, candidate)) {
        if (finder.open(candidate) != null) return candidate;
    }
    return null;
}
