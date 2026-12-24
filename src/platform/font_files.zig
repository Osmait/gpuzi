//! What is asked for when a font is looked for and what is found, the same in every system.

const std = @import("std");

pub const Family = struct {
    /// As Fontconfig knows it, such as "Inter" or "sans".
    name: [:0]const u8,
    /// From 100, thin, to 900, black. 400 is the usual one.
    weight: u16 = 400,
    is_italic: bool = false,
    /// The families that go after it, before the ones that the system would choose.
    fallbacks: []const [:0]const u8 = &.{},
};

/// The names of the families of a system, each one once and in the order of the letters.
pub const Names = struct {
    all: std.ArrayList([:0]const u8) = .empty,

    pub const Error = error{ OutOfMemory, FontsUnavailable };

    /// A name with a dot in front is for the system itself, which gives no font for it.
    pub fn add(names: *Names, arena: std.mem.Allocator, name: []const u8) Error!void {
        if (name.len == 0 or name[0] == '.') return;
        try names.all.append(arena, try arena.dupeSentinel(u8, name, 0));
    }

    pub fn sorted(names: *Names) []const [:0]const u8 {
        std.mem.sort([:0]const u8, names.all.items, {}, is_before);
        var count: usize = 0;
        for (names.all.items) |name| {
            if (count > 0 and std.mem.eql(u8, names.all.items[count - 1], name)) continue;
            names.all.items[count] = name;
            count += 1;
        }
        return names.all.items[0..count];
    }

    fn is_before(_: void, one: [:0]const u8, other: [:0]const u8) bool {
        return switch (std.ascii.orderIgnoreCase(one, other)) {
            .lt => true,
            .gt => false,
            // Two that only differ in that also have one order.
            .eq => std.mem.lessThan(u8, one, other),
        };
    }
};

test "font files: the names of the families come once and in order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var names: Names = .{};
    const found = [_][]const u8{ "b", "Sans A", "", ".Hidden", "Zeta", "Sans A", "SANS A" };
    for (found) |name| try names.add(arena.allocator(), name);
    const sorted = names.sorted();
    for ([_][]const u8{ "b", "SANS A", "Sans A", "Zeta" }, sorted) |expected, name| {
        try std.testing.expectEqualStrings(expected, name);
    }
}

/// One font of one list.
pub const Candidate = struct { family: u32, position: u32 };

/// The file stays in memory until `FontFinder.deinit`.
pub const FoundFile = struct { bytes: []const u8, index: u32 };

/// The bytes of a file, as the system lends them.
pub const Map = []align(std.heap.page_size_min) const u8;

/// The part of the file that nobody reads takes no memory. An update of the system writes a new
/// file with the same name, and this one stays as it was.
pub fn map_file(path: [*:0]const u8) ?Map {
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
