//! Counts the calls to C and to the GPU that may fail, and chooses the one that does.

const std = @import("std");

/// An app that opens and closes needs a few hundred. Many more means that it never ends.
const calls_max = 20_000;

pub const Calls = struct {
    /// Counting from zero. Null to let them all work.
    fails_at: ?u32 = null,
    count: u32 = 0,
    failed: ?[]const u8 = null,
    /// Set by the test before closing. From then on an error has nobody to go to.
    closing: bool = false,
    failed_while_closing: bool = false,
    /// The last call that said first that the device or the surface is lost.
    lost: ?[]const u8 = null,
    lost_while_closing: bool = false,
    /// Set by the test once the app runs. Before that a loss is an error like any other.
    running: bool = false,
    lost_while_starting: bool = false,
    /// The first call that got an object that does not exist.
    misuse: ?[]const u8 = null,
};

pub var calls: Calls = .{};

pub fn fails(name: []const u8) bool {
    const call = calls.count;
    calls.count += 1;
    if (calls.count > calls_max) @panic("the app does not end");
    if (calls.fails_at != call) return false;
    calls.failed = name;
    calls.failed_while_closing = calls.closing;
    return true;
}

pub fn blame(name: []const u8) void {
    if (calls.misuse == null) calls.misuse = name;
}

test "calls: only the chosen one fails" {
    calls = .{ .fails_at = 1 };
    try std.testing.expect(!fails("first"));
    try std.testing.expect(fails("second"));
    try std.testing.expect(!fails("third"));
    try std.testing.expectEqualStrings("second", calls.failed.?);
}
