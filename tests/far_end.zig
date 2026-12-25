//! The other end of a bus of the app: a real socket where a check waits for it, and is the bus and
//! everybody else on it.

const std = @import("std");
const platform = @import("platform");

pub const Listener = struct {
    socket: std.c.fd_t,
    place: [80]u8 = undefined,
    place_size: u8 = 0,

    const kind = "unix:abstract=";

    pub fn init() !Listener {
        var listener: Listener = .{
            .socket = std.c.socket(std.c.AF.UNIX, std.c.SOCK.STREAM, 0),
        };
        if (listener.socket < 0) return error.NoSocket;
        errdefer listener.deinit();
        // An abstract one, which leaves no file.
        const place = try std.fmt.bufPrint(&listener.place, kind ++ "gpuzi-check-{d}-{d}", .{
            std.c.getpid(),
            listener.socket,
        });
        listener.place_size = @intCast(place.len);
        const name = place[kind.len..];
        var socket: std.c.sockaddr.un = .{ .path = @splat(0) };
        @memcpy(socket.path[1..][0..name.len], name);
        const size: std.c.socklen_t = @intCast(@offsetOf(std.c.sockaddr.un, "path") + 1 + name.len);
        if (std.c.bind(listener.socket, @ptrCast(&socket), size) != 0) return error.NoSocket;
        if (std.c.listen(listener.socket, 1) != 0) return error.NoSocket;
        const no_wait: c_int = @bitCast(std.c.O{ .NONBLOCK = true });
        if (std.c.fcntl(listener.socket, std.c.F.SETFL, no_wait) != 0) return error.NoSocket;
        return listener;
    }

    pub fn deinit(listener: *const Listener) void {
        _ = std.c.close(listener.socket);
    }

    pub fn address(listener: *const Listener) []const u8 {
        return listener.place[0..listener.place_size];
    }

    /// The app has connected, and its greeting is on its way. After this `bus` is our end of the
    /// connection, and both ends speak the same.
    pub fn accept(listener: *const Listener, bus: *platform.Bus) !void {
        const socket = std.c.accept(listener.socket, null, null);
        if (socket < 0) return error.NobodyConnected;
        const no_wait: c_int = @bitCast(std.c.O{ .NONBLOCK = true });
        _ = std.c.fcntl(socket, std.c.F.SETFL, no_wait);
        const end = "BEGIN\r\n";
        var greeting: [256]u8 = undefined;
        var size: u32 = 0;
        // Ends because the greeting is there already, whole.
        while (!std.mem.endsWith(u8, greeting[0..size], end)) : (size += 1) {
            if (size == greeting.len) return error.NoGreeting;
            if (std.c.recv(socket, greeting[size..].ptr, 1, 0) != 1) return error.NoGreeting;
        }
        const ok = "OK 0123456789abcdef0123456789abcdef\r\nAGREE_UNIX_FD\r\n";
        if (std.c.send(socket, ok, ok.len, 0) != ok.len) return error.NoGreeting;
        bus.descriptor = socket;
        bus.takes_files = true;
        bus.state = .open;
    }
};
