//! Which fonts this computer has, in the order in which Fontconfig would use them (ADR 0015).
//!
//! Fontconfig is asked once, while starting, because it takes some 10 ms. From then on, looking
//! for a font that has a character goes over a list and asks for no memory. A font installed later
//! is not seen until the app starts again.

const std = @import("std");
const c = @import("libraries");
const stdx = @import("stdx");
const Candidate = files.Candidate;
const Family = files.Family;
const FoundFile = files.FoundFile;
const Map = files.Map;
const files = @import("font_files.zig");
const lists = @import("font_lists.zig");
const map_file = files.map_file;
const Names = files.Names;
const assert = stdx.assert;

/// This many fonts of each family are kept. After some hundreds, the rest are repetitions.
const list_length_max = 512;
const languages_max = 64;

/// The families that this computer has, in memory of `arena`.
pub fn list_families(arena: std.mem.Allocator) Names.Error![]const [:0]const u8 {
    const config = c.FcInitLoadConfigAndFonts() orelse return error.FontsUnavailable;
    defer c.FcConfigDestroy(config);
    return families_in(arena, config);
}

fn families_in(arena: std.mem.Allocator, config: *c.FcConfig) Names.Error![]const [:0]const u8 {
    const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
    defer c.FcPatternDestroy(pattern);
    const wanted = c.FcObjectSetCreate() orelse return error.OutOfMemory;
    defer c.FcObjectSetDestroy(wanted);
    for ([_][:0]const u8{ c.FC_FAMILY, c.FC_SCALABLE, c.FC_COLOR }) |object| {
        if (c.FcObjectSetAdd(wanted, object.ptr) == 0) return error.OutOfMemory;
    }
    const set = c.FcFontList(config, pattern, wanted);
    if (set == null) return error.OutOfMemory;
    defer c.FcFontSetDestroy(set);
    var names: Names = .{};
    for (0..@intCast(set.*.nfont)) |index| {
        if (!is_painted(set.*.fonts[index])) continue;
        // The first one is the usual name, and the others are the same one in other languages.
        var name: [*c]c.FcChar8 = null;
        const found = c.FcPatternGetString(set.*.fonts[index], c.FC_FAMILY, 0, &name);
        if (found == c.FcResultMatch) try names.add(arena, std.mem.span(name));
    }
    return names.sorted();
}

/// Letters come from outlines and emoji from pictures in color. A font that only has pictures in
/// black and white, as the ones of a terminal without windows, is of no use here.
fn is_painted(font: ?*c.FcPattern) bool {
    for ([_][:0]const u8{ c.FC_SCALABLE, c.FC_COLOR }) |object| {
        var is_so: c.FcBool = c.FcFalse;
        const found = c.FcPatternGetBool(font, object.ptr, 0, &is_so);
        if (found == c.FcResultMatch and is_so != c.FcFalse) return true;
    }
    return false;
}

/// The fonts that a list may have. They are chosen before they are sorted, because a sorted list
/// leaves out those that add no character to the ones before.
fn painted_fonts(config: *c.FcConfig) error{OutOfMemory}!*c.FcFontSet {
    const result = c.FcFontSetCreate() orelse return error.OutOfMemory;
    errdefer c.FcFontSetDestroy(result);
    for ([_]c.FcSetName{ c.FcSetSystem, c.FcSetApplication }) |name| {
        const set = c.FcConfigGetFonts(config, name) orelse continue;
        for (0..@intCast(set.*.nfont)) |index| {
            const font = set.*.fonts[index] orelse continue;
            if (!is_painted(font)) continue;
            c.FcPatternReference(font);
            if (c.FcFontSetAdd(result, font) != 0) continue;
            c.FcPatternDestroy(font);
            return error.OutOfMemory;
        }
    }
    return result;
}

test "font finder: it lists the families, and each one gives fonts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const names = try list_families(arena.allocator());
    // A machine without fonts has none.
    if (names.len == 0) return;
    for (names[1..], names[0 .. names.len - 1]) |name, before| {
        try std.testing.expect(!std.mem.eql(u8, name, before));
    }
    const missing = "nobody has this one";
    const families = [_]Family{
        .{ .name = names[0] },
        .{ .name = missing },
        .{ .name = missing, .weight = 700, .fallbacks = &.{names[0]} },
    };
    var finder: FontFinder = try .init(std.testing.allocator, .{
        .families = &families,
        .files_max = 1,
    });
    defer finder.deinit(std.testing.allocator);
    try std.testing.expectEqual(null, finder.lists[0].used_instead_of(families[0]));
    try std.testing.expect(finder.lists[1].used_instead_of(families[1]) != null);
    // The first of its fallbacks that is here takes its place.
    const used = finder.lists[2].used_instead_of(families[2]) orelse return error.NotReplaced;
    try std.testing.expect(files.is_same_name(names[0], used));
}

