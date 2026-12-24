//! How D-Bus writes the types of what a message has: a letter for each one, and brackets around
//! those of a struct. `a{sv}` is a dictionary of names and anything.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const size_max = 255;
/// Of arrays, and also of structs.
pub const depth_max = 32;

pub fn is_basic(code: u8) bool {
    return std.mem.findScalar(u8, "ybnqiuxtdsogh", code) != null;
}

/// Where a value of the type that starts with this letter may begin.
pub fn alignment(code: u8) u32 {
    return switch (code) {
        'y', 'g', 'v' => 1,
        'n', 'q' => 2,
        'b', 'i', 'u', 's', 'o', 'a', 'h' => 4,
        'x', 't', 'd', '(', '{' => 8,
        else => unreachable,
    };
}

/// The letters of the first whole type, or null when it is not one.
pub fn first(signature: []const u8) ?[]const u8 {
    return if (signature.len > 0 and signature[0] == '{') null else next(signature);
}

/// As `first`, where an entry of a dictionary may also be: inside of its array.
pub fn next(signature: []const u8) ?[]const u8 {
    const Open = struct { code: u8, arrays: u32, count: u32 = 0 };
    var open: [2 * depth_max]Open = undefined;
    var depth: u32 = 0;
    // The arrays around, and those that still wait for the type of what they have.
    var arrays: u32 = 0;
    var waiting: u32 = 0;
    for (signature, 1..) |code, end| {
        switch (code) {
            'a' => {
                waiting += 1;
                if (arrays + waiting > depth_max) return null;
                continue;
            },
            '(', '{' => {
                if (code == '{' and waiting == 0 and end > 1) return null;
                if (depth == depth_max) return null;
                open[depth] = .{ .code = code, .arrays = waiting };
                depth += 1;
                arrays += waiting;
                waiting = 0;
                continue;
            },
            ')', '}' => {
                if (depth == 0 or waiting > 0) return null;
                const closed = open[depth - 1];
                if (code == ')' and (closed.code != '(' or closed.count == 0)) return null;
                if (code == '}' and (closed.code != '{' or closed.count != 2)) return null;
                depth -= 1;
                arrays -= closed.arrays;
            },
            else => {
                if (!is_basic(code) and code != 'v') return null;
                // The names of a dictionary are never made of other things.
                const is_plain = is_basic(code) and waiting == 0;
                const is_name = depth > 0 and open[depth - 1].code == '{' and
                    open[depth - 1].count == 0;
                if (is_name and !is_plain) return null;
                waiting = 0;
            },
        }
        // A whole type ends here, and with it the arrays of it.
        waiting = 0;
        if (depth == 0) return signature[0..end];
        const outer = &open[depth - 1];
        if (outer.code == '{' and outer.count == 0 and !is_basic(code)) return null;
        outer.count += 1;
    }
    return null;
}

/// Whether it is any number of whole types, also none.
pub fn is_valid(signature: []const u8) bool {
    if (signature.len > size_max) return false;
    var rest = signature;
    while (rest.len > 0) rest = rest[(first(rest) orelse return false).len..];
    return true;
}

test "bus signature: whole types, and what looks like one" {
    const good = [_][]const u8{
        "",            "y",             "ybnqiuxtdsogv", "as", "a{sv}", "(so)", "a(so)", "aaay",
        "(a{s(uv)}i)", "a{oa{sa{sv}}}", "((y)(y))", "sha{sv}",
    };
    for (good) |signature| try std.testing.expect(is_valid(signature));
    const bad = [_][]const u8{
        "a",      "()", "(",  ")", "{sv}", "a{s}",  "a{svv}", "a{vs}", "a{(s)s}",
        "a{ass}", "(s", "s)", "z", "(a)",  "a{sa}", "(s}",    "a{s)",  "ar",
    };
    for (bad) |signature| try std.testing.expect(!is_valid(signature));
    try std.testing.expectEqualStrings("a{sv}", first("a{sv}as").?);
}

test "bus signature: as deep as it may be, and one more" {
    const arrays: [depth_max + 1]u8 = @splat('a');
    try std.testing.expect(is_valid(arrays[1..] ++ "y"));
    try std.testing.expect(!is_valid(arrays ++ "y"));
    const opened: [depth_max + 1]u8 = @splat('(');
    const closed: [depth_max + 1]u8 = @splat(')');
    try std.testing.expect(is_valid(opened[1..] ++ "y" ++ closed[1..]));
    try std.testing.expect(!is_valid(opened ++ "y" ++ closed));
    const long: [size_max + 1]u8 = @splat('y');
    try std.testing.expect(is_valid(long[1..]));
    try std.testing.expect(!is_valid(&long));
}
