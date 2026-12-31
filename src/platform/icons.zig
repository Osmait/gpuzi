//! Icons found by name and size, with the rules of the freedesktop Icon Theme Specification.
//!
//! The index of each theme is read once, while starting: the theme that the app names, the themes
//! it inherits, and hicolor last. Then looking for an icon only asks whether files exist.
//!
//! What was not found is remembered until one of the folders of the themes changes. The
//! specification asks whoever installs an icon to touch the folder of its theme.

const std = @import("std");
const stdx = @import("stdx");
const system = @import("system.zig");
const assert = stdx.assert;
const now_ns = @import("clock.zig").now_ns;

/// Longer paths are skipped, as if their file did not exist.
pub const path_max = 4096;

/// Where a path is written. The file name ends in a zero for the system.
pub const Path = [path_max]u8;

pub const IconFinder = struct {
    /// Every name is kept here, and the rest says where.
    names: []u8,
    names_used: u32 = 0,
    bases: [bases_max]Text = undefined,
    base_count: u32 = 0,
    themes: [themes_max]Theme = undefined,
    theme_count: u32 = 0,
    directories: []Directory,
    directory_count: u32 = 0,
    /// Which icons are not there. Each one says its name, its size and how the folders were then,
    /// all in one number, so that several threads may look for icons at once.
    missing: []std.atomic.Value(u64),

    pub const Options = struct {
        /// The theme of the desktop, such as "breeze" or "Adwaita".
        theme: []const u8 = "hicolor",
        /// Where themes are, in order. Null for those that the environment says.
        bases: ?[]const []const u8 = null,
        /// Of every theme together. hicolor alone has some 650.
        directories_max: u32 = 4096,
        /// Of the largest index.theme.
        index_bytes_max: u32 = 512 * 1024,
    };

    pub const Error = std.mem.Allocator.Error || error{
        /// Its index does not fit in the limits.
        ThemeTooLarge,
    };

    /// The bytes of what `find` returned, for `Ui.load_image`.
    pub const read = read_file;

    const bases_max = 16;
    /// The one asked for, those it inherits from, and hicolor.
    const themes_max = 16;
    const names_size = 256 * 1024;
    /// A power of two. Two that need the same place are looked for again each time.
    const missing_max = 1024;

    /// Of an icon, in points, and of how many pixels each point has. A theme is a file of somebody
    /// else, and beyond these the arithmetic of the sizes would overflow.
    const size_max = 16_384;
    const scale_max = 32;

    const Text = struct { start: u32, len: u32 };

    const Theme = struct { name: Text, first: u32, count: u32 };

    /// Where themes are now, and when their folders changed.
    const Places = struct {
        stamp: u64,
        /// A bit for each base that has the folder of the theme.
        bases: [themes_max]u16,
    };

    const Directory = struct {
        name: Text,
        size: u32,
        scale: u32 = 1,
        kind: enum { fixed, scalable, threshold } = .threshold,
        size_min: u32,
        size_max: u32,
        threshold: u32 = 2,

        /// Of the spec, `DirectoryMatchesSize`.
        fn matches(directory: Directory, size: u32, scale: u32) bool {
            if (directory.scale != scale) return false;
            return switch (directory.kind) {
                .fixed => directory.size == size,
                .scalable => directory.size_min <= size and size <= directory.size_max,
                .threshold => directory.size -| directory.threshold <= size and
                    size <= directory.size + directory.threshold,
            };
        }

        /// Of the spec, `DirectorySizeDistance`, in pixels on the screen. Of a threshold, from its
        /// ends, as GTK does: the spec says the smallest and largest size there, a known mistake.
        fn distance(directory: Directory, size: u32, scale: u32) u32 {
            const wanted = size * scale;
            const low, const high = switch (directory.kind) {
                .fixed => .{ directory.size, directory.size },
                .scalable => .{ directory.size_min, directory.size_max },
                .threshold => .{
                    directory.size -| directory.threshold,
                    directory.size + directory.threshold,
                },
            };
            if (wanted < low * directory.scale) return low * directory.scale - wanted;
            if (wanted > high * directory.scale) return wanted - high * directory.scale;
            return 0;
        }
    };

    /// Reads the index of the theme and of those it inherits. A theme that is missing is not an
    /// error: hicolor and the loose files remain.
    pub fn init(allocator: std.mem.Allocator, options: Options) Error!IconFinder {
        const names = try stdx.reserve(allocator, u8, names_size);
        errdefer stdx.release(allocator, names);
        const directories = try stdx.reserve(allocator, Directory, options.directories_max);
        errdefer stdx.release(allocator, directories);
        const missing = try stdx.reserve(allocator, std.atomic.Value(u64), missing_max);
        errdefer stdx.release(allocator, missing);
        @memset(missing, .init(0));
        const index = try stdx.reserve(allocator, u8, options.index_bytes_max);
        defer stdx.release(allocator, index);
        var finder: IconFinder = .{
            .names = names,
            .directories = directories,
            .missing = missing,
        };
        if (options.bases) |bases| {
            for (bases) |base| finder.add_base(base);
        } else {
            finder.add_bases_of_environment();
        }
        try finder.add_theme(options.theme);
        // The themes that each one inherits are added while reading it, so the list grows.
        var position: u32 = 0;
        while (position < finder.theme_count) : (position += 1) {
            try finder.read_theme(allocator, position, index);
            if (position + 1 == finder.theme_count) try finder.add_theme("hicolor");
        }
        return finder;
    }

    pub fn deinit(finder: *IconFinder, allocator: std.mem.Allocator) void {
        stdx.release(allocator, finder.missing);
        stdx.release(allocator, finder.directories);
        stdx.release(allocator, finder.names);
        finder.* = undefined;
    }

    /// Of the spec, `FindIcon`: the theme, those it inherits, hicolor, and then a file of that
    /// name in the places of the themes. `size` is in points, and `scale` how many pixels each
    /// has. In each place a PNG comes before an SVG. Null when there is none.
    pub fn find(
        finder: *const IconFinder,
        name: []const u8,
        size: u32,
        scale: u32,
        path: *Path,
    ) ?[:0]const u8 {
        return finder.find_ending(name, size, scale, &.{ ".png", ".svg" }, path);
    }

    /// Without the SVG files: for an app that has no room for them, or for after one that
    /// `Ui.load_image` refused.
    pub fn find_png(
        finder: *const IconFinder,
        name: []const u8,
        size: u32,
        scale: u32,
        path: *Path,
    ) ?[:0]const u8 {
        return finder.find_ending(name, size, scale, &.{".png"}, path);
    }

    fn find_ending(
        finder: *const IconFinder,
        name: []const u8,
        size_asked: u32,
        scale_asked: u32,
        endings: []const []const u8,
        path: *Path,
    ) ?[:0]const u8 {
        const size = std.math.clamp(size_asked, 1, size_max);
        const scale = std.math.clamp(scale_asked, 1, scale_max);
        if (name.len == 0 or std.mem.indexOfScalar(u8, name, 0) != null) return null;
        // An icon of a desktop file may be the path of a file.
        if (name[0] == '/') return existing(path, &.{name});
        if (std.mem.indexOfScalar(u8, name, '/') != null) return null;
        const places = finder.look_at_places(path);
        var hash: std.hash.Wyhash = .init(places.stamp);
        hash.update(name);
        hash.update(std.mem.asBytes(&[_]u64{ size, scale, endings.len }));
        // Zero is of an empty place.
        const asked = hash.final() | 1;
        const missing = &finder.missing[asked >> 32 & (missing_max - 1)];
        if (missing.load(.monotonic) == asked) return null;
        const wanted: Wanted = .{ .name = name, .size = size, .scale = scale, .endings = endings };
        for (finder.themes[0..finder.theme_count], 0..) |theme, position| {
            const bases = places.bases[position];
            if (finder.find_in(theme, bases, &wanted, path)) |found| return found;
        }
        for (finder.bases[0..finder.base_count]) |base| {
            for (endings) |ending| {
                const parts = [_][]const u8{ finder.text(base), "/", name, ending };
                if (existing(path, &parts)) |found| return found;
            }
        }
        missing.store(asked, .monotonic);
        return null;
    }

    fn look_at_places(finder: *const IconFinder, path: *Path) Places {
        var hash: std.hash.Wyhash = .init(0);
        var places: Places = .{ .stamp = 0, .bases = @splat(0) };
        for (finder.bases[0..finder.base_count], 0..) |base, base_index| {
            const base_text = finder.text(base);
            const base_time = changed_at(path, &.{base_text}) orelse continue;
            hash.update(std.mem.asBytes(&[_]i128{ base_index, base_time }));
            for (finder.themes[0..finder.theme_count], 0..) |theme, position| {
                const parts = [_][]const u8{ base_text, "/", finder.text(theme.name) };
                const time = changed_at(path, &parts) orelse continue;
                hash.update(std.mem.asBytes(&[_]i128{ position, time }));
                places.bases[position] |= @as(u16, 1) << @intCast(base_index);
            }
        }
        places.stamp = hash.final();
        return places;
    }

    const Wanted = struct {
        name: []const u8,
        size: u32,
        scale: u32,
        endings: []const []const u8,
    };

    /// Of the spec, `LookupIcon`: a directory of that size, else the one of the nearest size.
    fn find_in(
        finder: *const IconFinder,
        theme: Theme,
        bases: u16,
        wanted: *const Wanted,
        path: *Path,
    ) ?[:0]const u8 {
        if (bases == 0) return null;
        const directories = finder.directories[theme.first..][0..theme.count];
        for (directories) |directory| {
            if (!directory.matches(wanted.size, wanted.scale)) continue;
            if (finder.in_bases(theme, bases, directory, wanted, path)) |found| return found;
        }
        var nearest: ?Directory = null;
        var distance_min: u32 = std.math.maxInt(u32);
        for (directories) |directory| {
            const distance = directory.distance(wanted.size, wanted.scale);
            if (distance >= distance_min) continue;
            if (finder.in_bases(theme, bases, directory, wanted, path) == null) continue;
            nearest = directory;
            distance_min = distance;
        }
        return finder.in_bases(theme, bases, nearest orelse return null, wanted, path);
    }

    fn in_bases(
        finder: *const IconFinder,
        theme: Theme,
        bases: u16,
        directory: Directory,
        wanted: *const Wanted,
        path: *Path,
    ) ?[:0]const u8 {
        for (finder.bases[0..finder.base_count], 0..) |base, base_index| {
            if (bases >> @intCast(base_index) & 1 == 0) continue;
            for (wanted.endings) |ending| {
                const parts = [_][]const u8{
                    finder.text(base),           "/", finder.text(theme.name), "/",
                    finder.text(directory.name), "/", wanted.name,             ending,
                };
                if (existing(path, &parts)) |found| return found;
            }
        }
        return null;
    }

    /// As GTK and Qt look: the home of the user, the shared data, and the loose pixmaps.
    fn add_bases_of_environment(finder: *IconFinder) void {
        var buffer: Path = undefined;
        if (getenv("HOME")) |home| {
            finder.add_base(join(&buffer, &.{ home, "/.icons" }) orelse "");
            if (getenv("XDG_DATA_HOME")) |data| {
                finder.add_base(join(&buffer, &.{ data, "/icons" }) orelse "");
            } else {
                finder.add_base(join(&buffer, &.{ home, "/.local/share/icons" }) orelse "");
            }
        }
        const shared = getenv("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share";
        var places = std.mem.tokenizeScalar(u8, shared, ':');
        while (places.next()) |place| {
            const trimmed = std.mem.trimEnd(u8, place, "/");
            finder.add_base(join(&buffer, &.{ trimmed, "/icons" }) orelse "");
        }
        finder.add_base("/usr/share/pixmaps");
    }

    /// One that is relative, repeated or too many is left out.
    fn add_base(finder: *IconFinder, base: []const u8) void {
        if (base.len == 0 or base[0] != '/') return;
        if (finder.base_count == bases_max) return;
        for (finder.bases[0..finder.base_count]) |known| {
            if (std.mem.eql(u8, finder.text(known), base)) return;
        }
        const kept = finder.keep(base) orelse return;
        finder.bases[finder.base_count] = kept;
        finder.base_count += 1;
    }

    fn add_theme(finder: *IconFinder, name: []const u8) Error!void {
        if (name.len == 0 or std.mem.indexOfAny(u8, name, "/\x00") != null) return;
        for (finder.themes[0..finder.theme_count]) |known| {
            if (std.mem.eql(u8, finder.text(known.name), name)) return;
        }
        if (finder.theme_count == themes_max) return error.ThemeTooLarge;
        const kept = finder.keep(name) orelse return error.ThemeTooLarge;
        finder.themes[finder.theme_count] = .{ .name = kept, .first = 0, .count = 0 };
        finder.theme_count += 1;
    }

    /// The first index.theme of that name, in the order of the places.
    fn read_theme(
        finder: *IconFinder,
        allocator: std.mem.Allocator,
        position: u32,
        buffer: []u8,
    ) Error!void {
        const theme = &finder.themes[position];
        theme.first = finder.directory_count;
        var path: Path = undefined;
        for (finder.bases[0..finder.base_count]) |base| {
            const parts = [_][]const u8{
                finder.text(base), "/", finder.text(theme.name), "/index.theme",
            };
            const found = existing(&path, &parts) orelse continue;
            const bytes = read_file(found, buffer) catch |failure| switch (failure) {
                error.TooLarge => return error.ThemeTooLarge,
                // Gone since it was seen, or not readable: as if there were none.
                error.Unreadable => continue,
            };
            var sections = try find_sections(allocator, bytes);
            defer sections.deinit(allocator);
            return finder.parse(position, &sections);
        }
    }

    /// The directories in the order of `Directories`, which is the order of the search.
    fn parse(finder: *IconFinder, position: u32, sections: *Sections) Error!void {
        const header = sections.get("Icon Theme") orelse return;
        var lists = [_][]const u8{
            value(header, "Directories") orelse "",
            value(header, "ScaledDirectories") orelse "",
        };
        for (&lists) |list| {
            var names = std.mem.tokenizeScalar(u8, list, ',');
            while (names.next()) |raw| {
                const name = std.mem.trim(u8, raw, " \t");
                // One that is listed again says nothing new.
                const section = sections.fetchRemove(name) orelse continue;
                try finder.add_directory(position, name, section.value);
            }
        }
        var parents = std.mem.tokenizeScalar(u8, value(header, "Inherits") orelse "", ',');
        while (parents.next()) |parent| try finder.add_theme(std.mem.trim(u8, parent, " \t"));
    }

    fn add_directory(
        finder: *IconFinder,
        position: u32,
        name: []const u8,
        keys: []const u8,
    ) Error!void {
        const size = number(keys, "Size") orelse return;
        if (size == 0) return;
        if (finder.directory_count == finder.directories.len) return error.ThemeTooLarge;
        var directory: Directory = .{
            .name = finder.keep(name) orelse return error.ThemeTooLarge,
            .size = size,
            .size_min = number(keys, "MinSize") orelse size,
            .size_max = number(keys, "MaxSize") orelse size,
        };
        directory.scale = @max(1, number(keys, "Scale") orelse 1);
        directory.threshold = number(keys, "Threshold") orelse 2;
        const sizes = [_]u32{
            directory.size,      directory.size_min, directory.size_max,
            directory.threshold,
        };
        // No icon is like that, so the directory is as good as missing.
        if (std.mem.max(u32, &sizes) > size_max or directory.scale > scale_max) return;
        const kind = value(keys, "Type") orelse "Threshold";
        if (std.mem.eql(u8, kind, "Fixed")) directory.kind = .fixed;
        if (std.mem.eql(u8, kind, "Scalable")) directory.kind = .scalable;
        finder.directories[finder.directory_count] = directory;
        finder.directory_count += 1;
        finder.themes[position].count += 1;
    }

    fn keep(finder: *IconFinder, bytes: []const u8) ?Text {
        if (bytes.len > finder.names.len - finder.names_used) return null;
        const start = finder.names_used;
        @memcpy(finder.names[start..][0..bytes.len], bytes);
        finder.names_used += @intCast(bytes.len);
        return .{ .start = start, .len = @intCast(bytes.len) };
    }

    fn text(finder: *const IconFinder, kept: Text) []const u8 {
        return finder.names[kept.start..][0..kept.len];
    }
};

/// The lines of each section of a file, up to the next one, by its name.
const Sections = std.StringHashMapUnmanaged([]const u8);

/// The index of a theme is a file of anybody, which may list more folders than it describes. So it
/// is read once for all of them. Of two sections with one name the first counts.
fn find_sections(allocator: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}!Sections {
    var sections: Sections = .empty;
    errdefer sections.deinit(allocator);
    var name: ?[]const u8 = null;
    var start: usize = 0;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.index) |line_start| {
        const line = std.mem.trim(u8, lines.next().?, " \t\r");
        const is_header = line.len >= 2 and line[0] == '[' and line[line.len - 1] == ']';
        if (!is_header) continue;
        try keep_section(&sections, allocator, name, bytes[start..line_start]);
        name = line[1 .. line.len - 1];
        start = lines.index orelse bytes.len;
    }
    try keep_section(&sections, allocator, name, bytes[start..]);
    return sections;
}