const List = struct {
    set: *c.FcFontSet,

    fn fonts(list: List) []?*c.FcPattern {
        const count: usize = @intCast(list.set.nfont);
        return list.set.fonts[0..@min(count, list_length_max)];
    }

    /// The family of the first font, if it is not the one that was asked for.
    fn used_instead_of(list: List, family: Family) ?[]const u8 {
        var used: ?[]const u8 = null;
        // The same family has a name for each language.
        for (0..languages_max) |index| {
            var name: [*c]c.FcChar8 = null;
            const font = list.fonts()[0];
            const found = c.FcPatternGetString(font, c.FC_FAMILY, @intCast(index), &name);
            if (found != c.FcResultMatch) break;
            if (!family.is_replaced_by(std.mem.span(name))) return null;
            if (index == 0) used = std.mem.span(name);
        }
        return used;
    }
};

const SetDefaults = fn (*c.FcConfig, *c.FcPattern) callconv(.c) void;

/// Null with an older Fontconfig, which does not have it. It is asked while the program runs: Zig
/// takes the address of a weak symbol as never null, and its linker wants it to be there.
fn find_set_defaults(name: [:0]const u8) ?*const SetDefaults {
    return @ptrCast(@alignCast(std.c.dlsym(null, name.ptr)));
}

pub const FontFinder = struct {
    /// Null until `fill`.
    config: ?*c.FcConfig = null,
    lists: []List,
    lists_ready: u32 = 0,
    /// Of the files that were opened, to close them at the end.
    maps: []Map,
    maps_count: u32 = 0,

    pub const Options = lists.Options;

    pub fn init(allocator: std.mem.Allocator, options: Options) lists.Error!FontFinder {
        return lists.init_filled(FontFinder, allocator, options);
    }

    /// With room for what `fill` finds.
    pub fn prepare(allocator: std.mem.Allocator, options: Options) lists.Error!FontFinder {
        assert(options.families.len > 0);
        assert(options.files_max > 0);
        const maps = try stdx.reserve(allocator, Map, options.files_max);
        errdefer stdx.release(allocator, maps);
        return .{ .lists = try stdx.reserve(allocator, List, options.families.len), .maps = maps };
    }

    /// Asks the system, once. It reserves nothing, so another thread may do it.
    pub fn fill(finder: *FontFinder, families: []const Family) lists.Error!void {
        assert(finder.config == null);
        assert(families.len == finder.lists.len);
        // Not the one that other libraries of the process share, so nobody else can change it.
        const config = c.FcInitLoadConfigAndFonts() orelse return error.FontsUnavailable;
        finder.config = config;
        const set_defaults = find_set_defaults("FcConfigSetDefaultSubstitute");
        const painted = try painted_fonts(config);
        defer c.FcFontSetDestroy(painted);
        for (families, finder.lists, 0..) |family, *list, index| {
            list.* = .{ .set = try sort(config, painted, family, set_defaults) };
            finder.lists_ready += 1;
            if (list.used_instead_of(family)) |name| files.tell_replaced(families, index, name);
        }
    }

    pub fn deinit(finder: *FontFinder, allocator: std.mem.Allocator) void {
        for (finder.maps[0..finder.maps_count]) |map| files.unmap_file(map);
        for (finder.lists[0..finder.lists_ready]) |list| c.FcFontSetDestroy(list.set);
        if (finder.config) |config| c.FcConfigDestroy(config);
        stdx.release(allocator, finder.lists);
        stdx.release(allocator, finder.maps);
        finder.* = undefined;
    }

    fn sort(
        config: *c.FcConfig,
        painted: *c.FcFontSet,
        family: Family,
        set_defaults: ?*const SetDefaults,
    ) lists.Error!*c.FcFontSet {
        const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pattern);
        const weight = c.FcWeightFromOpenType(family.weight);
        const slant: c_int = if (family.is_italic) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN;
        const is_added = c.FcPatternAddString(pattern, c.FC_FAMILY, family.name.ptr) != 0 and
            c.FcPatternAddInteger(pattern, c.FC_WEIGHT, weight) != 0 and
            c.FcPatternAddInteger(pattern, c.FC_SLANT, slant) != 0;
        if (!is_added) return error.OutOfMemory;
        // Each one goes after those that are there.
        for (family.fallbacks) |name| {
            if (c.FcPatternAddString(pattern, c.FC_FAMILY, name.ptr) == 0) {
                return error.OutOfMemory;
            }
        }
        if (c.FcConfigSubstitute(config, pattern, c.FcMatchPattern) == 0) return error.OutOfMemory;
        // The old one loads all the fonts of the system again to know the languages.
        if (set_defaults) |set| set(config, pattern) else c.FcDefaultSubstitute(pattern);
        var result: c.FcResult = undefined;
        // Trimmed: the ones that add no character to those before are left out.
        var sets = [1][*c]c.FcFontSet{painted};
        const set = c.FcFontSetSort(config, &sets, 1, pattern, c.FcTrue, null, &result);
        if (set == null) return error.NoFonts;
        if (set.*.nfont > 0) return set;
        c.FcFontSetDestroy(set);
        return error.NoFonts;
    }

    /// The first font of the family that has the character, after `previous` if there is one.
    pub fn find(
        finder: *const FontFinder,
        family: u32,
        code: u21,
        previous: ?Candidate,
    ) ?Candidate {
        assert(family < finder.lists.len);
        if (previous) |candidate| assert(candidate.family == family);
        const first = if (previous) |candidate| candidate.position + 1 else 0;
        const fonts = finder.lists[family].fonts();
        for (fonts[@min(first, fonts.len)..], first..) |font, position| {
            var characters: ?*c.FcCharSet = null;
            const found = c.FcPatternGetCharSet(font, c.FC_CHARSET, 0, &characters);
            if (found != c.FcResultMatch) continue;
            if (c.FcCharSetHasChar(characters, code) == 0) continue;
            return .{ .family = family, .position = @intCast(position) };
        }
        return null;
    }

    /// Null when the file is gone or cannot be read. Then the next candidate may do. Asking twice
    /// for the same one opens it twice, so whoever asks keeps what it got.
    pub fn open(finder: *FontFinder, candidate: Candidate) ?FoundFile {
        if (finder.maps_count == finder.maps.len) return null;
        const font = finder.lists[candidate.family].fonts()[candidate.position];
        var path: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(font, c.FC_FILE, 0, &path) != c.FcResultMatch) return null;
        var index: c_int = 0;
        if (c.FcPatternGetInteger(font, c.FC_INDEX, 0, &index) != c.FcResultMatch) return null;
        if (index < 0) return null;
        const map = map_file(@ptrCast(path)) orelse return null;
        finder.maps[finder.maps_count] = map;
        finder.maps_count += 1;
        return .{ .bytes = map, .index = @intCast(index) };
    }
};

