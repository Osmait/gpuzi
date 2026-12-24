//! Who answers what a Mac asks of a window for somebody who does not see it (ADR 0114). The window
//! hands the questions on, because only the layers above know what is in it.

const Id = @import("objc.zig").Id;
const Point = @import("objc.zig").Point;
const WindowIndex = @import("window.zig").WindowIndex;

/// The objects are of AppKit, and are of who answers. `view` is what draws the window.
pub const Hearing = struct {
    context: *anyopaque,
    /// An array with what is right inside of the window.
    children: *const fn (*anyopaque, WindowIndex, view: Id) Id,
    /// What the person is at. Null for the window itself.
    focused: *const fn (*anyopaque, WindowIndex, view: Id) Id,
    /// The point is of the window, in units of the app.
    at: *const fn (*anyopaque, WindowIndex, view: Id, Point) Id,
};
