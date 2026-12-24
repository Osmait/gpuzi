//! What is asked for when a font is looked for and what is found, the same in every system.

const std = @import("std");

pub const Family = struct {
    /// As Fontconfig knows it, such as "Inter" or "sans".
    name: [:0]const u8,
    /// From 100, thin, to 900, black. 400 is the usual one.
    weight: u16 = 400,
    is_italic: bool = false,
    /// The families that go after it, before the ones that the system would choose.
    fallbacks: []const [:0]const u8 = &.{},
};

/// One font of one list.
pub const Candidate = struct { family: u32, position: u32 };

/// The file stays in memory until `FontFinder.deinit`.
pub const FoundFile = struct { bytes: []const u8, index: u32 };

/// The bytes of a file, as the system lends them.
pub const Map = []align(std.heap.page_size_min) const u8;

/// The part of the file that nobody reads takes no memory. An update of the system writes a new
/// file with the same name, and this one stays as it was.
pub fn map_file(path: [*:0]const u8) ?Map {
    const flags: std.c.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true };
    const descriptor = std.c.open(path, flags);
    if (descriptor < 0) return null;
    defer _ = std.c.close(descriptor);
    const size = std.c.lseek(descriptor, 0, std.c.SEEK.END);
    if (size <= 0 or size > std.math.maxInt(u32)) return null;
    return std.posix.mmap(
        null,
        @intCast(size),
        .{ .READ = true },
        .{ .TYPE = .PRIVATE },
        descriptor,
        0,
    ) catch null;
}
