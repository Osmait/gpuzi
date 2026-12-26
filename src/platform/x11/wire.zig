//! The messages of X11 as they travel: what is asked of the server, and how what it says is read.
//! Those of the extensions are here too, so none of their libraries is needed (ADR 0134).

const std = @import("std");
const RawEvent = @import("library.zig").RawEvent;
const assert = @import("stdx").assert;

/// The first four bytes of a request. libxcb writes the length.
pub const Head = extern struct {
    /// Which one it is, or which extension it is for.
    major: u8,
    /// Which one of the extension, or a small value of the request.
    minor: u8 = 0,
    length: u16 = 0,
};

pub const CreateWindow = extern struct {
    head: Head,
    window: u32,
    parent: u32,
    x: i16 = 0,
    y: i16 = 0,
    width: u16,
    height: u16,
    border: u16 = 0,
    class: u16 = 1,
    visual: u32,
    mask: u32,
};

pub const Change = extern struct { head: Head, id: u32, mask: u32 };
/// Of a window, a cursor, a pixmap or an atom, which many requests take alone.
pub const One = extern struct { head: Head, id: u32 };
pub const Two = extern struct { head: Head, first: u32, second: u32 };
pub const Configure = extern struct { head: Head, window: u32, mask: u16, pad: u16 = 0 };
pub const ShortText = extern struct { head: Head, size: u16, pad: u16 = 0 };

pub const ChangeProperty = extern struct {
    head: Head,
    window: u32,
    property: u32,
    kind: u32,
    /// How many bits each value has.
    format: u8,
    pad: [3]u8 = @splat(0),
    count: u32,
};

pub const GetProperty = extern struct {
    /// The minor says whether it is deleted once it is read.
    head: Head,
    window: u32,
    property: u32,
    kind: u32 = 0,
    /// In pieces of four bytes.
    offset: u32 = 0,
    length_max: u32,
};

pub const SetOwner = extern struct { head: Head, window: u32, selection: u32, time: u32 };

pub const Convert = extern struct {
    head: Head,
    requestor: u32,
    selection: u32,
    target: u32,
    property: u32,
    time: u32,
};

pub const SendEvent = extern struct {
    head: Head,
    to: u32,
    mask: u32,
    event: [32]u8,
};

pub const Translate = extern struct { head: Head, from: u32, to: u32, x: i16, y: i16 };
pub const Colormap = extern struct { head: Head, id: u32, window: u32, visual: u32 };
pub const Pixmap = extern struct { head: Head, id: u32, drawable: u32, width: u16, height: u16 };

pub const Cursor = extern struct {
    head: Head,
    id: u32,
    source: u32,
    mask: u32,
    colors: [6]u16 = @splat(0),
    x: u16 = 0,
    y: u16 = 0,
};

/// Two numbers of a version, or a device and nothing else.
pub const Pair = extern struct { head: Head, first: u16, second: u16 = 0 };

pub const SelectInput = extern struct {
    head: Head,
    window: u32,
    mask_count: u16 = 1,
    pad: u16 = 0,
    device: u16 = all_masters,
    mask_size: u16 = 1,
    mask: u32,

    pub const all_masters = 1;
};

pub const Shape = extern struct {
    head: Head,
    /// Set, and of the part that hears the pointer.
    operation: u8 = 0,
    kind: u8 = 2,
    ordering: u8 = 0,
    pad: u8 = 0,
    window: u32,
    x: i16 = 0,
    y: i16 = 0,
};

pub const ShapeMask = extern struct {
    head: Head,
    operation: u8 = 0,
    kind: u8 = 2,
    pad: u16 = 0,
    window: u32,
    x: i16 = 0,
    y: i16 = 0,
    source: u32 = 0,
};

pub const NotifyFrame = extern struct {
    head: Head,
    window: u32,
    serial: u32,
    pad: u32 = 0,
    target: u64 align(4) = 0,
    divisor: u64 align(4) = 1,
    remainder: u64 align(4) = 0,
};

pub const PresentInput = extern struct { head: Head, id: u32, window: u32, mask: u32 };

pub const KeyboardEvents = extern struct {
    head: Head,
    device: u16 = core_keyboard,
    which: u16,
    clear: u16 = 0,
    all: u16,
    map_affected: u16 = 0xff,
    map: u16 = 0xff,

    pub const core_keyboard = 0x100;
};

pub const KeyboardFlags = extern struct {
    head: Head,
    device: u16 = KeyboardEvents.core_keyboard,
    pad: u16 = 0,
    change: u32,
    value: u32,
    controls: [3]u32 = @splat(0),
};

