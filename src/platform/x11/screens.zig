//! The screens of a server of X11, which gives them all as parts of one, and how large things are
//! on them, which is one number for all.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Server = @import("server.zig").Server;
const Surroundings = @import("../surroundings.zig").Surroundings;
const known = @import("server.zig").known;
const value = wire.value;
const displays_max = stdx.displays_max;

const scale_unit = 120;
/// How many points an inch has at scale 1.
const points_unit = 96;
const resources_max = 64 << 10;

pub const Screens = struct {
    /// In pixels: x, y, width and height.
    places: [displays_max]?[4]i32 = @splat(null),
    scale_120: u32 = scale_unit,

    /// Asks to hear when something changes.
    pub fn listen(server: *const Server) void {
        const property_change = 1 << 22;
        server.send(&wire.Change{
            .head = .{ .major = 2 },
            .id = server.screen.root,
            .mask = 1 << 11,
        }, std.mem.asBytes(&@as(u32, property_change)));
        const screens = server.screens orelse return;
        const screen_change = 1;
        const wanted = [2]u16{ screen_change, 0 };
        server.send(&wire.One{
            .head = .{ .major = screens.major, .minor = 4 },
            .id = server.screen.root,
        }, std.mem.asBytes(&wanted));
    }

    pub fn learn(screens: *Screens, server: *const Server, around: *Surroundings) void {
        if (server.get_property(
            server.screen.root,
            known.resource_manager,
            resources_max,
            .keep,
        )) |property| {
            defer property.deinit();
            screens.scale_120 = scale_of(property.value());
        }
        var count: usize = 0;
        if (screens.ask_monitors(server)) |answer| {
            defer answer.deinit();
            count = screens.read(server, answer.bytes(), around);
        }
        if (count == 0) {
            const size = server.screen.size;
            screens.places[0] = .{ 0, 0, size[0], size[1] };
            around.set_display(0, screens.display_of(0, ""));
            count = 1;
        }
        for (count..displays_max) |index| {
            screens.places[index] = null;
            around.set_display(index, null);
        }
    }

    const Answer = @import("server.zig").Answer;

    fn ask_monitors(_: *const Screens, server: *const Server) ?Answer {
        const screens = server.screens orelse return null;
        return server.ask(&wire.Two{
            .head = .{ .major = screens.major, .minor = 42 },
            .first = server.screen.root,
            // Only those that are on.
            .second = std.mem.bytesToValue(u32, &[4]u8{ 1, 0, 0, 0 }),
        }, "");
    }

    /// How many there are.
    fn read(
        screens: *Screens,
        server: *const Server,
        bytes: []const u8,
        around: *Surroundings,
    ) usize {
        var at: usize = 32;
        const count = @min(value(u32, bytes, 12) orelse 0, displays_max);
        for (0..count) |index| {
            const name = value(u32, bytes, at) orelse return index;
            const outputs = value(u16, bytes, at + 6) orelse return index;
            const corner = value([2]i16, bytes, at + 8) orelse return index;
            const size = value([2]u16, bytes, at + 12) orelse return index;
            at += 24 + @as(usize, outputs) * 4;
            screens.places[index] = .{ corner[0], corner[1], size[0], size[1] };
            const answer = server.ask(&wire.One{ .head = .{ .major = 17 }, .id = name }, "");
            defer if (answer) |some| some.deinit();
            const text = if (answer) |some| text_of(some.bytes()) else "";
            around.set_display(index, screens.display_of(index, text));
        }
        return count;
    }

    fn text_of(bytes: []const u8) []const u8 {
        const size = value(u16, bytes, 8) orelse return "";
        const text = bytes[32..];
        return text[0..@min(size, text.len)];
    }

    /// The server does not say how fast each one is in a way that is right for all of them.
    fn display_of(screens: *const Screens, index: usize, name: []const u8) stdx.Display {
        const place = screens.places[index].?;
        const scale = @as(f32, @floatFromInt(screens.scale_120)) / scale_unit;
        return .{
            .name = .of(name),
            .place = .{ units(place[0], scale), units(place[1], scale) },
            .size = .{
                .width = @intCast(units(place[2], scale)),
                .height = @intCast(units(place[3], scale)),
            },
            .scale = scale,
        };
    }

    fn units(length: i32, scale: f32) i32 {
        return @intFromFloat(@round(@as(f32, @floatFromInt(length)) / scale));
    }

    /// The one that has the middle of a window. Null when it is out of all of them.
    pub fn index_at(screens: *const Screens, x: i32, y: i32) ?u8 {
        for (screens.places, 0..) |each, index| {
            const place = each orelse continue;
            if (x < place[0] or x >= place[0] + place[2]) continue;
            if (y < place[1] or y >= place[1] + place[3]) continue;
            return @intCast(index);
        }
        return null;
    }
};

/// Of the preferences that the desktop leaves for all, where `Xft.dpi` is what the person chose.
fn scale_of(resources: []const u8) u32 {
    var lines = std.mem.splitScalar(u8, resources, '\n');
    while (lines.next()) |line| {
        const end = std.mem.findScalar(u8, line, ':') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..end], " \t"), "Xft.dpi")) continue;
        const written = std.mem.trim(u8, line[end + 1 ..], " \t\x00");
        const points = std.fmt.parseFloat(f64, written) catch return scale_unit;
        // Less than half or more than any screen is a mistake of somebody.
        if (!(points >= points_unit / 2 and points <= points_unit * 8)) return scale_unit;
        return @intFromFloat(@round(points * scale_unit / points_unit));
    }
    return scale_unit;
}

test "x11: the scale is what the person chose, and 1 without anything that makes sense" {
    const Case = struct { text: []const u8, scale_120: u32 };
    for ([_]Case{
        .{ .text = "", .scale_120 = 120 },
        .{ .text = "Xft.dpi:\t96\n", .scale_120 = 120 },
        .{ .text = "Xcursor.size: 24\nXft.dpi: 144\nXft.hinting: 1", .scale_120 = 180 },
        .{ .text = "*Xft.dpi: 192\nXft.dpi: 192", .scale_120 = 240 },
        .{ .text = "Xft.dpi: 0", .scale_120 = 120 },
        .{ .text = "Xft.dpi: nan", .scale_120 = 120 },
        .{ .text = "Xft.dpi: 1e30", .scale_120 = 120 },
        .{ .text = "Xft.dpi", .scale_120 = 120 },
    }) |case| try std.testing.expectEqual(case.scale_120, scale_of(case.text));
}

test "x11: a window is in the screen that has its middle" {
    var screens: Screens = .{};
    screens.places[0] = .{ 0, 0, 100, 50 };
    screens.places[1] = .{ 100, -20, 80, 90 };
    try std.testing.expectEqual(0, screens.index_at(99, 49).?);
    try std.testing.expectEqual(1, screens.index_at(100, -20).?);
    try std.testing.expectEqual(null, screens.index_at(-1, 0));
    try std.testing.expectEqual(null, screens.index_at(50, 60));
}
