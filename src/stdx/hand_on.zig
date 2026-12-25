//! What is said once and goes through several layers, each with a type of its own.

const std = @import("std");
const assert = @import("assert.zig").assert;

/// The same options in the type of the next layer. Each field of `given` goes to the one with its
/// name. `own` has those that this layer says by itself, and `left` names those of `given` that
/// go no further. One that is in only one of the two sides and that nobody named does not compile,
/// so a new option cannot be left behind.
pub fn hand_on(
    comptime To: type,
    given: anytype,
    own: anytype,
    comptime left: []const []const u8,
) To {
    const Given = @TypeOf(given);
    const Own = @TypeOf(own);
    comptime if (forgotten(To, Given, Own, left)) |name| {
        @compileError("the option `" ++ name ++ "` is lost from " ++ @typeName(Given) ++ " to " ++
            @typeName(To));
    };
    var result: To = undefined;
    inline for (comptime std.meta.fieldNames(To)) |name| {
        @field(result, name) = if (@hasField(Own, name)) @field(own, name) else @field(given, name);
    }
    return result;
}

/// The first option that would be lost, or that is named in vain.
fn forgotten(
    comptime To: type,
    comptime Given: type,
    comptime Own: type,
    comptime left: []const []const u8,
) ?[]const u8 {
    @setEvalBranchQuota(20_000);
    for (std.meta.fieldNames(To)) |name| {
        if (!@hasField(Own, name) and !@hasField(Given, name)) return name;
    }
    for (std.meta.fieldNames(Own)) |name| if (!@hasField(To, name)) return name;
    for (left) |name| if (!@hasField(Given, name)) return name;
    for (std.meta.fieldNames(Given)) |name| {
        const is_left = for (left) |other| {
            if (std.mem.eql(u8, name, other)) break true;
        } else false;
        // One that has its place there is not left, unless this layer says another.
        if (is_left and @hasField(To, name) and !@hasField(Own, name)) return name;
        if (!is_left and !@hasField(To, name)) return name;
    }
    return null;
}

test "hand on: each option arrives, and those of this layer win" {
    const Given = struct { title: [:0]const u8, side: u32 = 7, color: ?u8 = 1, is_new: bool };
    const To = struct { title: [*:0]const u8, side: u32 = 0, color: u8 = 0, app: u8 };
    const given: Given = .{ .title = "one", .is_new = true };
    const result = hand_on(To, given, .{ .color = given.color orelse 3, .app = 4 }, &.{"is_new"});
    try std.testing.expectEqualStrings("one", std.mem.span(result.title));
    try std.testing.expectEqual(7, result.side);
    try std.testing.expectEqual(1, result.color);
    try std.testing.expectEqual(4, result.app);
}

test "hand on: an option that only one side has is noticed" {
    const Old = struct { side: u32 = 0 };
    const New = struct { side: u32 = 0, color: u8 = 0 };
    const None = struct {};
    const Color = struct { color: u8 };
    comptime {
        assert(forgotten(New, New, None, &.{}) == null);
        // Also when it has a value by itself, which is how one got lost.
        assert(std.mem.eql(u8, forgotten(New, Old, None, &.{}).?, "color"));
        assert(std.mem.eql(u8, forgotten(Old, New, None, &.{}).?, "color"));
        assert(forgotten(New, Old, Color, &.{}) == null);
        assert(forgotten(Old, New, None, &.{"color"}) == null);
        // Named without a reason.
        assert(std.mem.eql(u8, forgotten(New, New, None, &.{"color"}).?, "color"));
        assert(std.mem.eql(u8, forgotten(Old, Old, None, &.{"color"}).?, "color"));
        assert(std.mem.eql(u8, forgotten(Old, Old, Color, &.{}).?, "color"));
    }
}
