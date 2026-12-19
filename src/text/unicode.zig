//! Looks a character up in the tables of Unicode.

const std = @import("std");
const stdx = @import("stdx");
const properties = @import("properties.zig");
const tables = @import("unicode_tables.zig");
const assert = stdx.assert;

const Properties = properties.Properties;

pub const version = tables.version;

const bottom_mask = (1 << properties.bottom_bits) - 1;
const middle_mask = (1 << properties.middle_bits) - 1;

pub fn lookup(code: u21) Properties {
    assert(code < properties.codes_count);
    const block = code >> properties.bottom_bits;
    const top: u32 = tables.top[block >> properties.middle_bits];
    const middle: u32 = tables.middle[top << properties.middle_bits | (block & middle_mask)];
    const record = tables.bottom[middle << properties.bottom_bits | (code & bottom_mask)];
    return @bitCast(tables.records[record]);
}

/// Two brackets are a pair when this gives the same for both. It is the one that closes, and
/// where Unicode has the same bracket twice, always the same one of them.
pub fn bracket_pair(code: u21, kind: properties.Bracket) u16 {
    const closing: u16 = switch (kind) {
        .none => unreachable,
        .close => @intCast(code),
        .open => closing_of(@intCast(code)),
    };
    // The only brackets that are canonically equivalent to others, and Unicode promises that
    // there will be no more (BD16 of UAX #9).
    return if (closing == 0x232a) 0x3009 else closing;
}

fn closing_of(opening: u16) u16 {
    const brackets = &tables.brackets;
    const place = std.sort.binarySearch([2]u16, brackets, opening, struct {
        fn order(wanted: u16, pair: [2]u16) std.math.Order {
            return std.math.order(wanted, pair[0]);
        }
    }.order);
    return brackets[place.?][1];
}

test "unicode: brackets come in pairs" {
    var count: u32 = 0;
    for (0..properties.codes_count) |number| {
        const code: u21 = @intCast(number);
        const kind = lookup(code).bracket;
        if (kind != .open) continue;
        count += 1;
        const closing = bracket_pair(code, .open);
        try std.testing.expectEqual(.close, lookup(closing).bracket);
        try std.testing.expectEqual(closing, bracket_pair(closing, .close));
    }
    try std.testing.expectEqual(tables.brackets.len, count);
    try std.testing.expectEqual(bracket_pair(0x3008, .open), bracket_pair(0x2329, .open));
}

test "unicode: the first and the last code have something to say" {
    try std.testing.expectEqual(.control, lookup(0).grapheme);
    try std.testing.expectEqual(.al, lookup(0x10ffff).line);
    try std.testing.expectEqual(.bn, lookup(0x10ffff).bidi);
}
