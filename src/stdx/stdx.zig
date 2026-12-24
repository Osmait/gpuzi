//! The bottom layer: what every other layer may use. It imports nothing of ours.

pub const BoundedHeap = @import("bounded_heap.zig").BoundedHeap;
pub const ColorScheme = @import("desktop.zig").ColorScheme;
pub const Composed = @import("composed.zig").Composed;
pub const FilesAnswer = @import("desktop.zig").FilesAnswer;
pub const FilesAsked = @import("desktop.zig").FilesAsked;
pub const FreeList = @import("free_list.zig").FreeList;
pub const Handle = @import("pool.zig").Handle;
pub const Dragging = @import("desktop.zig").Dragging;
pub const DropKind = @import("desktop.zig").DropKind;
pub const DropKinds = @import("desktop.zig").DropKinds;
pub const Letters = @import("letters.zig").Letters;
pub const Notice = @import("desktop.zig").Notice;
pub const Origin = @import("origin.zig").Origin;
pub const NoticeNews = @import("desktop.zig").NoticeNews;
pub const Paths = @import("desktop.zig").Paths;
pub const PhasedAllocator = @import("phased_allocator.zig").PhasedAllocator;
pub const PointerShape = @import("pointer_shape.zig").PointerShape;
pub const Pool = @import("pool.zig").Pool;
pub const Modifiers = @import("stroke.zig").Modifiers;
pub const Prng = @import("prng.zig").Prng;
pub const Stroke = @import("stroke.zig").Stroke;
pub const Symbol = @import("stroke.zig").Symbol;
pub const Size = @import("window.zig").Size;
pub const TitleBarBy = @import("window.zig").TitleBarBy;
pub const WindowCommand = @import("window.zig").WindowCommand;
pub const WindowIndex = @import("window.zig").WindowIndex;
pub const WindowEdge = @import("window.zig").WindowEdge;
pub const WindowState = @import("window.zig").WindowState;
pub const WindowTitle = @import("window.zig").WindowTitle;
pub const assert = @import("assert.zig").assert;
pub const unescape = @import("unescape.zig").unescape;
pub const shape_of = @import("shape.zig").shape_of;
pub const objc = @import("objc.zig");
pub const fitting = @import("composed.zig").fitting;
pub const zlib = @import("zlib.zig");

test {
    _ = @import("assert.zig");
    _ = @import("bounded_heap.zig");
    _ = @import("composed.zig");
    _ = @import("free_list.zig");
    _ = @import("letters.zig");
    _ = @import("desktop.zig");
    _ = @import("objc.zig");
    _ = @import("origin.zig");
    _ = @import("phased_allocator.zig");
    _ = @import("pointer_shape.zig");
    _ = @import("pool.zig");
    _ = @import("prng.zig");
    _ = @import("shape.zig");
    _ = @import("stroke.zig");
    _ = @import("unescape.zig");
    _ = @import("window.zig");
    _ = @import("zlib.zig");
}