fn keep_section(
    sections: *Sections,
    allocator: std.mem.Allocator,
    name: ?[]const u8,
    lines: []const u8,
) error{OutOfMemory}!void {
    const entry = try sections.getOrPut(allocator, name orelse return);
    if (!entry.found_existing) entry.value_ptr.* = lines;
}

/// Of `key=value`, without spaces around either. A localized key, such as `Name[es]`, is another.
fn value(lines: []const u8, key: []const u8) ?[]const u8 {
    var each = std.mem.splitScalar(u8, lines, '\n');
    while (each.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, line[0..equals], " \t"), key)) continue;
        return std.mem.trim(u8, line[equals + 1 ..], " \t");
    }
    return null;
}

fn number(lines: []const u8, key: []const u8) ?u32 {
    return std.fmt.parseInt(u32, value(lines, key) orelse return null, 10) catch null;
}

fn getenv(name: [*:0]const u8) ?[]const u8 {
    const found = std.c.getenv(name) orelse return null;
    const bytes = std.mem.span(found);
    return if (bytes.len == 0) null else bytes;
}

/// The parts one after the other, ending in a zero. Null when they do not fit.
fn join(path: *Path, parts: []const []const u8) ?[:0]const u8 {
    var length: usize = 0;
    for (parts) |part| {
        if (part.len >= path.len - length) return null;
        @memcpy(path[length..][0..part.len], part);
        length += part.len;
    }
    path[length] = 0;
    return path[0..length :0];
}

