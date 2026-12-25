//! What the server says of itself when an app connects: its screen, the ways in which it can show
//! colors, and how long a request may be.

const std = @import("std");
const value = @import("wire.zig").value;
const padding = @import("wire.zig").padding;

pub const Screen = struct {
    /// The window that holds all the others.
    root: u32,
    /// How the root shows colors.
    visual: u32,
    depth: u8,
    colormap: u32,
    /// With a place for how much is seen through. Null in a server without any.
    clear_visual: ?u32,
    size: [2]u16,
    /// In bytes.
    request_max: u32,
    /// Where it is in what the server said, for the library of the cursors.
    offset: u32,

    /// Null when it is not whole, or there is no such screen.
    pub fn parse(bytes: []const u8, wanted: usize) ?Screen {
        const vendor_size = value(u16, bytes, 24) orelse return null;
        const root_count = value(u8, bytes, 28) orelse return null;
        const format_count = value(u8, bytes, 29) orelse return null;
        if (wanted >= root_count) return null;
        const units = value(u16, bytes, 26) orelse return null;
        var at: usize = 40 + vendor_size + padding(vendor_size) + @as(usize, format_count) * 8;
        for (0..wanted) |_| _ = clear_visual_of(bytes, &at) orelse return null;
        const start = at;
        return .{
            .root = value(u32, bytes, start) orelse return null,
            .colormap = value(u32, bytes, start + 4) orelse return null,
            .size = value([2]u16, bytes, start + 20) orelse return null,
            .visual = value(u32, bytes, start + 32) orelse return null,
            .depth = value(u8, bytes, start + 38) orelse return null,
            .clear_visual = (clear_visual_of(bytes, &at) orelse return null).id,
            .request_max = @as(u32, units) * 4,
            .offset = @intCast(start),
        };
    }

    const Found = struct { id: ?u32 };

    /// Goes to the end of a screen too, because only its depths say where that is.
    fn clear_visual_of(bytes: []const u8, at: *usize) ?Found {
        const depth_count = value(u8, bytes, at.* + 39) orelse return null;
        at.* += 40;
        var found: ?u32 = null;
        for (0..depth_count) |_| {
            const depth = value(u8, bytes, at.*) orelse return null;
            const visual_count = value(u16, bytes, at.* + 2) orelse return null;
            at.* += 8;
            for (0..visual_count) |_| {
                const visual = value(u32, bytes, at.*) orelse return null;
                const class = value(u8, bytes, at.* + 4) orelse return null;
                const red = value(u32, bytes, at.* + 8) orelse return null;
                at.* += 24;
                const true_color = 4;
                const is_clear = depth == 32 and class == true_color and red == 0xff_0000;
                if (is_clear and found == null) found = visual;
            }
        }
        return if (at.* <= bytes.len) .{ .id = found } else null;
    }
};

test "x11: the screen is found after the name of the server and the screens before it" {
    var room: [400]u8 = @splat(0);
    var writer: std.Io.Writer = .fixed(&room);
    var head: [40]u8 = @splat(0);
    std.mem.writeInt(u16, head[24..26], 5, .native);
    std.mem.writeInt(u16, head[26..28], 65_535, .native);
    head[28] = 2;
    head[29] = 1;
    try writer.writeAll(&head);
    try writer.writeAll("Xtest\x00\x00\x00" ++ "formats.");
    for ([_]u32{ 100, 200 }) |root| {
        var screen: [40]u8 = @splat(0);
        std.mem.writeInt(u32, screen[0..4], root, .native);
        std.mem.writeInt(u16, screen[20..22], 1920, .native);
        std.mem.writeInt(u16, screen[22..24], 1080, .native);
        std.mem.writeInt(u32, screen[32..36], root + 1, .native);
        screen[38] = 24;
        screen[39] = 2;
        try writer.writeAll(&screen);
        for ([_]u8{ 24, 32 }) |depth| {
            var visual: [32]u8 = @splat(0);
            visual[0] = depth;
            visual[2] = 1;
            std.mem.writeInt(u32, visual[8..12], root + depth, .native);
            visual[12] = 4;
            std.mem.writeInt(u32, visual[16..20], 0xff_0000, .native);
            try writer.writeAll(&visual);
        }
    }
    const bytes = writer.buffered();
    const second = Screen.parse(bytes, 1).?;
    try std.testing.expectEqual(200, second.root);
    try std.testing.expectEqual(201, second.visual);
    try std.testing.expectEqual(232, second.clear_visual.?);
    try std.testing.expectEqual([2]u16{ 1920, 1080 }, second.size);
    try std.testing.expectEqual(65_535 * 4, second.request_max);
    try std.testing.expectEqual(132, Screen.parse(bytes, 0).?.clear_visual.?);
    try std.testing.expectEqual(null, Screen.parse(bytes, 2));
    for (0..bytes.len) |size| try std.testing.expectEqual(null, Screen.parse(bytes[0..size], 1));
}
