//! Which keys Windows does something with after the app heard them. Nothing of Windows is needed to
//! know it, so it is tested anywhere.

const std = @import("std");

pub const Way = enum { down, up };

const alt = 0x12;
const f10 = 0x79;

/// For what Windows calls a key of the system, by its number there. Alt and F4 close the window,
/// and Alt and space open its menu. F10, and Alt alone, would open the bar of menus. Here there is
/// none, and the keyboard would be lost until Escape.
pub fn is_of_system(way: Way, virtual: usize) bool {
    return switch (way) {
        .down => virtual != f10,
        .up => virtual != alt and virtual != f10,
    };
}

test "system keys: F10 and Alt alone are of the app, and Alt with others of the system too" {
    const f4 = 0x73;
    for (std.enums.values(Way)) |way| {
        try std.testing.expect(!is_of_system(way, f10));
        try std.testing.expect(is_of_system(way, f4));
    }
    try std.testing.expect(!is_of_system(.up, alt));
}