/// The path, when a file there may be read.
fn existing(path: *Path, parts: []const []const u8) ?[:0]const u8 {
    const joined = join(path, parts) orelse return null;
    return if (system.can_read(joined)) joined else null;
}

/// When a folder last got something new or lost something. Null when it is not there.
fn changed_at(path: *Path, parts: []const []const u8) ?i128 {
    return system.changed_ns(join(path, parts) orelse return null);
}

pub const read_file = system.read_file;

const Tree = struct {
    directory: std.testing.TmpDir,
    path: Path = undefined,
    length: u32 = 0,
    /// What `found` gives back is in here, until it is called again.
    last: Path = undefined,

    fn init() !Tree {
        var tree: Tree = .{ .directory = std.testing.tmpDir(.{}) };
        tree.length = @intCast(try tree.directory.dir.realPath(std.testing.io, &tree.path));
        return tree;
    }

    fn base(tree: *const Tree) []const u8 {
        return tree.path[0..tree.length];
    }

    fn write(tree: *Tree, sub_path: []const u8, data: []const u8) !void {
        const io = std.testing.io;
        const parent_path = std.fs.path.dirname(sub_path);
        if (parent_path) |inside| try tree.directory.dir.createDirPath(io, inside);
        try tree.directory.dir.writeFile(io, .{ .sub_path = sub_path, .data = data });
    }

    /// The path that was found, after the base.
    fn found(
        tree: *Tree,
        finder: *const IconFinder,
        name: []const u8,
        size: u32,
        scale: u32,
    ) ?[]const u8 {
        const whole = finder.find(name, size, scale, &tree.last) orelse return null;
        assert(std.mem.startsWith(u8, whole, tree.base()));
        return whole[tree.length..];
    }
};

