//! Which place in the code asked for something. It is only a number, which means nothing in another
//! run of the program: whoever wants to show it looks for its line.

const std = @import("std");

pub const Origin = enum(u64) {
    unknown = 0,
    _,

    /// Of who called the function that asks. That one has to be `noinline`, or in a fast build it
    /// is a part of its caller and this is who called that one.
    pub inline fn of_caller() Origin {
        return @fromBackingInt(@as(u64, @returnAddress()));
    }
};

/// It writes something, as whoever wants an origin does. Two calls that did nothing else would be
/// the same one for the compiler.
noinline fn ask(count: *u32) Origin {
    count.* += 1;
    return .of_caller();
}

test "origin: two calls come from two places" {
    var count: u32 = 0;
    const first = ask(&count);
    const second = ask(&count);
    try std.testing.expect(first != .unknown and second != .unknown);
    try std.testing.expect(first != second);
    try std.testing.expectEqual(2, count);
}
