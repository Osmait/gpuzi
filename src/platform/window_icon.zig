//! The icon of one window, given to the compositor in memory that both can see. It copies the
//! icon when it hears of it. What it was made of stays for when a window that was hidden comes back
//! as another one.

const std = @import("std");
const wayland = @import("wayland");
const stdx = @import("stdx");
const wl = wayland.client.wl;
const xdg = wayland.client.xdg;

pub const Managers = struct {
    /// Null where windows have no icons of their own.
    icons: ?*xdg.ToplevelIconManagerV1 = null,
    memory: ?*wl.Shm = null,

    pub fn deinit(managers: *Managers) void {
        if (managers.icons) |icons| icons.destroy();
        if (managers.memory) |memory| memory.destroy();
    }

    /// The window has it from its next commit. Without a window it is only made.
    pub fn give(
        managers: *const Managers,
        toplevel: ?*xdg.Toplevel,
        icon: stdx.WindowIcon,
        kept: *KeptIcon,
    ) !void {
        const icons = managers.icons orelse return;
        var made: KeptIcon = .{};
        errdefer made.deinit();
        switch (icon) {
            .app => {},
            .name => |name| {
                made.object = try icons.createIcon();
                made.object.?.setName(name);
            },
            .pixels => |pixels| {
                const memory = managers.memory orelse return;
                made.buffer = try fill_buffer(memory, pixels);
                made.object = try icons.createIcon();
                made.object.?.addBuffer(made.buffer.?, 1);
            },
        }
        kept.deinit();
        kept.* = made;
        if (toplevel) |some| icons.setIcon(some, kept.object);
    }

    /// To the window that took the place of one that was hidden.
    pub fn repeat(managers: *const Managers, toplevel: *xdg.Toplevel, kept: *const KeptIcon) void {
        const icons = managers.icons orelse return;
        if (kept.object) |object| icons.setIcon(toplevel, object);
    }
};

pub const KeptIcon = struct {
    object: ?*xdg.ToplevelIconV1 = null,
    buffer: ?*wl.Buffer = null,

    /// The compositor ends the connection when the buffer goes before the icon.
    pub fn deinit(kept: *KeptIcon) void {
        if (kept.object) |object| object.destroy();
        if (kept.buffer) |buffer| buffer.destroy();
        kept.* = .{};
    }
};

fn fill_buffer(memory: *wl.Shm, pixels: stdx.WindowIcon.Pixels) !*wl.Buffer {
    const size = pixels.bytes.len;
    const side: i32 = @intCast(pixels.side);
    const file = std.c.memfd_create("gpuzi-icon", std.c.MFD.CLOEXEC);
    if (file < 0) return error.NoMemory;
    defer _ = std.c.close(file);
    if (std.c.ftruncate(file, @intCast(size)) != 0) return error.NoMemory;
    const kept = try std.posix.mmap(
        null,
        size,
        .{ .READ = true, .WRITE = true },
        .{ .TYPE = .SHARED },
        file,
        0,
    );
    defer std.posix.munmap(kept);
    write_pixels(kept, pixels.bytes);
    const pool = try memory.createPool(file, @intCast(size));
    // The buffer keeps the memory.
    defer pool.destroy();
    return pool.createBuffer(0, side, side, side * 4, .argb8888);
}

/// As the compositor wants them: a number of 32 bits for each one, with the colors already
/// multiplied by the alpha.
fn write_pixels(to: []u8, from: []const u8) void {
    stdx.assert(to.len == from.len);
    var index: usize = 0;
    while (index < from.len) : (index += 4) {
        const alpha: u32 = from[index + 3];
        var pixel: u32 = alpha << 24;
        for (from[index..][0..3], [3]u5{ 16, 8, 0 }) |part, place| {
            pixel |= (part * alpha + 127) / 255 << place;
        }
        std.mem.writeInt(u32, to[index..][0..4], pixel, @import("builtin").cpu.arch.endian());
    }
}

test "window icon: the colors are multiplied by the alpha, and blue goes first" {
    var written: [12]u8 = undefined;
    write_pixels(&written, &.{ 255, 128, 0, 255, 200, 100, 50, 128, 9, 9, 9, 0 });
    const expected = [_]u32{ 0xffff_8000, 0x8064_3219, 0 };
    for (expected, 0..) |pixel, index| {
        const bytes = written[index * 4 ..][0..4];
        try std.testing.expectEqual(pixel, std.mem.readInt(u32, bytes, .native));
    }
}