const mine =
    \\[Icon Theme]
    \\Name=Mine
    \\Inherits=parent
    \\Directories=16x16/apps,32x32/apps,48x48/apps,scalable/apps,16x16@2/apps
    \\
    \\[16x16/apps]
    \\Size=16
    \\Type=Fixed
    \\
    \\[32x32/apps]
    \\Size=32
    \\Type=Fixed
    \\
    \\[48x48/apps]
    \\Size=48
    \\
    \\[scalable/apps]
    \\Size=128
    \\Type=Scalable
    \\MinSize=64
    \\MaxSize=256
    \\
    \\[16x16@2/apps]
    \\Size=16
    \\Scale=2
    \\Type=Fixed
    \\
    \\[unlisted]
    \\Size=24
    \\
;

const parent_theme =
    \\[Icon Theme]
    \\Directories=24x24/apps
    \\
    \\[24x24/apps]
    \\Size=24
    \\Type=Fixed
    \\
;

fn test_finder(tree: *const Tree, directories_max: u32) IconFinder.Error!IconFinder {
    return IconFinder.init(std.testing.allocator, .{
        .theme = "mine",
        .bases = &.{tree.base()},
        .directories_max = directories_max,
    });
}

test "icons: a number of a theme that makes no sense leaves its directory out" {
    const lines = [_][]const u8{
        "Size=4294967295",               "Size=16\nThreshold=4294967295",
        "Size=16\nScale=4294967295",     "Size=16\nType=Scalable\nMaxSize=4294967295",
        "Size=16\nScale=33\nType=Fixed", "Size=16\nType=Scalable\nMinSize=16385",
    };
    for (lines) |line| {
        var tree: Tree = try .init();
        defer tree.directory.cleanup();
        var index: Path = undefined;
        const start = "[Icon Theme]\nDirectories=wrong,right\n[right]\nSize=16\n[wrong]\n";
        try tree.write("mine/index.theme", join(&index, &.{ start, line, "\n" }).?);
        try tree.write("mine/wrong/x.png", "png");
        try tree.write("mine/right/x.png", "png");
        var finder = try test_finder(&tree, 64);
        defer finder.deinit(std.testing.allocator);
        for ([_][2]u32{ .{ 16, 1 }, .{ 1, 32 }, .{ 16_384, 32 } }) |asked| {
            const found = tree.found(&finder, "x", asked[0], asked[1]).?;
            try std.testing.expectEqualStrings("/mine/right/x.png", found);
        }
    }
}

