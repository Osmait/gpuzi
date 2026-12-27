//! The fonts of Windows, asked to DirectWrite: which families there are, which one has a letter,
//! and in which file it is. Everything else of a font is done by the libraries of ADR 0015.

const std = @import("std");
const files = @import("../font_files.zig");
const lists = @import("../font_lists.zig");
const win32 = @import("win32.zig");
const Candidate = files.Candidate;
const Family = files.Family;
const font_instances = @import("../font_instances.zig");
const FontLists = lists.FontLists;
const FoundFile = files.FoundFile;
const Names = files.Names;

const list_length_max = 256;
const name_size_max = lists.name_size_max;
const name_units_max = name_size_max / 3;
const path_units_max = 1_024;

const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
const guid_factory: Guid = .{
    .a = 0xb859ee5a,
    .b = 0xd838,
    .c = 0x4b5b,
    .d = .{ 0xa2, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48 },
};
const guid_local_loader: Guid = .{
    .a = 0xb2d9f3ec,
    .b = 0xc9fe,
    .c = 0x4a11,
    .d = .{ 0xa2, 0xec, 0xd8, 0x62, 0x08, 0xf7, 0xc0, 0xa2 },
};

extern "dwrite" fn DWriteCreateFactory(i32, *const Guid, *?*Object) callconv(.winapi) i32;

/// An object of the system, whose functions are in a table and have a place and no name.
const Object = opaque {
    fn function(object: *Object, place: usize) *const anyopaque {
        const table: *const [*]const *const anyopaque = @ptrCast(@alignCast(object));
        return table.*[place];
    }

    fn call(object: *Object, comptime Function: type, place: usize) *const Function {
        return @ptrCast(@alignCast(object.function(place)));
    }

    fn release(object: *Object) void {
        const Release = fn (*Object) callconv(.winapi) u32;
        _ = object.call(Release, 2)(object);
    }

    /// Those that give another one. Null when they fail.
    fn give(object: *Object, place: usize) ?*Object {
        const Give = fn (*Object, *?*Object) callconv(.winapi) i32;
        var given: ?*Object = null;
        if (object.call(Give, place)(object, &given) < 0) return null;
        return given;
    }

    fn give_at(object: *Object, place: usize, index: u32) ?*Object {
        const Give = fn (*Object, u32, *?*Object) callconv(.winapi) i32;
        var given: ?*Object = null;
        if (object.call(Give, place)(object, index, &given) < 0) return null;
        return given;
    }

    fn number(object: *Object, place: usize) u32 {
        const Number = fn (*Object) callconv(.winapi) u32;
        return object.call(Number, place)(object);
    }
};

const Collection = struct {
    object: *Object,

    fn open() ?Collection {
        const shared = 0;
        var made: ?*Object = null;
        if (DWriteCreateFactory(shared, &guid_factory, &made) < 0) return null;
        const factory = made orelse return null;
        defer factory.release();
        const Get = fn (*Object, *?*Object, i32) callconv(.winapi) i32;
        var collection: ?*Object = null;
        if (factory.call(Get, 3)(factory, &collection, 0) < 0) return null;
        return .{ .object = collection orelse return null };
    }

    pub fn fill(collection: Collection, list: *List, family_asked: Family) error{}!void {
        append_named(list, collection, family_asked, family_asked.name);
        for (family_asked.fallbacks) |name| append_named(list, collection, family_asked, name);
        for (usual_fallbacks) |name| append_named(list, collection, family_asked, name);
        for (0..collection.count()) |index| {
            append_font(list, collection, family_asked, @intCast(index));
        }
    }

    pub fn used_by(_: Collection, font: *const *Object, room: *[name_size_max]u8) ?[]const u8 {
        const owner = font.*.give(3) orelse return null;
        defer owner.release();
        return name_of(owner, room);
    }

    fn count(collection: Collection) u32 {
        return collection.object.number(3);
    }

    fn family(collection: Collection, index: u32) ?*Object {
        return collection.object.give_at(4, index);
    }

    fn find(collection: Collection, name: []const u8) ?u32 {
        const Find = fn (*Object, win32.Text, *u32, *i32) callconv(.winapi) i32;
        var room: [name_units_max]u16 = undefined;
        var index: u32 = 0;
        var is_there: i32 = 0;
        const object = collection.object;
        const answer = object.call(Find, 5)(object, win32.wide(name, &room), &index, &is_there);
        return if (answer < 0 or is_there == 0) null else index;
    }
};

