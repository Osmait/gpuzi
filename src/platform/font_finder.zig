//! Which fonts this computer has, in the order in which Fontconfig would use them (ADR 0015).
//!
//! Fontconfig is asked once, while starting, because it takes some 10 ms. From then on, looking
//! for a font that has a character goes over a list and asks for no memory. A font installed later
//! is not seen until the app starts again.

const std = @import("std");
const c = @import("libraries");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const Family = struct {
    /// As Fontconfig knows it, such as "Inter" or "sans".
    name: [:0]const u8,
    /// From 100, thin, to 900, black. 400 is the usual one.
    weight: u16 = 400,
    is_italic: bool = false,
};

/// One font of one list.
pub const Candidate = struct { family: u32, position: u32 };

/// The file stays in memory until `FontFinder.deinit`.
pub const FoundFile = struct { bytes: []const u8, index: u32 };

/// The bytes of a file, as the system lends them.
const Map = []align(std.heap.page_size_min) const u8;

/// This many fonts of each family are kept. After some hundreds, the rest are repetitions.
const list_length_max = 512;

const List = struct {
    set: *c.FcFontSet,

    fn fonts(list: List) []?*c.FcPattern {
        const count: usize = @intCast(list.set.nfont);
        return list.set.fonts[0..@min(count, list_length_max)];
    }
};

/// Null with an older Fontconfig, which does not have it.
const set_defaults = @extern(?*const fn (*c.FcConfig, *c.FcPattern) callconv(.c) void, .{
    .name = "FcConfigSetDefaultSubstitute",
    .linkage = .weak,
});

pub const FontFinder = struct {
    config: *c.FcConfig,
    lists: []List,
    /// Of the files that were opened, to close them at the end.
    maps: []Map,
    maps_count: u32 = 0,

    pub const Options = struct {
        families: []const Family,
        /// How many files may be open. The same as the fonts that the app may open.
        files_max: u32,
    };

    pub const Error = error{ OutOfMemory, FontsUnavailable, NoFonts };

    pub fn init(allocator: std.mem.Allocator, options: Options) Error!FontFinder {
        assert(options.families.len > 0);
        assert(options.files_max > 0);
        const maps = try allocator.alloc(Map, options.files_max);
        errdefer allocator.free(maps);
        const lists = try allocator.alloc(List, options.families.len);
        errdefer allocator.free(lists);
        // Not the one that other libraries of the process share, so nobody else can change it.
        const config = c.FcInitLoadConfigAndFonts() orelse return error.FontsUnavailable;
        errdefer c.FcConfigDestroy(config);
        var ready: u32 = 0;
        errdefer for (lists[0..ready]) |list| c.FcFontSetDestroy(list.set);
        for (options.families, lists) |family, *list| {
            list.* = .{ .set = try sort(config, family) };
            ready += 1;
        }
        return .{ .config = config, .lists = lists, .maps = maps };
    }

    pub fn deinit(finder: *FontFinder, allocator: std.mem.Allocator) void {
        for (finder.maps[0..finder.maps_count]) |map| std.posix.munmap(map);
        for (finder.lists) |list| c.FcFontSetDestroy(list.set);
        c.FcConfigDestroy(finder.config);
        allocator.free(finder.lists);
        allocator.free(finder.maps);
        finder.* = undefined;
    }

    fn sort(config: *c.FcConfig, family: Family) Error!*c.FcFontSet {
        const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pattern);
        const weight = c.FcWeightFromOpenType(family.weight);
        const slant: c_int = if (family.is_italic) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN;
        const is_added = c.FcPatternAddString(pattern, c.FC_FAMILY, family.name.ptr) != 0 and
            c.FcPatternAddInteger(pattern, c.FC_WEIGHT, weight) != 0 and
            c.FcPatternAddInteger(pattern, c.FC_SLANT, slant) != 0;
        if (!is_added) return error.OutOfMemory;
        if (c.FcConfigSubstitute(config, pattern, c.FcMatchPattern) == 0) return error.OutOfMemory;
        // The old one loads all the fonts of the system again to know the languages.
        if (set_defaults) |set| set(config, pattern) else c.FcDefaultSubstitute(pattern);
        var result: c.FcResult = undefined;
        // Trimmed: the ones that add no character to those before are left out.
        const set = c.FcFontSort(config, pattern, c.FcTrue, null, &result);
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

/// The part of the file that nobody reads takes no memory. An update of the system writes a new
/// file with the same name, and this one stays as it was.
fn map_file(path: [*:0]const u8) ?Map {
    const flags: std.c.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true };
    const descriptor = std.c.open(path, flags);
    if (descriptor < 0) return null;
    defer _ = std.c.close(descriptor);
    const size = std.c.lseek(descriptor, 0, std.c.SEEK.END);
    if (size <= 0 or size > std.math.maxInt(u32)) return null;
    return std.posix.mmap(
        null,
        @intCast(size),
        .{ .READ = true },
        .{ .TYPE = .PRIVATE },
        descriptor,
        0,
    ) catch null;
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