test "icons: the size asked for, else the nearest, in the order of the theme" {
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    try tree.write("mine/index.theme", mine);
    for ([_][]const u8{ "16x16/apps", "32x32/apps", "scalable/apps", "unlisted" }) |where| {
        var name: Path = undefined;
        try tree.write(join(&name, &.{ "mine/", where, "/editor.png" }).?, "png");
    }
    try tree.write("mine/48x48/apps/viewer.png", "png");
    var finder = try test_finder(&tree, 64);
    defer finder.deinit(std.testing.allocator);
    const expect_found = std.testing.expectEqualStrings;
    try expect_found("/mine/16x16/apps/editor.png", tree.found(&finder, "editor", 16, 1).?);
    try expect_found("/mine/32x32/apps/editor.png", tree.found(&finder, "editor", 32, 1).?);
    // As near to 16 as to 32: the first one listed.
    try expect_found("/mine/16x16/apps/editor.png", tree.found(&finder, "editor", 24, 1).?);
    try expect_found("/mine/32x32/apps/editor.png", tree.found(&finder, "editor", 30, 1).?);
    try expect_found("/mine/scalable/apps/editor.png", tree.found(&finder, "editor", 100, 1).?);
    try expect_found("/mine/scalable/apps/editor.png", tree.found(&finder, "editor", 512, 1).?);
    // Its threshold of two takes 46 to 50 as its own, and the rest is near.
    try expect_found("/mine/48x48/apps/viewer.png", tree.found(&finder, "viewer", 46, 1).?);
    try expect_found("/mine/48x48/apps/viewer.png", tree.found(&finder, "viewer", 16, 1).?);
    try std.testing.expectEqual(null, tree.found(&finder, "nothing", 16, 1));
    // No size is the smallest one, and one that no icon has is the largest.
    const all = std.math.maxInt(u32);
    try expect_found("/mine/16x16/apps/editor.png", tree.found(&finder, "editor", 0, 0).?);
    try expect_found("/mine/scalable/apps/editor.png", tree.found(&finder, "editor", all, 1).?);
    try std.testing.expect(tree.found(&finder, "editor", all, all) != null);
}

