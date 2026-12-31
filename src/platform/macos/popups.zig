//! The popups of a window of a Mac (ADR 0038): what floats, in windows of its own that may leave
//! the first one. Each one is a child of its window, so the system moves both together.
//!
//! They never get the keys. The app closes them when the window loses the focus or somebody presses
//! elsewhere, as it does on Linux.

const std = @import("std");
const stdx = @import("stdx");
const Box = @import("../popups.zig").Box;
const Id = objc.Id;
const Point = @import("../input.zig").Point;
const State = @import("../popups.zig").State;
const objc = stdx.objc;
const popups_max = @import("../popups.zig").popups_max;
const send = objc.send;
const assert = stdx.assert;

const style_borderless: usize = 0;
/// A press in it does not bring the app to the front.
const style_nonactivating: usize = 1 << 7;
const backing_buffered: usize = 2;
const no_animation: isize = 2;
const above: isize = 1;
/// Not in the overview of all the windows, nor in the way from one window to the next, and also
/// over one that fills the screen.
const behavior: usize = 1 << 3 | 1 << 6 | 1 << 8;

/// What a popup belongs to.
pub const Parent = struct {
    window: Id,
    view: Id,
    /// Pixels for each unit of the app.
    scale: f64,
    /// Makes the view of a popup, which hears for the window. Whoever asks releases it.
    make_view: *const fn (*anyopaque, objc.Rect) Id,
    context: *anyopaque,
};

pub const MacPopups = struct {
    slots: [popups_max]Slot = @splat(.{}),
    /// Another one is for a test that plays a system without windows left.
    make_window: *const fn (objc.Rect) Id = &create_window,

    pub const Slot = struct {
        window: Id = null,
        view: Id = null,
        layer: Id = null,
        box: Box = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
        /// The system gave no window for this box.
        is_refused: bool = false,

        fn open(slot: *Slot, popups: *const MacPopups, parent: Parent, box: Box) void {
            assert(slot.window == null);
            slot.box = box;
            const frame = frame_for(parent, box);
            slot.window = popups.make_window(frame);
            slot.is_refused = slot.window == null;
            if (slot.is_refused) return;
            const inside: objc.Rect = .{ .origin = .{ .x = 0, .y = 0 }, .size = frame.size };
            slot.view = parent.make_view(parent.context, inside);
            // A new one each time, because an old one would show for a moment what it had.
            slot.layer = create_layer(parent.scale);
            send(void, slot.view, "setLayer:", .{slot.layer});
            send(void, slot.view, "setWantsLayer:", .{objc.bool_of(true)});
            send(void, slot.window, "setContentView:", .{slot.view});
            slot.tell_input();
        }

        /// What only shows something, as a tooltip, leaves the mouse to what is behind it.
        fn tell_input(slot: *const Slot) void {
            const is_passed = objc.bool_of(!slot.box.takes_input);
            send(void, slot.window, "setIgnoresMouseEvents:", .{is_passed});
        }

        pub fn close(slot: *Slot, parent: Id) void {
            if (slot.window != null) {
                // The view stays for a moment in what the system has halfway.
                if (slot.view != null) objc.set_owner(slot.view, null);
                send(void, parent, "removeChildWindow:", .{slot.window});
                send(void, slot.window, "orderOut:", .{@as(Id, null)});
                send(void, slot.window, "close", .{});
            }
            objc.release(slot.layer);
            objc.release(slot.view);
            objc.release(slot.window);
            slot.* = .{};
        }

        /// Where it is on the screens now.
        fn frame_now(slot: *const Slot) objc.Rect {
            return send(objc.Rect, slot.window, "frame", .{});
        }
    };

    pub fn deinit(popups: *MacPopups, parent: Id) void {
        for (&popups.slots) |*slot| slot.close(parent);
    }

    /// Opens, moves and closes popups so that there is one in each box, in order.
    pub fn show(popups: *MacPopups, parent: Parent, boxes: []const Box) void {
        assert(boxes.len <= popups_max);
        for (popups.slots[boxes.len..]) |*slot| slot.close(parent.window);
        var is_new = false;
        for (popups.slots[0..boxes.len], boxes) |*slot, box| {
            if (slot.window != null) {
                if (!std.meta.eql(slot.box, box)) {
                    slot.box = box;
                    slot.tell_input();
                    place(slot, parent);
                }
            } else if (!slot.is_refused or !std.meta.eql(slot.box, box)) {
                slot.open(popups, parent, box);
                is_new = true;
            }
            // The last one that is added is in front, so those after a new one are added again.
            if (!is_new or slot.window == null) continue;
            send(void, parent.window, "removeChildWindow:", .{slot.window});
            send(void, parent.window, "addChildWindow:ordered:", .{ slot.window, above });
        }
    }

    /// The window moved, or it is another size, so the screen may end somewhere else.
    pub fn place_again(popups: *MacPopups, parent: Parent) void {
        for (&popups.slots) |*slot| if (slot.window != null) place(slot, parent);
    }

    pub fn state(popups: *const MacPopups, index: u32) State(*anyopaque) {
        const slot = &popups.slots[index];
        if (slot.window == null) return .none;
        return .{ .ready = @ptrCast(slot.layer.?) };
    }

    pub fn count(popups: *const MacPopups) u32 {
        var result: u32 = 0;
        for (&popups.slots) |*slot| result += @intFromBool(slot.window != null);
        return result;
    }

    /// The one in front at a point of the screens, of those that take the mouse.
    pub fn at(popups: *const MacPopups, point: objc.Point) ?u8 {
        var index: u8 = popups_max;
        while (index > 0) {
            index -= 1;
            const slot = &popups.slots[index];
            if (slot.window == null or !slot.box.takes_input) continue;
            if (holds(slot.frame_now(), point)) return index;
        }
        return null;
    }

    /// In the coordinates of the window, from the box that the frame gave it: it does not matter
    /// where the popup had to go to be on the screen.
    pub fn point_in(popups: *const MacPopups, index: u8, point: objc.Point) ?Point {
        const slot = &popups.slots[index];
        if (slot.window == null) return null;
        const frame = slot.frame_now();
        const corner = slot.box.corner();
        const x = point.x - frame.origin.x;
        const y = frame.origin.y + frame.size.height - point.y;
        return .{
            .x = @floatCast(@as(f64, @floatFromInt(corner[0])) + x),
            .y = @floatCast(@as(f64, @floatFromInt(corner[1])) + y),
        };
    }

    /// The opposite of `point_in`: where what is at this place of the window is seen on the
    /// screens. Null when there is no such popup.
    pub fn on_screen(popups: *const MacPopups, index: usize, box: objc.Rect) ?objc.Rect {
        if (index >= popups_max) return null;
        const slot = &popups.slots[index];
        if (slot.window == null) return null;
        const frame = slot.frame_now();
        const corner = slot.box.corner();
        const x = box.origin.x - @as(f64, @floatFromInt(corner[0]));
        const y = box.origin.y - @as(f64, @floatFromInt(corner[1]));
        return .{
            .origin = .{
                .x = frame.origin.x + x,
                .y = frame.origin.y + frame.size.height - y - box.size.height,
            },
            .size = box.size,
        };
    }

    /// The same for what is in one of them, when nobody knows in which. Null when it is in none: a
    /// tooltip over a field does not have it.
    pub fn seen_in_any(popups: *const MacPopups, wanted: objc.Rect) ?objc.Rect {
        var index: u8 = popups_max;
        while (index > 0) {
            index -= 1;
            const slot = &popups.slots[index];
            if (slot.window == null or !slot.box.takes_input) continue;
            const box = slot.box;
            const is_beside = wanted.origin.x < box.x or wanted.origin.x >= box.x + box.width;
            const is_over = wanted.origin.y < box.y or wanted.origin.y >= box.y + box.height;
            if (!is_beside and !is_over) return popups.on_screen(index, wanted);
        }
        return null;
    }

    /// Whether the system calls one of them by this number.
    pub fn has_number(popups: *const MacPopups, number: isize) bool {
        for (&popups.slots) |*slot| {
            if (slot.window == null) continue;
            if (send(isize, slot.window, "windowNumber", .{}) == number) return true;
        }
        return false;
    }
};