pub fn list_families(arena: std.mem.Allocator) Names.Error![]const [:0]const u8 {
    const collection = Collection.open() orelse return error.FontsUnavailable;
    defer collection.object.release();
    var names: Names = .{};
    for (0..collection.count()) |index| {
        const family = collection.family(@intCast(index)) orelse continue;
        defer family.release();
        var room: [name_size_max]u8 = undefined;
        try names.add(arena, name_of(family, &room) orelse continue);
    }
    return names.sorted();
}

/// In English when it has it, which is how everybody writes it in an app.
fn name_of(family: *Object, room: *[name_size_max]u8) ?[]const u8 {
    const texts = family.give(6) orelse return null;
    defer texts.release();
    const Find = fn (*Object, win32.Text, *u32, *i32) callconv(.winapi) i32;
    const english = std.unicode.utf8ToUtf16LeStringLiteral("en-us");
    var index: u32 = 0;
    var is_there: i32 = 0;
    if (texts.call(Find, 4)(texts, english, &index, &is_there) < 0 or is_there == 0) index = 0;
    const Get = fn (*Object, u32, [*]u16, u32) callconv(.winapi) i32;
    var units: [name_units_max]u16 = undefined;
    if (texts.call(Get, 8)(texts, index, &units, units.len) < 0) return null;
    const text = std.mem.sliceTo(&units, 0);
    return room[0 .. std.unicode.utf16LeToUtf8(room, text) catch return null];
}

const Lists = FontLists(*Object, let_go);
const List = Lists.List;

fn let_go(font: **Object) void {
    font.*.release();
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
        const collection = Collection.open() orelse return error.FontsUnavailable;
        defer collection.object.release();
        try finder.inner.fill(families, collection);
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
        for (rest.fonts, rest.first..) |font, position| {
            const Has = fn (*Object, u32, *i32) callconv(.winapi) i32;
            var has: i32 = 0;
            if (font.call(Has, 12)(font, code, &has) < 0 or has == 0) continue;
            return .{ .family = family, .position = @intCast(position) };
        }
        return null;
    }

    /// Null when the file is gone or cannot be read. Then the next candidate may do. Asking twice
    /// for the same one opens it twice, so whoever asks keeps what it got.
    pub fn open(finder: *FontFinder, candidate: Candidate) ?FoundFile {
        if (!finder.inner.has_room()) return null;
        const font = finder.inner.font_of(candidate).*;
        const face = font.give(13) orelse return null;
        defer face.release();
        var room: [path_units_max * 3]u8 = undefined;
        const path = path_of(face, &room) orelse return null;
        const map = files.map_file(path) orelse return null;
        finder.inner.keep(map);
        const index = face.number(5);
        // Of a file with all the weights, Windows says the same number for each of them.
        const instance = font_instances.nearest(map, index, @intCast(font.number(4)));
        return .{ .bytes = map, .index = (instance << 16) | index };
    }
};

/// Null for a font that is in no file of this computer, or in several.
fn path_of(face: *Object, room: *[path_units_max * 3]u8) ?[:0]const u8 {
    const Files = fn (*Object, *u32, ?*?*Object) callconv(.winapi) i32;
    var count: u32 = 0;
    if (face.call(Files, 4)(face, &count, null) < 0 or count != 1) return null;
    var given: ?*Object = null;
    if (face.call(Files, 4)(face, &count, &given) < 0) return null;
    const file = given orelse return null;
    defer file.release();
    const Key = fn (*Object, *?*const anyopaque, *u32) callconv(.winapi) i32;
    var key: ?*const anyopaque = null;
    var key_size: u32 = 0;
    if (file.call(Key, 3)(file, &key, &key_size) < 0) return null;
    const loader = file.give(4) orelse return null;
    defer loader.release();
    const Query = fn (*Object, *const Guid, *?*Object) callconv(.winapi) i32;
    var found: ?*Object = null;
    if (loader.call(Query, 0)(loader, &guid_local_loader, &found) < 0) return null;
    const local = found orelse return null;
    defer local.release();
    const Path = fn (*Object, ?*const anyopaque, u32, [*]u16, u32) callconv(.winapi) i32;
    var units: [path_units_max]u16 = undefined;
    if (local.call(Path, 5)(local, key, key_size, &units, units.len) < 0) return null;
    const size = std.unicode.utf16LeToUtf8(room, std.mem.sliceTo(&units, 0)) catch return null;
    if (size == room.len) return null;
    room[size] = 0;
    return room[0..size :0];
}

