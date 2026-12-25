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

/// An action with half of its group, for news that are one number with the rest of what they say.
/// Two enums of an app do not share it, unless somebody looks for the names that do.
pub const ActionMark = packed struct(u48) {
    value: u16,
    group: u32,

    pub fn of(action: Action) ActionMark {
        return .{ .value = action.value, .group = @truncate(action.group) };
    }

    /// Null when it belongs to another enum.
    pub fn as(mark: ActionMark, comptime Actions: type) ?Actions {
        if (mark.group != @as(u32, @truncate(comptime group_of(Actions)))) return null;
        return std.enums.fromInt(Actions, mark.value);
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

    /// What `write` needs at most.
    pub const text_max = 2 * Stroke.text_max + 1;

    /// Its keys as `Stroke.write` says them, with a space between the two of a shortcut that has
    /// them. Null when one of them has no name.
    pub fn write(shortcut: Shortcut, room: *[text_max]u8) ?[]const u8 {
        const first = shortcut.stroke.write(room[0..Stroke.text_max]) orelse return null;
        const then = shortcut.then orelse return first;
        room[first.len] = ' ';
        const start = first.len + 1;
        const second = then.write(room[start..][0..Stroke.text_max]) orelse return null;
        return room[0 .. start + second.len];
    }
};

/// FNV-1a, whose results no update of the standard library can change.
pub fn hash_of_name(comptime text: []const u8) u64 {
    comptime assert(text.len > 0);
    @setEvalBranchQuota(1_000 + 20 * text.len);
    return comptime std.hash.Fnv1a_64.hash(text);
}

test "shortcut: its name has both of its keys" {
    const action: Action = .nothing;
    var room: [Shortcut.text_max]u8 = undefined;
    const one: Shortcut = .{ .stroke = try .parse("f5"), .action = action };
    try std.testing.expectEqualStrings("f5", one.write(&room).?);
    const longest = "ctrl+shift+alt+super+page_down";
    const two: Shortcut = .{
        .stroke = try .parse(longest),
        .then = try .parse(longest),
        .action = action,
    };
    try std.testing.expectEqualStrings(longest ++ " " ++ longest, two.write(&room).?);
    // One of a keyboard with music.
    const nameless: Stroke = .{ .symbol = @fromBackingInt(0x1008ff14) };
    var other = one;
    other.then = nameless;
    try std.testing.expectEqual(null, other.write(&room));
    other = one;
    other.stroke = nameless;
    try std.testing.expectEqual(null, other.write(&room));
}
