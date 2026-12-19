//! The operating system as the app sees it: windows, events and time.
//!
//! Every kind of window has `init`, `deinit`, `geometry`, `wait`, `prepare_commit` and `commit`,
//! and speaks through an `EventQueue`. `runtime` is written once for all of them.

pub const Entry = @import("event.zig").Entry;
pub const Event = @import("event.zig").Event;
pub const EventQueue = @import("event.zig").EventQueue;
pub const Geometry = @import("event.zig").Geometry;
pub const HeadlessWindow = @import("headless.zig").HeadlessWindow;
pub const Moment = @import("headless.zig").Moment;
pub const Size = @import("event.zig").Size;
pub const WaylandWindow = @import("wayland.zig").WaylandWindow;
pub const now_ns = @import("wayland.zig").now_ns;

test {
    _ = @import("event.zig");
    _ = @import("headless.zig");
    _ = @import("wayland.zig");
}
