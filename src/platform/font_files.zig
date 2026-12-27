//! What is asked for when a font is looked for and what is found, the same in every system.

const std = @import("std");
const stdx = @import("stdx");
const system = @import("system.zig");

pub const Family = struct {
    /// As Fontconfig knows it, such as "Inter" or "sans".
    name: [:0]const u8,
    /// From 100, thin, to 900, black. 400 is the usual one.
    weight: u16 = 400,
    is_italic: bool = false,
    /// The families that go after it, before the ones that the system would choose.
    fallbacks: []const [:0]const u8 = &.{},
    /// The app has its own font of it, and only asks for what that one lacks.
    is_brought: bool = false,

    /// If another one is used, this one is not in the computer. Never for the names that stand for
    /// whatever the computer has.
    pub fn is_replaced_by(family: Family, used: []const u8) bool {
        if (family.is_brought) return false;
        const kinds = [_][]const u8{
            "sans", "sans-serif", "system-ui", "serif", "monospace", "mono", "emoji",
        };
        for (kinds) |kind| if (std.ascii.eqlIgnoreCase(family.name, kind)) return false;
        return !is_same_name(family.name, used);
    }
};

/// As Fontconfig compares them: neither the spaces nor the capital letters count.
pub fn is_same_name(one: []const u8, other: []const u8) bool {
    var left = std.mem.tokenizeScalar(u8, one, ' ');
    var right = std.mem.tokenizeScalar(u8, other, ' ');
    var first = left.next() orelse "";
    var second = right.next() orelse "";
    while (first.len > 0 and second.len > 0) {
        const count = @min(first.len, second.len);
        if (!std.ascii.eqlIgnoreCase(first[0..count], second[0..count])) return false;
        first = if (count == first.len) left.next() orelse "" else first[count..];
        second = if (count == second.len) right.next() orelse "" else second[count..];
    }
    return first.len == 0 and second.len == 0;
}

/// An app that asks for a font which the person does not have looks broken, and whoever wrote it
/// has the font. It is said once for each name, which an app asks for with several weights.
pub fn tell_replaced(families: []const Family, index: usize, used: []const u8) void {
    const name = families[index].name;
    for (families[0..index]) |before| if (is_same_name(before.name, name)) return;
    stdx.log.warn("there is no font \"{s}\": \"{s}\" is used", .{ name, used });
}

test "font files: a family is replaced when what is used has another name" {
    const family: Family = .{ .name = "JetBrains Mono" };
    try std.testing.expect(!family.is_replaced_by("JetBrains Mono"));
    try std.testing.expect(!family.is_replaced_by("jetbrainsmono"));
    try std.testing.expect(!family.is_replaced_by(" Jet Brains MONO "));
    for ([_][]const u8{ "", "JetBrains", "JetBrains Mono NL", "Inter" }) |other| {
        try std.testing.expect(family.is_replaced_by(other));
    }
    try std.testing.expect(!(Family{ .name = "Monospace" }).is_replaced_by("Inter"));
    // Nobody misses a font that came with the app.
    const own: Family = .{ .name = "JetBrains Mono", .is_brought = true };
    try std.testing.expect(!own.is_replaced_by("Inter"));
}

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
pub const map_file = system.map_file;
pub const unmap_file = system.unmap_file;