/// Fonts of its own, and none of this computer.
const Shelf = struct {
    folder: std.testing.TmpDir,
    config: *c.FcConfig,

    fn init(names: []const []const u8, fonts: []const []const u8) !Shelf {
        var folder = std.testing.tmpDir(.{});
        errdefer folder.cleanup();
        const config = c.FcConfigCreate() orelse return error.OutOfMemory;
        errdefer c.FcConfigDestroy(config);
        const io = std.testing.io;
        for (names, fonts) |name, bytes| {
            try folder.dir.writeFile(io, .{ .sub_path = name, .data = bytes });
            var room: [std.fs.max_path_bytes]u8 = undefined;
            const size = try folder.dir.realPathFile(io, name, room[0 .. room.len - 1]);
            room[size] = 0;
            if (c.FcConfigAppFontAddFile(config, &room) == 0) return error.NotAdded;
        }
        return .{ .folder = folder, .config = config };
    }

    fn deinit(shelf: *Shelf) void {
        c.FcConfigDestroy(shelf.config);
        shelf.folder.cleanup();
    }
};

test "font finder: a font that cannot be painted is neither listed nor found" {
    const fonts_of_tests = @import("test_fonts");
    var shelf: Shelf = try .init(
        &.{ "bits.otb", "latin.ttf", "emoji.ttf" },
        &.{ fonts_of_tests.bits, fonts_of_tests.latin, fonts_of_tests.emoji },
    );
    defer shelf.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const names = try families_in(arena.allocator(), shelf.config);
    try std.testing.expectEqual(2, names.len);
    try std.testing.expectEqualStrings("Noto Color Emoji", names[0]);
    try std.testing.expectEqualStrings("Noto Sans", names[1]);
    // Also when somebody asks for it, and then it says which one goes in its place.
    const wanted: Family = .{ .name = "Bits" };
    const painted = try painted_fonts(shelf.config);
    defer c.FcFontSetDestroy(painted);
    const list: List = .{ .set = try FontFinder.sort(shelf.config, painted, wanted, null) };
    defer c.FcFontSetDestroy(list.set);
    try std.testing.expectEqual(2, list.fonts().len);
    try std.testing.expect(list.used_instead_of(wanted) != null);

    var only: Shelf = try .init(&.{"bits.otb"}, &.{fonts_of_tests.bits});
    defer only.deinit();
    const none = try painted_fonts(only.config);
    defer c.FcFontSetDestroy(none);
    try std.testing.expectError(error.NoFonts, FontFinder.sort(only.config, none, wanted, null));
}