fn place(slot: *MacPopups.Slot, parent: Parent) void {
    const frame = frame_for(parent, slot.box);
    send(void, slot.layer, "setContentsScale:", .{parent.scale});
    if (std.meta.eql(frame, slot.frame_now())) return;
    send(void, slot.window, "setFrame:display:", .{ frame, objc.bool_of(false) });
}

fn create_window(frame: objc.Rect) Id {
    const object = send(Id, objc.class("NSPanel"), "alloc", .{});
    const window = send(Id, object, "initWithContentRect:styleMask:backing:defer:", .{
        frame, style_borderless | style_nonactivating, backing_buffered, objc.bool_of(false),
    }) orelse return null;
    const no = objc.bool_of(false);
    send(void, window, "setReleasedWhenClosed:", .{no});
    send(void, window, "setAnimationBehavior:", .{no_animation});
    send(void, window, "setCollectionBehavior:", .{behavior});
    send(void, window, "setExcludedFromWindowsMenu:", .{objc.bool_of(true)});
    // What floats is painted with its own shadow, and its corners are round.
    send(void, window, "setHasShadow:", .{no});
    send(void, window, "setOpaque:", .{no});
    const clear = send(Id, objc.class("NSColor"), "clearColor", .{});
    send(void, window, "setBackgroundColor:", .{clear});
    // A panel hides by itself when the app is not in use, and then nobody would hear of it.
    send(void, window, "setHidesOnDeactivate:", .{no});
    // A reader would find an empty window. What is in it is told in the window of the app.
    send(void, window, "setAccessibilityElement:", .{no});
    return window;
}

fn create_layer(scale: f64) Id {
    const layer = objc.new("CAMetalLayer");
    // As in the window: the view counts from the top, so its layer is turned over.
    send(void, layer, "setContentsGravity:", .{objc.string("bottomLeft")});
    send(void, layer, "setOpaque:", .{objc.bool_of(false)});
    send(void, layer, "setContentsScale:", .{scale});
    return layer;
}

