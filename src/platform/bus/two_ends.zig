//! For tests: a connection that is open already, with the test at its other end.

const std = @import("std");
const sockets = @import("../system.zig").sockets;
const Bus = @import("bus.zig").Bus;
const Head = @import("envelope.zig").Head;
const Message = @import("envelope.zig").Message;

pub const TwoEnds = struct {
    near: Bus,
    far: Bus,

    pub fn init() !TwoEnds {
        const allocator = std.testing.allocator;
        var pair: [2]sockets.Socket = undefined;
        try std.testing.expect(sockets.open_pair(&pair, .give_up));
        var near: Bus = try .init(allocator, .{});
        errdefer near.deinit(allocator);
        var far: Bus = try .init(allocator, .{});
        near.socket = pair[0];
        near.state = .open;
        // The first one is of the greeting, which is over.
        near.serial_last = 1;
        far.socket = pair[1];
        far.state = .open;
        far.serial_last = 1;
        return .{ .near = near, .far = far };
    }

    pub fn deinit(ends: *TwoEnds) void {
        ends.near.deinit(std.testing.allocator);
        ends.far.deinit(std.testing.allocator);
    }

    /// The next thing that the near end said. Valid until the next call.
    pub fn heard(ends: *TwoEnds) !Message {
        ends.near.flush();
        ends.far.receive();
        return ends.far.next() orelse error.NothingWasSaid;
    }

    /// The next thing that the far end said, which has to be all of it.
    pub fn said(ends: *TwoEnds) !Message {
        ends.far.flush();
        ends.near.receive();
        return ends.near.next() orelse error.NothingWasSaid;
    }

    pub fn expect_quiet(ends: *TwoEnds) !void {
        ends.near.flush();
        ends.far.receive();
        try std.testing.expectEqual(null, ends.far.next());
    }

    /// An answer of `sender` to the call with this serial.
    pub fn answer(
        ends: *TwoEnds,
        serial: u32,
        sender: []const u8,
        signature: []const u8,
    ) Bus.Draft {
        return ends.far.start(.{
            .kind = .reply,
            .reply_to = serial,
            .sender = sender,
            .signature = signature,
        });
    }

    pub fn refuse(ends: *TwoEnds, serial: u32) !void {
        var draft = ends.far.start(.{
            .kind = .failure,
            .reply_to = serial,
            .sender = "org.freedesktop.DBus",
            .failure = "org.freedesktop.DBus.Error.ServiceUnknown",
        });
        _ = try draft.send();
    }

    pub fn start(ends: *TwoEnds, head: Head) Bus.Draft {
        return ends.far.start(head);
    }
};
