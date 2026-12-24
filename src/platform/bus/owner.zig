//! The program that has a name on the bus, as the bus itself calls it. Any other one could send its
//! signals straight to the app, and no rule of `Bus.listen` stops those.

const std = @import("std");
const Head = @import("envelope.zig").Head;

pub const Owner = struct {
    /// The bus gives no longer name.
    name: [255]u8 = undefined,
    size: u8 = 0,

    pub fn keep(owner: *Owner, name: []const u8) void {
        owner.size = 0;
        // Not a program: the bus itself says that nobody has the name.
        if (name.len > owner.name.len or !std.mem.startsWith(u8, name, ":")) return;
        @memcpy(owner.name[0..name.len], name);
        owner.size = @intCast(name.len);
    }

    pub fn said(owner: *const Owner, head: *const Head) bool {
        return std.mem.eql(u8, owner.name[0..owner.size], head.sender);
    }
};

test "owner: only who has the name is heard" {
    var owner: Owner = .{};
    try std.testing.expect(!owner.said(&.{ .kind = .signal, .sender = ":1.2" }));
    owner.keep(":1.2");
    try std.testing.expect(owner.said(&.{ .kind = .signal, .sender = ":1.2" }));
    try std.testing.expect(!owner.said(&.{ .kind = .signal, .sender = ":1.20" }));
    owner.keep("org.freedesktop.DBus");
    try std.testing.expect(!owner.said(&.{ .kind = .signal, .sender = ":1.2" }));
}