/// The names that every desktop with Fontconfig knows, and Windows does not. Those with one file
/// for each weight go before those with one for all of them.
fn names_on_windows(name: []const u8) []const []const u8 {
    const sans = &[_][]const u8{ "Segoe UI", "Segoe UI Variable Text", "Tahoma", "Arial" };
    const mono = &[_][]const u8{ "Consolas", "Cascadia Mono", "Courier New" };
    const pairs = [_]struct { []const u8, []const []const u8 }{
        .{ "sans", sans },                  .{ "sans-serif", sans },
        .{ "system-ui", sans },             .{ "serif", &.{ "Georgia", "Times New Roman" } },
        .{ "monospace", mono },             .{ "mono", mono },
        .{ "emoji", &.{"Segoe UI Emoji"} },
    };
    for (pairs) |pair| if (std.ascii.eqlIgnoreCase(name, pair[0])) return pair[1];
    return &.{};
}

/// Those that have the letters of the scripts that the others lack, before all the rest.
const usual_fallbacks = [_][]const u8{
    "Segoe UI",
    "Segoe UI Symbol",
    "Segoe UI Emoji",
    "Yu Gothic UI",
    "Microsoft YaHei UI",
    "Microsoft JhengHei UI",
    "Malgun Gothic",
    "Nirmala UI",
    "Leelawadee UI",
    "Ebrima",
    "Gadugi",
    "Cambria Math",
};

fn append_named(list: *List, collection: Collection, family: Family, name: []const u8) void {
    if (collection.find(name)) |index| return append_font(list, collection, family, index);
    for (names_on_windows(name)) |other| {
        const index = collection.find(other) orelse continue;
        return append_font(list, collection, family, index);
    }
}

fn append_font(list: *List, collection: Collection, family: Family, index: u32) void {
    if (list.is_full()) return;
    const found = collection.family(index) orelse return;
    defer found.release();
    const Match = fn (*Object, i32, i32, i32, *?*Object) callconv(.winapi) i32;
    const width_normal = 5;
    const italic = 2;
    var font: ?*Object = null;
    const slant: i32 = if (family.is_italic) italic else 0;
    if (found.call(Match, 7)(found, family.weight, width_normal, slant, &font) < 0) return;
    list.append(font orelse return);
}

test "font finder: Windows gives letters, and opens their files" {
    const families = [_]Family{
        .{ .name = "sans" },
        .{ .name = "monospace", .weight = 700 },
        .{ .name = "nobody has this one", .is_italic = true },
    };
    const options: FontFinder.Options = .{ .families = &families, .files_max = 3 };
    var finder: FontFinder = try .init(std.testing.allocator, options);
    defer finder.deinit(std.testing.allocator);
    for (0..families.len) |family| {
        const first = finder.find(@intCast(family), 'a', null) orelse return error.NoFont;
        const file = finder.open(first) orelse return error.NoFile;
        try std.testing.expect(file.bytes.len > 1_000);
        if (finder.find(@intCast(family), 'a', first)) |second| {
            try std.testing.expect(second.position > first.position);
        }
        // Nobody has a character that does not exist.
        try std.testing.expectEqual(null, finder.find(@intCast(family), 0x10ffff, null));
    }
    // There is no place for another file.
    try std.testing.expectEqual(null, finder.open(finder.find(0, 'a', null).?));
}

test "font finder: the families of Windows have names, and one takes the place of a missing one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const names = try list_families(arena.allocator());
    try std.testing.expect(names.len > 0);
    for (names) |name| try std.testing.expect(name.len > 0);
    const last = names[names.len - 1];
    const families = [_]Family{
        .{ .name = last },
        .{ .name = "nobody has this one", .fallbacks = &.{last} },
    };
    const options: FontFinder.Options = .{ .families = &families, .files_max = 1 };
    var finder: FontFinder = try .init(std.testing.allocator, options);
    defer finder.deinit(std.testing.allocator);
    for (finder.inner.lists) |*list| {
        var room: [name_size_max]u8 = undefined;
        const used = Collection.used_by(undefined, &list.fonts[0], &room);
        try std.testing.expectEqualStrings(last, used orelse "");
    }
}