test "icons: twice as many pixels take their own directory, or the one with as many" {
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    try tree.write("mine/index.theme", mine);
    try tree.write("mine/16x16@2/apps/sharp.png", "png");
    try tree.write("mine/16x16/apps/sharp.png", "png");
    try tree.write("mine/32x32/apps/plain.png", "png");
    try tree.write("mine/16x16/apps/plain.png", "png");
    var finder = try test_finder(&tree, 64);
    defer finder.deinit(std.testing.allocator);
    const expect_found = std.testing.expectEqualStrings;
    try expect_found("/mine/16x16@2/apps/sharp.png", tree.found(&finder, "sharp", 16, 2).?);
    try expect_found("/mine/16x16/apps/sharp.png", tree.found(&finder, "sharp", 16, 1).?);
    // 32 pixels on the screen either way.
    try expect_found("/mine/32x32/apps/plain.png", tree.found(&finder, "plain", 16, 2).?);
}

test "icons: a drawing counts as an image, after a png of the same place" {
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    try tree.write("mine/index.theme", mine);
    try tree.write("mine/16x16/apps/both.png", "png");
    try tree.write("mine/16x16/apps/both.svg", "svg");
    try tree.write("mine/scalable/apps/drawn.svg", "svg");
    try tree.write("loose.svg", "svg");
    var finder = try test_finder(&tree, 64);
    defer finder.deinit(std.testing.allocator);
    const expect_found = std.testing.expectEqualStrings;
    try expect_found("/mine/16x16/apps/both.png", tree.found(&finder, "both", 16, 1).?);
    try expect_found("/mine/scalable/apps/drawn.svg", tree.found(&finder, "drawn", 16, 1).?);
    try expect_found("/loose.svg", tree.found(&finder, "loose", 16, 1).?);
    var path: Path = undefined;
    try std.testing.expectEqual(null, finder.find_png("drawn", 16, 1, &path));
    try std.testing.expect(finder.find_png("both", 16, 1, &path) != null);
}

