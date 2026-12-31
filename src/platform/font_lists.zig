//! What a finder of fonts keeps while the app runs, when the system gives its fonts one by one: a
//! list for each family that the app chose, and the files that were opened.

const std = @import("std");
const stdx = @import("stdx");
const files = @import("font_files.zig");
const Candidate = files.Candidate;
const assert = stdx.assert;

/// Room for the name of a family: 256 units of Windows, each one of three bytes at most.
pub const name_size_max = 768;

pub const Options = struct {
    families: []const files.Family,
    /// How many files may be open. The same as the fonts that the app may open.
    files_max: u32,
};

pub const Error = error{ OutOfMemory, FontsUnavailable, NoFonts };

/// A finder that already asked the system.
pub fn init_filled(
    comptime Finder: type,
    allocator: std.mem.Allocator,
    options: Options,
) Error!Finder {
    var finder: Finder = try .prepare(allocator, options);
    errdefer finder.deinit(allocator);
    try finder.fill(options.families);
    return finder;
}

/// A font of a family, those that go before it in its list, and nobody asked for yet.
pub fn FontLists(comptime Font: type, comptime let_go: fn (*Font) void) type {
    return struct {
        const Self = @This();

        lists: []List,
        /// Of the files that were opened, to close them at the end.
        maps: []files.Map,
        maps_count: u32 = 0,

        pub const List = struct {
            fonts: []Font,
            count: u32 = 0,
            /// How often all the fonts of the system were looked through for it, which takes long.
            searches: u32 = 0,

            pub fn is_full(list: *const List) bool {
                return list.count == list.fonts.len;
            }

            pub fn append(list: *List, font: Font) void {
                assert(!list.is_full());
                list.fonts[list.count] = font;
                list.count += 1;
            }
        };

        /// All of them empty, each one with room for so many fonts.
        pub fn init(
            allocator: std.mem.Allocator,
            family_count: usize,
            files_max: u32,
            fonts_max: u32,
        ) std.mem.Allocator.Error!Self {
            assert(family_count > 0);
            assert(files_max > 0);
            const maps = try stdx.reserve(allocator, files.Map, files_max);
            errdefer stdx.release(allocator, maps);
            const lists = try stdx.reserve(allocator, List, family_count);
            errdefer stdx.release(allocator, lists);
            var ready: u32 = 0;
            errdefer for (lists[0..ready]) |list| stdx.release(allocator, list.fonts);
            for (lists) |*list| {
                list.* = .{ .fonts = try stdx.reserve(allocator, Font, fonts_max) };
                ready += 1;
            }
            return .{ .lists = lists, .maps = maps };
        }

        /// All of them empty, one for each family that is asked for.
        pub fn prepare(
            allocator: std.mem.Allocator,
            options: Options,
            fonts_max: u32,
        ) std.mem.Allocator.Error!Self {
            return .init(allocator, options.families.len, options.files_max, fonts_max);
        }

        /// One for each family. `system` has `fill`, which puts the fonts of one, and `used_by`,
        /// the family of a font.
        pub fn fill(
            self: *Self,
            families: []const files.Family,
            system: anytype,
        ) error{ OutOfMemory, NoFonts }!void {
            for (families, self.lists, 0..) |family, *list, index| {
                assert(list.count == 0);
                try system.fill(list, family);
                if (list.count == 0) return error.NoFonts;
                var room: [name_size_max]u8 = undefined;
                const used = system.used_by(&list.fonts[0], &room) orelse continue;
                if (family.is_replaced_by(used)) files.tell_replaced(families, index, used);
            }
        }

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            for (self.maps[0..self.maps_count]) |map| files.unmap_file(map);
            for (self.lists) |list| {
                for (list.fonts[0..list.count]) |*font| let_go(font);
                stdx.release(allocator, list.fonts);
            }
            stdx.release(allocator, self.lists);
            stdx.release(allocator, self.maps);
            self.* = undefined;
        }

        pub const Rest = struct { fonts: []Font, first: u32 };

        /// Those of a family that come after `previous`, or all of them.
        pub fn after(self: *const Self, family: u32, previous: ?Candidate) Rest {
            assert(family < self.lists.len);
            if (previous) |candidate| assert(candidate.family == family);
            const list = &self.lists[family];
            const next = if (previous) |candidate| candidate.position + 1 else 0;
            const first = @min(next, list.count);
            return .{ .fonts = list.fonts[first..list.count], .first = first };
        }

        pub fn font_of(self: *const Self, candidate: Candidate) *Font {
            const list = &self.lists[candidate.family];
            assert(candidate.position < list.count);
            return &list.fonts[candidate.position];
        }

        pub fn has_room(self: *const Self) bool {
            return self.maps_count < self.maps.len;
        }

        /// It is closed with the rest.
        pub fn keep(self: *Self, map: files.Map) void {
            assert(self.has_room());
            self.maps[self.maps_count] = map;
            self.maps_count += 1;
        }
    };
}

const Counted = struct {
    gone: *u32,

    fn let_go(font: *Counted) void {
        font.gone.* += 1;
    }
};

test "font lists: what comes after a font is the rest of its family, and all is let go once" {
    const allocator = std.testing.allocator;
    var gone: u32 = 0;
    var lists: FontLists(Counted, Counted.let_go) = try .init(allocator, 2, 1, 3);
    for (0..3) |_| lists.lists[1].append(.{ .gone = &gone });
    try std.testing.expect(lists.lists[1].is_full());
    try std.testing.expectEqual(0, lists.after(0, null).fonts.len);
    for ([_]?u32{ null, 0, 1, 2 }, 0..) |position, first| {
        const previous: ?Candidate = if (position) |place|
            .{ .family = 1, .position = place }
        else
            null;
        const rest = lists.after(1, previous);
        try std.testing.expectEqual(first, rest.first);
        try std.testing.expectEqual(3 - first, rest.fonts.len);
    }
    const last = lists.font_of(.{ .family = 1, .position = 2 });
    try std.testing.expectEqual(&lists.lists[1].fonts[2], last);
    try std.testing.expect(lists.has_room());
    lists.deinit(allocator);
    try std.testing.expectEqual(3, gone);
}

fn init_and_end(allocator: std.mem.Allocator) !void {
    var gone: u32 = 0;
    var lists: FontLists(Counted, Counted.let_go) = try .init(allocator, 3, 2, 4);
    defer lists.deinit(allocator);
    lists.lists[0].append(.{ .gone = &gone });
}

test "font lists: memory that is not there leaves nothing behind" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, init_and_end, .{});
}