test "font finder: it finds letters, skips the previous one and opens the file" {
    // Depends on the fonts of this computer, so it asks only for what any desktop has.
    const families = [_]Family{
        .{ .name = "sans" },
        .{ .name = "monospace", .weight = 700 },
        .{ .name = "serif", .is_italic = true },
    };
    const options: FontFinder.Options = .{ .families = &families, .files_max = 3 };
    var finder: FontFinder = FontFinder.init(std.testing.allocator, options) catch |failure| {
        // A machine without fonts is right to say so.
        try std.testing.expectEqual(error.NoFonts, failure);
        return;
    };
    defer finder.deinit(std.testing.allocator);
    for (0..families.len) |family| {
        const first = finder.find(@intCast(family), 'a', null) orelse return error.NoLetterA;
        const file = finder.open(first) orelse return error.NoFile;
        try std.testing.expect(file.bytes.len > 1_000);
        if (finder.find(@intCast(family), 'a', first)) |second| {
            try std.testing.expect(second.position > first.position);
        }
        // Nobody has a character that does not exist.
        try std.testing.expectEqual(null, finder.find(@intCast(family), 0x10ffff, null));
    }
    // There is no place for another file.
    const again = finder.find(0, 'a', null).?;
    try std.testing.expectEqual(null, finder.open(again));
}

test "font finder: the families that the app chose come before those of the system" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const names = try list_families(arena.allocator());
    // Without two of them there is nothing to choose.
    if (names.len < 2) return;
    const missing = "gpuzi: a family that nobody has";
    for ([_][:0]const u8{ names[0], names[names.len - 1] }) |chosen| {
        var finder: FontFinder = try .init(std.testing.allocator, .{
            .families = &.{ .{ .name = chosen }, .{ .name = missing, .fallbacks = &.{chosen} } },
            .files_max = 1,
        });
        defer finder.deinit(std.testing.allocator);
        var paths: [2][*:0]const u8 = undefined;
        for (&paths, finder.lists) |*path, list| {
            var found: [*c]u8 = null;
            const result = c.FcPatternGetString(list.fonts()[0], c.FC_FILE, 0, &found);
            try std.testing.expect(result == c.FcResultMatch);
            path.* = found;
        }
        try std.testing.expectEqualStrings(std.mem.span(paths[0]), std.mem.span(paths[1]));
    }
}

test "font finder: an older Fontconfig, without the function that is looked for, also works" {
    try std.testing.expectEqual(null, find_set_defaults("FcThereIsNoFunctionOfThisName"));
    const config = c.FcInitLoadConfigAndFonts() orelse return error.FontsUnavailable;
    defer c.FcConfigDestroy(config);
    const painted = try painted_fonts(config);
    defer c.FcFontSetDestroy(painted);
    const set = FontFinder.sort(config, painted, .{ .name = "sans" }, null) catch |failure| {
        // A machine without fonts is right to say so.
        try std.testing.expectEqual(error.NoFonts, failure);
        return;
    };
    defer c.FcFontSetDestroy(set);
    try std.testing.expect(set.nfont > 0);
}
