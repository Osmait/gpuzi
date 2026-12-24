//! Where a bus is, as `DBUS_SESSION_BUS_ADDRESS` says it:
//! `unix:path=/run/user/1000/bus,guid=…`, or several of them with `;` between.

const std = @import("std");
const stdx = @import("stdx");

pub const Place = struct { socket: std.c.sockaddr.un, size: std.c.socklen_t };

pub const Places = struct {
    rest: std.mem.SplitIterator(u8, .scalar),

    /// Leaves out the ones that are not a socket of this computer.
    pub fn next(found: *Places) ?Place {
        while (found.rest.next()) |written| if (parse(written)) |place| return place;
        return null;
    }
};

/// Of the bus where the programs of the person are. Null on a computer without one.
pub fn session_address(room: []u8) ?[]const u8 {
    if (std.c.getenv("DBUS_SESSION_BUS_ADDRESS")) |said| return std.mem.span(said);
    const directory = std.mem.span(std.c.getenv("XDG_RUNTIME_DIR") orelse return null);
    return std.fmt.bufPrint(room, "unix:path={s}/bus", .{directory}) catch null;
}

/// Of the bus of the screen readers, if whoever started the app says it.
pub fn readers_address() ?[]const u8 {
    return std.mem.span(std.c.getenv("AT_SPI_BUS_ADDRESS") orelse return null);
}

pub fn places(address: []const u8) Places {
    return .{ .rest = std.mem.splitScalar(u8, address, ';') };
}

fn parse(written: []const u8) ?Place {
    const prefix = "unix:";
    if (!std.mem.startsWith(u8, written, prefix)) return null;
    var pairs = std.mem.splitScalar(u8, written[prefix.len..], ',');
    while (pairs.next()) |pair| {
        const name, const value = std.mem.cutScalar(u8, pair, '=') orelse return null;
        const is_abstract = std.mem.eql(u8, name, "abstract");
        if (!is_abstract and !std.mem.eql(u8, name, "path")) continue;
        var place: Place = .{ .socket = .{ .path = @splat(0) }, .size = 0 };
        const start: u32 = @intFromBool(is_abstract);
        // A path keeps a zero behind it.
        const room = place.socket.path[start .. place.socket.path.len - 1];
        const size = stdx.unescape(value, room) orelse return null;
        if (size == 0) return null;
        const before = @offsetOf(std.c.sockaddr.un, "path");
        place.size = @intCast(before + start + size + @intFromBool(!is_abstract));
        return place;
    }
    return null;
}

test "bus address: the places of this computer, in their order" {
    var found = places(
        "tcp:host=x,port=1;unix:guid=1,path=/run/a%20b;unix:abstract=/tmp/c;unix:;",
    );
    const first = found.next().?;
    try std.testing.expectEqualStrings("/run/a b", std.mem.sliceTo(&first.socket.path, 0));
    try std.testing.expectEqual(2 + 8 + 1, first.size);
    const second = found.next().?;
    try std.testing.expectEqualStrings("\x00/tmp/c", second.socket.path[0..7]);
    try std.testing.expectEqual(2 + 7, second.size);
    try std.testing.expectEqual(null, found.next());
}

test "bus address: what is not well written is no place" {
    const long: [200]u8 = @splat('a');
    for ([_][]const u8{
        "",
        ";;",
        "unix",
        "unix:path",
        "unix:path=",
        "unix:path=/a%2",
        "unix:path=/a%zz",
        "unix:path=/a%00",
        "unix:path=/a%+1",
        "unix:path=" ++ long,
    }) |address| {
        var found = places(address);
        try std.testing.expectEqual(null, found.next());
    }
}