/// The bytes of an event, where the documents of the protocol say that each one is.
pub const View = struct {
    raw: *const RawEvent,

    /// Without the bit that says that another program sent it.
    pub fn kind(view: View) u8 {
        return view.raw.bytes[0] & 0x7f;
    }

    pub fn detail(view: View) u8 {
        return view.raw.bytes[1];
    }

    /// Only the long ones go past their first 32 bytes, and whoever asks knows how long it is.
    pub fn read(view: View, comptime T: type, offset: usize) T {
        const bytes: [*]const u8 = @ptrCast(view.raw);
        // What libxcb wrote in the middle.
        const at = if (offset < 32) offset else offset + 4;
        assert(offset >= 32 or offset + @sizeOf(T) <= 32);
        return std.mem.bytesToValue(T, bytes[at..][0..@sizeOf(T)]);
    }

    /// Of a long one, how many bytes there are of it.
    pub fn size(view: View) usize {
        return 32 + @as(usize, view.read(u32, 4)) * 4;
    }

    /// All that a long one has from there on.
    pub fn bytes_from(view: View, offset: usize) []const u8 {
        assert(offset >= 32);
        const bytes: [*]const u8 = @ptrCast(view.raw);
        return bytes[offset + 4 .. @max(offset, view.size()) + 4];
    }

    /// A length in parts of 65,536.
    pub fn fixed(view: View, offset: usize) f32 {
        return @floatCast(@as(f64, @floatFromInt(view.read(i32, offset))) / 65_536);
    }

    /// The same with 32 bits more.
    pub fn long_fixed(view: View, offset: usize) f64 {
        const parts: f64 = @floatFromInt(view.read(u32, offset + 4));
        return @as(f64, @floatFromInt(view.read(i32, offset))) + parts / 4_294_967_296;
    }
};

/// Reads the answers, which are plain bytes. Null past the end, also when a program lies about how
/// much it wrote.
pub fn value(comptime T: type, bytes: []const u8, offset: usize) ?T {
    if (offset > bytes.len or bytes.len - offset < @sizeOf(T)) return null;
    return std.mem.bytesToValue(T, bytes[offset..][0..@sizeOf(T)]);
}

/// How much is added so that what follows starts where the protocol wants it.
pub fn padding(size: usize) usize {
    return (4 - size % 4) % 4;
}

test "x11: each request is as long as the protocol says" {
    const expect_equal = std.testing.expectEqual;
    try expect_equal(32, @sizeOf(CreateWindow));
    try expect_equal(24, @sizeOf(ChangeProperty));
    try expect_equal(24, @sizeOf(GetProperty));
    try expect_equal(16, @sizeOf(SetOwner));
    try expect_equal(24, @sizeOf(Convert));
    try expect_equal(44, @sizeOf(SendEvent));
    try expect_equal(16, @sizeOf(Translate));
    try expect_equal(16, @sizeOf(Colormap));
    try expect_equal(16, @sizeOf(Pixmap));
    try expect_equal(32, @sizeOf(Cursor));
    try expect_equal(8, @sizeOf(Pair));
    try expect_equal(20, @sizeOf(SelectInput));
    try expect_equal(16, @sizeOf(Shape));
    try expect_equal(20, @sizeOf(ShapeMask));
    try expect_equal(40, @sizeOf(NotifyFrame));
    try expect_equal(16, @sizeOf(PresentInput));
    try expect_equal(16, @sizeOf(KeyboardEvents));
    try expect_equal(28, @sizeOf(KeyboardFlags));
    try expect_equal(36, @sizeOf(RawEvent));
}

test "x11: a long event is read past the number that libxcb writes in it" {
    var room: [11]u32 align(4) = @splat(0);
    room[1] = 2;
    room[7] = 7;
    room[8] = 0xffff_ffff;
    room[9] = 3 << 16 | 0x8000;
    room[10] = 0x4000_0000;
    const view: View = .{ .raw = @ptrCast(&room) };
    try std.testing.expectEqual(40, view.size());
    try std.testing.expectEqual(7, view.read(u32, 28));
    try std.testing.expectEqual(3.5, view.fixed(32));
    try std.testing.expectEqual(3 << 16 | 0x8000, view.read(u32, 32));
    try std.testing.expectEqual(0.25 + (3 << 16 | 0x8000), view.long_fixed(32));
    try std.testing.expectEqual(null, value(u32, "abc", 0));
    try std.testing.expectEqual(null, value(u16, "abc", 9));
    try std.testing.expectEqual('c', value(u8, "abc", 2).?);
}
