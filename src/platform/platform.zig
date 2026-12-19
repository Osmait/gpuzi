//! The operating system as the app sees it: windows, events and time.
//!
//! Every kind of window has `init`, `deinit`, `geometry`, `wait`, `prepare_commit` and `commit`,
//! and speaks through an `EventQueue`. `runtime` is written once for all of them.

pub const Button = @import("input.zig").Button;
pub const Entry = @import("event.zig").Entry;
pub const Event = @import("event.zig").Event;
pub const EventQueue = @import("event.zig").EventQueue;
pub const FontFinder = @import("font_finder.zig").FontFinder;
pub const FontCandidate = @import("font_finder.zig").Candidate;
pub const FontFamily = @import("font_finder.zig").Family;
pub const Geometry = @import("event.zig").Geometry;
pub const HeadlessWindow = @import("headless.zig").HeadlessWindow;
pub const Input = @import("input.zig").Input;
pub const InputState = @import("input.zig").InputState;
pub const Key = @import("input.zig").Key;
pub const KeyPress = @import("input.zig").KeyPress;
pub const KeyText = @import("input.zig").KeyText;
pub const Moment = @import("headless.zig").Moment;
pub const Point = @import("input.zig").Point;
pub const Reset = @import("input.zig").Reset;
pub const Size = @import("event.zig").Size;
pub const WaylandWindow = @import("wayland.zig").WaylandWindow;
pub const now_ns = @import("wayland.zig").now_ns;

test {
    _ = @import("font_finder.zig");
    _ = @import("event.zig");
    _ = @import("headless.zig");
    _ = @import("input.zig");
    _ = @import("wayland.zig");
}
