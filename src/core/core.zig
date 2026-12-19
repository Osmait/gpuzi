//! The retained core: entities, descriptions, the tree and the frame. It knows neither the window
//! nor the graphics card.

pub const Builder = @import("element.zig").Builder;
pub const Described = @import("element.zig").Described;
pub const Element = @import("element.zig").Element;
pub const Function = @import("handler.zig").Function;
pub const Handler = @import("handler.zig").Handler;
pub const Shadow = @import("element.zig").Shadow;
pub const Source = @import("element.zig").Source;

test {
    _ = @import("element.zig");
}