test "icons: then the theme it inherits, then hicolor, then a file beside the themes" {
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    try tree.write("mine/index.theme", mine);
    try tree.write("parent/index.theme", parent_theme);
    try tree.write("hicolor/index.theme", parent_theme);
    try tree.write("mine/16x16/apps/both.png", "png");
    try tree.write("parent/24x24/apps/both.png", "png");
    try tree.write("parent/24x24/apps/inherited.png", "png");
    try tree.write("hicolor/24x24/apps/everywhere.png", "png");
    try tree.write("loose.png", "png");
    var finder = try test_finder(&tree, 64);
    defer finder.deinit(std.testing.allocator);
    const expect_found = std.testing.expectEqualStrings;
    // The theme asked for wins, even at another size.
    try expect_found("/mine/16x16/apps/both.png", tree.found(&finder, "both", 24, 1).?);
    try expect_found("/parent/24x24/apps/inherited.png", tree.found(&finder, "inherited", 16, 1).?);
    const everywhere = tree.found(&finder, "everywhere", 16, 1).?;
    try expect_found("/hicolor/24x24/apps/everywhere.png", everywhere);
    try expect_found("/loose.png", tree.found(&finder, "loose", 16, 1).?);
    try std.testing.expectEqual(null, tree.found(&finder, "../mine/index", 16, 1));
}