/// On the screens, whose corner is the one at the bottom, of what is in the view of the window.
fn frame_for(parent: Parent, box: Box) objc.Rect {
    const bounds = send(objc.Rect, parent.view, "bounds", .{});
    const in_window = send(objc.Rect, parent.view, "convertRect:toView:", .{
        bounds, @as(Id, null),
    });
    const content = send(objc.Rect, parent.window, "convertRectToScreen:", .{in_window});
    const wanted = wanted_frame(content, box);
    const screen = screen_at(parent.window, anchor_of(content, wanted)) orelse return wanted;
    // Without the menu bar nor the Dock.
    return fit(wanted, send(objc.Rect, screen, "visibleFrame", .{}));
}

fn wanted_frame(content: objc.Rect, box: Box) objc.Rect {
    const corner = box.corner();
    const size = box.size();
    const height: f64 = @floatFromInt(size.height);
    const top = content.origin.y + content.size.height - @as(f64, @floatFromInt(corner[1]));
    return .{
        .origin = .{
            .x = content.origin.x + @as(f64, @floatFromInt(corner[0])),
            .y = top - height,
        },
        .size = .{ .width = @floatFromInt(size.width), .height = height },
    };
}

/// The first corner of a popup, or the closest point of the window: it belongs to that screen.
fn anchor_of(content: objc.Rect, wanted: objc.Rect) objc.Point {
    const right = content.origin.x + @max(1, content.size.width) - 1;
    const top = content.origin.y + @max(1, content.size.height) - 1;
    return .{
        .x = std.math.clamp(wanted.origin.x, content.origin.x, right),
        .y = std.math.clamp(wanted.origin.y + wanted.size.height - 1, content.origin.y, top),
    };
}

fn screen_at(window: Id, point: objc.Point) Id {
    const screens = send(Id, objc.class("NSScreen"), "screens", .{});
    for (0..send(usize, screens, "count", .{})) |index| {
        const screen = send(Id, screens, "objectAtIndex:", .{index});
        if (holds(send(objc.Rect, screen, "frame", .{}), point)) return screen;
    }
    return send(Id, window, "screen", .{});
}

/// Moved, never cut, when the screen ends. Of one that is too large the first corner is seen.
fn fit(wanted: objc.Rect, screen: objc.Rect) objc.Rect {
    const right = screen.origin.x + screen.size.width - wanted.size.width;
    const top = screen.origin.y + screen.size.height - wanted.size.height;
    return .{
        .origin = .{
            .x = @max(screen.origin.x, @min(wanted.origin.x, right)),
            .y = @min(top, @max(wanted.origin.y, screen.origin.y)),
        },
        .size = wanted.size,
    };
}

fn holds(area: objc.Rect, point: objc.Point) bool {
    return point.x >= area.origin.x and point.x < area.origin.x + area.size.width and
        point.y > area.origin.y and point.y <= area.origin.y + area.size.height;
}

test "mac popups: moved to stay on the screen, by every side, and never cut" {
    // With a Dock of 80 at the bottom and a menu bar over it, in a screen at the left of the main.
    const screen: objc.Rect = .{
        .origin = .{ .x = -1_000, .y = 80 },
        .size = .{ .width = 1_000, .height = 600 },
    };
    for ([_][4]f64{
        .{ -500, 300, -500, 300 },
        .{ -50, 300, -200, 300 },
        .{ -1_300, 300, -1_000, 300 },
        .{ -500, 10, -500, 80 },
        .{ -500, 650, -500, 580 },
    }) |case| {
        const size: objc.Size = .{ .width = 200, .height = 100 };
        const wanted: objc.Rect = .{ .origin = .{ .x = case[0], .y = case[1] }, .size = size };
        const found = fit(wanted, screen);
        try std.testing.expectEqual(objc.Point{ .x = case[2], .y = case[3] }, found.origin);
        try std.testing.expectEqual(size, found.size);
    }
    const large: objc.Rect = .{
        .origin = .{ .x = -500, .y = 0 },
        .size = .{ .width = 2_000, .height = 900 },
    };
    const found = fit(large, screen);
    try std.testing.expectEqual(-1_000, found.origin.x);
    try std.testing.expectEqual(680, found.origin.y + found.size.height);
}

test "mac popups: below its place in the window, which counts from the top" {
    const content: objc.Rect = .{
        .origin = .{ .x = 100, .y = 200 },
        .size = .{ .width = 300, .height = 400 },
    };
    const wanted = wanted_frame(content, .{ .x = 10.5, .y = 390, .width = 20, .height = 50 });
    try std.testing.expectEqual(objc.Point{ .x = 110, .y = 160 }, wanted.origin);
    try std.testing.expectEqual(objc.Size{ .width = 21, .height = 50 }, wanted.size);
    // Out of the window, it still belongs to the screen where the window is.
    const far = wanted_frame(content, .{ .x = 900, .y = -30, .width = 5, .height = 5 });
    try std.testing.expectEqual(objc.Point{ .x = 399, .y = 599 }, anchor_of(content, far));
}
