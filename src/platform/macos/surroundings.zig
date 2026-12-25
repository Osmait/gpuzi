//! The screens of a Mac and the layout of its keyboard, which the system tells as notices of its
//! own (ADR 0110).

const std = @import("std");
const stdx = @import("stdx");
const Surroundings = @import("../surroundings.zig").Surroundings;
const post_wake = @import("window.zig").post_wake;
const shared_application = @import("window.zig").shared_application;
const objc = stdx.objc;
const send = objc.send;
const Id = objc.Id;

pub const MacSurroundings = struct {
    around: Surroundings = .{},
    listener: Id = null,

    /// In place: the system keeps a pointer to it.
    pub fn listen(mac: *MacSurroundings) void {
        const class = objc.define("GpuziSurroundings", "NSObject", &.{
            .{ .name = "screensChanged:", .types = "v@:@", .function = @ptrCast(&on_screens) },
            .{ .name = "layoutChanged:", .types = "v@:@", .function = @ptrCast(&on_layout) },
        });
        mac.listener = send(Id, send(Id, class, "alloc", .{}), "init", .{});
        objc.set_owner(mac.listener, mac);
        const center = send(Id, objc.class("NSNotificationCenter"), "defaultCenter", .{});
        inline for (.{
            .{ "screensChanged:", "NSApplicationDidChangeScreenParametersNotification" },
            .{ "layoutChanged:", "NSTextInputContextKeyboardSelectionDidChangeNotification" },
        }) |each| send(void, center, "addObserver:selector:name:object:", .{
            mac.listener, objc.selector(each[0]), objc.string(each[1]), @as(Id, null),
        });
        mac.read_screens();
    }

    pub fn deinit(mac: *MacSurroundings) void {
        const listener = mac.listener orelse return;
        const center = send(Id, objc.class("NSNotificationCenter"), "defaultCenter", .{});
        send(void, center, "removeObserver:", .{listener});
        objc.set_owner(listener, null);
        objc.release(listener);
        mac.* = undefined;
    }

    fn read_screens(mac: *MacSurroundings) void {
        const screens = send(Id, objc.class("NSScreen"), "screens", .{});
        const count = send(usize, screens, "count", .{});
        // The first one has the bar of menus, and the others are placed from its lower corner.
        const first = send(Id, screens, "firstObject", .{});
        const height = send(objc.Rect, first, "frame", .{}).size.height;
        for (0..stdx.displays_max) |index| {
            const display = if (index < count)
                read_screen(send(Id, screens, "objectAtIndex:", .{index}), height)
            else
                null;
            mac.around.set_display(index, display);
        }
    }

    fn read_screen(screen: Id, first_height: f64) stdx.Display {
        const frame = send(objc.Rect, screen, "frame", .{});
        const rate = send(isize, screen, "maximumFramesPerSecond", .{});
        return .{
            .name = .of(objc.bytes_of(send(Id, screen, "localizedName", .{}))),
            .place = .{
                @intFromFloat(frame.origin.x),
                @intFromFloat(first_height - frame.origin.y - frame.size.height),
            },
            .size = .{
                .width = @intFromFloat(frame.size.width),
                .height = @intFromFloat(frame.size.height),
            },
            .scale = @floatCast(send(f64, screen, "backingScaleFactor", .{})),
            .rate_millihertz = @intCast(@max(0, rate) * 1000),
        };
    }

    /// Only who writes has a layout, so it is also read when a window gets the focus.
    pub fn read_layout(mac: *MacSurroundings) void {
        const class = objc.class("NSTextInputContext");
        const writing = send(Id, class, "currentInputContext", .{}) orelse return;
        const source = send(Id, writing, "selectedKeyboardInputSource", .{}) orelse return;
        const name = send(Id, class, "localizedNameForInputSource:", .{source}) orelse return;
        mac.around.set_layout(objc.bytes_of(name));
    }

    /// Without the bar of menus and the Dock. Null when there is no such screen.
    pub fn free_area(index: stdx.DisplayIndex) ?objc.Rect {
        const screens = send(Id, objc.class("NSScreen"), "screens", .{});
        if (index >= send(usize, screens, "count", .{})) return null;
        const which: usize = index;
        const screen = send(Id, screens, "objectAtIndex:", .{which});
        return send(objc.Rect, screen, "visibleFrame", .{});
    }

    /// The number of the screen that the window is in, as `displays` counts them.
    pub fn index_of(window: Id) ?stdx.DisplayIndex {
        const screen = send(Id, window, "screen", .{}) orelse return null;
        const screens = send(Id, objc.class("NSScreen"), "screens", .{});
        const index = send(usize, screens, "indexOfObject:", .{screen});
        return if (index < stdx.displays_max) @intCast(index) else null;
    }
};

fn on_screens(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const mac = objc.owner_of(MacSurroundings, listener) orelse return;
    mac.read_screens();
    post_wake(shared_application());
}

fn on_layout(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const mac = objc.owner_of(MacSurroundings, listener) orelse return;
    mac.read_layout();
    post_wake(shared_application());
}
