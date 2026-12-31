//! An image of a window in memory that the compositor sees too, for one that the app draws without
//! the graphics card (ADR 0159). The memory is given back when the compositor says that it is done.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const Size = stdx.Size;
const wl = wayland.client.wl;
const assert = stdx.assert;

pub const LentImage = struct {
    buffer: *wl.Buffer,
    /// Empty once it is shown: the buffer keeps the memory, and the app has nothing to do there.
    bytes: []align(std.heap.page_size_min) u8,

    const pixel_bytes = @sizeOf(u32);

    /// Null when there is no memory to have. Then the window waits for the graphics card.
    pub fn init(memory: *wl.Shm, size: Size) ?LentImage {
        assert(size.width > 0 and size.height > 0);
        const stride = size.width * pixel_bytes;
        const length = @as(u64, stride) * size.height;
        const count = std.math.cast(i32, length) orelse return null;
        const file = std.c.memfd_create("gpuzi-image", std.c.MFD.CLOEXEC);
        if (file < 0) return null;
        defer _ = std.c.close(file);
        if (std.c.ftruncate(file, count) != 0) return null;
        // All its pages at once, because all of them are written.
        const bytes = std.posix.mmap(
            null,
            @intCast(length),
            .{ .READ = true, .WRITE = true },
            .{ .TYPE = .SHARED, .POPULATE = true },
            file,
            0,
        ) catch return null;
        const buffer = make_buffer(memory, file, count, size) catch {
            std.posix.munmap(bytes);
            return null;
        };
        return .{ .buffer = buffer, .bytes = bytes };
    }

    fn make_buffer(memory: *wl.Shm, file: std.c.fd_t, count: i32, size: Size) !*wl.Buffer {
        const pool = try memory.createPool(file, count);
        // The buffer keeps the memory.
        defer pool.destroy();
        const width: i32 = @intCast(size.width);
        const height: i32 = @intCast(size.height);
        return pool.createBuffer(0, width, height, width * pixel_bytes, .argb8888);
    }

    /// Row after row: blue, green, red and alpha.
    pub fn pixels(image: *const LentImage) []u32 {
        return std.mem.bytesAsSlice(u32, image.bytes);
    }

    /// Nobody writes in it from here on.
    pub fn close(image: *LentImage) void {
        if (image.bytes.len > 0) std.posix.munmap(image.bytes);
        image.bytes = &.{};
    }

    pub fn deinit(image: *LentImage) void {
        image.close();
        image.buffer.destroy();
        image.* = undefined;
    }
};
