//! The windows of the app as the server numbers them, and how large a unit of the app is on it.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Point = @import("../input.zig").Point;
const Server = @import("server.zig").Server;
const windows_max = @import("../event.zig").windows_max;
const WindowIndex = stdx.WindowIndex;

pub const Places = struct {
    ids: [windows_max]?u32 = @splat(null),
    scale_120: u32 = 120,

    pub fn index_of(places: *const Places, id: u32) ?WindowIndex {
        for (places.ids, 0..) |each, index| if (each == id) return .of(index);
        return null;
    }

    pub fn scale(places: *const Places) f32 {
        return @as(f32, @floatFromInt(places.scale_120)) / 120;
    }

    pub const Found = struct { at: [2]i16, child: u32 };

    /// Where a point of one window is in another, and what is there directly inside of it. Null
    /// when one of them is gone.
    pub fn translate(server: *const Server, from: u32, to: u32, at: [2]i16) ?Found {
        const answer = server.ask(&wire.Translate{
            .head = .{ .major = 40 },
            .from = from,
            .to = to,
            .x = at[0],
            .y = at[1],
        }, "") orelse return null;
        defer answer.deinit();
        return .{ .at = answer.read([2]i16, 12), .child = answer.read(u32, 8) };
    }

    /// A point of the whole screen in a window of the app, in its units.
    pub fn point_in(places: *const Places, server: *const Server, id: u32, at: [2]i16) ?Point {
        const found = translate(server, server.screen.root, id, at) orelse return null;
        const size = places.scale();
        return .{
            .x = @as(f32, @floatFromInt(found.at[0])) / size,
            .y = @as(f32, @floatFromInt(found.at[1])) / size,
        };
    }
};
