//! The retained core: entities, descriptions, the tree and the frame. It knows neither the window
//! nor the graphics card.

pub const Action = @import("shortcuts.zig").Action;
pub const Builder = @import("element.zig").Builder;
pub const ClipboardAccess = @import("entity.zig").ClipboardAccess;
pub const Context = @import("entity.zig").Context;
pub const Described = @import("element.zig").Described;
pub const DirtyViews = @import("entity.zig").DirtyViews;
pub const Dispatched = @import("entity.zig").Dispatched;
pub const Element = @import("element.zig").Element;
pub const ElementId = @import("keys.zig").ElementId;
pub const Entity = @import("entity.zig").Entity;
pub const Frame = @import("frame.zig").Frame;
pub const FrameLimits = @import("limits.zig").Limits;
pub const FrameNumber = @import("frame.zig").Number;
pub const FramePool = @import("limits.zig").Pool;
pub const FrameRefusal = @import("limits.zig").Refusal;
pub const FrameResult = @import("frame.zig").Result;
pub const FrameState = @import("frame.zig").State;
pub const Function = @import("handler.zig").Function;
pub const Handler = @import("handler.zig").Handler;
pub const HitArea = @import("tree_paint.zig").HitArea;
pub const Image = @import("element.zig").Image;
pub const Keys = @import("keys.zig").Keys;
pub const Kind = @import("entity_kind.zig").Kind;
pub const Lease = @import("entity.zig").Lease;
pub const Float = @import("frame.zig").Float;
pub const Outside = @import("frame.zig").Outside;
pub const PlainText = @import("plain_text.zig").PlainText;
pub const Dragged = @import("keys.zig").Dragged;
pub const Pointed = @import("keys.zig").Pointed;
pub const PointerShape = @import("stdx").PointerShape;
pub const Scroll = @import("scroll.zig").Scroll;
pub const Shadow = @import("element.zig").Shadow;
pub const Shortcut = @import("shortcuts.zig").Shortcut;
pub const Source = @import("element.zig").Source;
pub const Stop = @import("keys.zig").Stop;
pub const Store = @import("entity.zig").Store;
pub const Text = @import("texts.zig").Text;
pub const TextAlignment = @import("texts.zig").Alignment;
pub const TextMaker = @import("texts.zig").TextMaker;
pub const Timer = @import("timers.zig").Timer;
pub const Timers = @import("timers.zig").Timers;
pub const Typed = @import("keys.zig").Typed;
pub const floats_max = @import("tree_paint.zig").Painter.floats_max;
pub const shortcuts = @import("shortcuts.zig").shortcuts;
pub const stroke = @import("shortcuts.zig").stroke_of;
pub const timers_max = @import("timers.zig").timers_max;

test {
    _ = @import("element.zig");
    _ = @import("entity_test.zig");
    _ = @import("frame.zig");
    _ = @import("frame_test.zig");
    _ = @import("handler.zig");
    _ = @import("keys.zig");
    _ = @import("numbers.zig");
    _ = @import("scroll.zig");
    _ = @import("scroll_test.zig");
    _ = @import("shortcuts.zig");
    _ = @import("texts_test.zig");
    _ = @import("timers.zig");
    _ = @import("tree.zig");
    _ = @import("tree_paint.zig");
    _ = @import("tree_update.zig");
}
