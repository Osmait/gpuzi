//! Which keys do what. The app has an enum with its actions and a list of shortcuts for them, and
//! the compiler reads the list: a key or an action that does not exist stops the build (T17).

const std = @import("std");
const stdx = @import("stdx");
const Stroke = stdx.Stroke;

pub const Action = stdx.Action;
pub const Shortcut = stdx.Shortcut;
pub const actions_max = stdx.actions_max;
pub const group_of = stdx.group_of;

/// For example `shortcuts(Action, .{ .{ "ctrl+q", .quit }, .{ "escape", .close } })`. One of two
/// keys has a space between them: "ctrl+k ctrl+s". All the work is done while compiling.
pub fn shortcuts(comptime Actions: type, comptime list: anytype) []const Shortcut {
    return comptime read: {
        @setEvalBranchQuota(10_000 + 5_000 * list.len);
        var result: [list.len]Shortcut = undefined;
        for (&result, list, 0..) |*shortcut, item, index| {
            const text: []const u8 = item[0];
            const space = std.mem.indexOfScalar(u8, text, ' ');
            shortcut.* = .{
                .stroke = stroke_of(text[0 .. space orelse text.len]),
                .then = if (space) |at| stroke_of(text[at + 1 ..]) else null,
                .action = action_of(Actions, text, item[1]),
            };
            for (result[0..index]) |other| {
                if (!std.meta.eql(other.stroke, shortcut.stroke)) continue;
                if (!std.meta.eql(other.then, shortcut.then)) continue;
                @compileError("the shortcut \"" ++ text ++ "\" is there twice");
            }
        }
        const final = result;
        break :read &final;
    };
}

/// A key as a shortcut writes it, for scripts and tests. A wrong one does not compile.
pub fn stroke_of(comptime text: []const u8) Stroke {
    return comptime Stroke.parse(text) catch |failure| @compileError("\"" ++ text ++
        "\" is not a shortcut: " ++ switch (failure) {
        error.NoKey => "it has no key",
        error.UnknownKey => "there is no key called \"" ++ Stroke.key_name(text) ++ "\"",
        error.RepeatedModifier => "something is held twice",
    });
}

fn action_of(comptime Actions: type, comptime text: []const u8, comptime literal: anytype) Action {
    const name = @tagName(literal);
    // As a person leaves a key without what it does. The first one of two then waits for the next.
    if (literal == .nothing and !@hasField(Actions, name)) return .nothing;
    if (!@hasField(Actions, name)) @compileError("the shortcut \"" ++ text ++ "\" is for " ++
        @typeName(Actions) ++ "." ++ name ++ ", which does not exist");
    return .of(@field(Actions, name));
}

/// What a key asks for, or null.
pub fn find(list: []const Shortcut, stroke: Stroke) ?Action {
    for (list) |shortcut| {
        if (shortcut.then != null) continue;
        if (std.meta.eql(shortcut.stroke, stroke)) return shortcut.action;
    }
    return null;
}

const Sample = enum { open, close };
const Other = enum { open, close };

test "shortcuts: a key gives its action, and any other gives none" {
    const list = shortcuts(Sample, .{ .{ "ctrl+o", .open }, .{ "escape", .close } });
    const found = find(list, try .parse("ctrl+O")).?;
    try std.testing.expectEqual(.open, found.as(Sample).?);
    try std.testing.expectEqual(null, find(list, try .parse("o")));
    try std.testing.expectEqual(null, find(list, try .parse("ctrl+shift+o")));
}

test "shortcuts: one of two keys is not the one of its first key" {
    const list = shortcuts(Sample, .{ .{ "ctrl+k ctrl+o", .open }, .{ "ctrl+k", .close } });
    try std.testing.expectEqual(stroke_of("ctrl+o"), list[0].then.?);
    try std.testing.expectEqual(.close, find(list, stroke_of("ctrl+k")).?.as(Sample).?);
}

test "shortcuts: a key may be there to do nothing alone" {
    const list = shortcuts(Sample, .{ .{ "ctrl+b", .nothing }, .{ "ctrl+b o", .open } });
    try std.testing.expectEqual(Action.nothing, find(list, stroke_of("ctrl+b")).?);
}

test "shortcuts: the same name in another enum is another action" {
    try std.testing.expectEqual(null, Action.of(Sample.open).as(Other));
    try std.testing.expectEqual(.open, Action.of(Other.open).as(Other).?);
}
