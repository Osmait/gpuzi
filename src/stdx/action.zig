//! What a key or an item of a menu asks for: one value of an enum of the app, by its number. So the
//! layers below carry it without knowing the enum.

const std = @import("std");
const Stroke = @import("stroke.zig").Stroke;
const assert = @import("assert.zig").assert;

/// One value of one enum. An app has its own actions, and a text field has others.
pub const Action = struct {
    /// From the name of the enum.
    group: u64,
    value: u16,

    /// Of the keys that a person left without anything to do. No enum has this group, so `as` is
    /// always null.
    pub const nothing: Action = .{ .group = 0, .value = std.math.maxInt(u16) };

    pub fn of(action: anytype) Action {
        return .{ .group = group_of(@TypeOf(action)), .value = @intCast(@backingInt(action)) };
    }

    /// Null when it belongs to another enum.
    pub fn as(action: Action, comptime Actions: type) ?Actions {
        if (action.group != comptime group_of(Actions)) return null;
        return std.enums.fromInt(Actions, action.value);
    }
};

/// How many values an enum of actions may have. Whoever answers to some of them has one bit for
/// each.
pub const actions_max = 64;

pub fn group_of(comptime Actions: type) u64 {
    comptime check(Actions);
    return comptime hash_of_name(@typeName(Actions));
}

fn check(comptime Actions: type) void {
    // Whoever answers to all of them asks this once for each one.
    @setEvalBranchQuota(1_000 + 8 * actions_max * actions_max);
    const name = @typeName(Actions);
    const info = switch (@typeInfo(Actions)) {
        .@"enum" => |info| info,
        else => @compileError(name ++ " is not an enum, so it cannot be a list of actions"),
    };
    for (info.field_names) |field| {
        if (@backingInt(@field(Actions, field)) < actions_max) continue;
        @compileError(name ++ "." ++ field ++ " is number 64 or more, and actions go up to 63");
    }
}

pub const Shortcut = struct {
    stroke: Stroke,
    /// The key that goes after it, in a shortcut of two.
    then: ?Stroke = null,
    action: Action,
};

/// FNV-1a, whose results no update of the standard library can change.
pub fn hash_of_name(comptime text: []const u8) u64 {
    comptime assert(text.len > 0);
    @setEvalBranchQuota(1_000 + 20 * text.len);
    return comptime std.hash.Fnv1a_64.hash(text);
}
