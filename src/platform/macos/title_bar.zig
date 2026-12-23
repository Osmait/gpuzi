//! What a title bar that the app draws asks of the system: to move the window, and to do with a
//! double press what the person chose for every window.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;
const assert = stdx.assert;

pub const DoublePress = enum { zoom, minimize, nothing };

/// A test puts its own, so the pointer of the person and what they chose are left alone.
pub const TitleBar = struct {
    /// Until the button goes up, from the event that pressed it.
    move: *const fn (window: Id, event: Id) void = &move_with_pointer,
    double_press: *const fn () DoublePress = &chosen_by_person,
};

fn move_with_pointer(window: Id, event: Id) void {
    assert(!builtin.is_test);
    send(void, window, "performWindowDragWithEvent:", .{event});
}

fn chosen_by_person() DoublePress {
    const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
    const name = objc.string("AppleActionOnDoubleClick");
    return double_press_of(objc.bytes_of(send(Id, defaults, "stringForKey:", .{name})));
}

/// From the settings of the desktop and the Dock. Nothing is there until they change it. To fill
/// the screen is newer, and no app can ask for it by its name: what they get is the closest one.
fn double_press_of(said: []const u8) DoublePress {
    if (std.mem.eql(u8, said, "Minimize")) return .minimize;
    if (std.mem.eql(u8, said, "None")) return .nothing;
    return .zoom;
}

test "mac title bar: what the person chose for a double press" {
    const Said = struct { []const u8, DoublePress };
    for ([_]Said{
        .{ "", .zoom },
        .{ "Maximize", .zoom },
        .{ "Fill", .zoom },
        .{ "Minimize", .minimize },
        .{ "None", .nothing },
    }) |case| try std.testing.expectEqual(case[1], double_press_of(case[0]));
}