test "icons: a theme larger than the limits says so, and a missing one is no error" {
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    try tree.write("mine/index.theme", mine);
    try std.testing.expectError(error.ThemeTooLarge, test_finder(&tree, 4));
    var finder = try IconFinder.init(std.testing.allocator, .{
        .theme = "absent",
        .bases = &.{tree.base()},
    });
    defer finder.deinit(std.testing.allocator);
    try std.testing.expectEqual(0, finder.directory_count);
}

test "icons: a theme that lists folders without a section is read as fast as a good one" {
    const allocator = std.testing.allocator;
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    // Half of it is the list, and the other half are lines that may be the start of a section.
    var file: std.Io.Writer.Allocating = .init(allocator);
    defer file.deinit();
    const writer = &file.writer;
    try writer.writeAll("[Icon Theme]\nDirectories=right");
    const size = 128 << 10;
    var count: u32 = 0;
    while (writer.end < size / 2) : (count += 1) try writer.print(",{d}", .{count});
    try writer.writeByte('\n');
    while (writer.end < size) try writer.writeAll("[\n");
    try writer.writeAll("[right]\nSize=16\n");
    try tree.write("mine/index.theme", file.written());
    try tree.write("mine/right/x.png", "png");
    const start_ns = now_ns();
    var finder = try test_finder(&tree, 64);
    defer finder.deinit(allocator);
    const taken_ms = (now_ns() - start_ns) / std.time.ns_per_ms;
    try std.testing.expectEqualStrings("/mine/right/x.png", tree.found(&finder, "x", 16, 1).?);
    // It was many seconds, and is some milliseconds. This has room for a busy computer.
    try std.testing.expect(taken_ms < 2_000);
}

test "icons: a file is read whole, or said to be too large" {
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    try tree.write("file", "twelve bytes");
    var path: Path = undefined;
    const whole = join(&path, &.{ tree.base(), "/file" }).?;
    var buffer: [12]u8 = undefined;
    try std.testing.expectEqualStrings("twelve bytes", try read_file(whole, &buffer));
    try std.testing.expectError(error.TooLarge, read_file(whole, buffer[0..11]));
}

test "icons: one that is missing is looked for once, until a folder of a theme changes" {
    var tree: Tree = try .init();
    defer tree.directory.cleanup();
    try tree.write("mine/index.theme", mine);
    try tree.write("mine/16x16/apps/other.png", "png");
    var finder = try test_finder(&tree, 64);
    defer finder.deinit(std.testing.allocator);
    try std.testing.expectEqual(null, tree.found(&finder, "late", 16, 1));
    // Whoever puts it there without touching the folder of the theme is not seen.
    try tree.write("mine/16x16/apps/late.png", "png");
    try std.testing.expectEqual(null, tree.found(&finder, "late", 16, 1));
    // Another size is another question.
    try std.testing.expect(tree.found(&finder, "late", 17, 1) != null);
    try tree.write("mine/icon-theme.cache", "");
    const found = tree.found(&finder, "late", 16, 1).?;
    try std.testing.expectEqualStrings("/mine/16x16/apps/late.png", found);
    // The same for a loose one.
    try std.testing.expectEqual(null, tree.found(&finder, "loose", 16, 1));
    try tree.write("loose.png", "png");
    try std.testing.expectEqualStrings("/loose.png", tree.found(&finder, "loose", 16, 1).?);
}

test "icons: the sections of an index are found by their names, and of two the first" {
    const allocator = std.testing.allocator;
    var sections = try find_sections(allocator, "x=0\n[a]\nx=1\n[b]\n[ c ]\nx=3\n[a]\nx=4");
    defer sections.deinit(allocator);
    try std.testing.expectEqual(3, sections.count());
    try std.testing.expectEqualStrings("x=1\n", sections.get("a").?);
    try std.testing.expectEqualStrings("", sections.get("b").?);
    try std.testing.expectEqualStrings("x=3\n", sections.get(" c ").?);
}
