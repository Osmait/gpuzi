//! From a place in the program to the file and the line that it was written in, as Zig finds them
//! for a stack trace. Only for the tools: it reads the program from the disk the first time, and
//! takes memory that nobody reserved.

const std = @import("std");
const stdx = @import("stdx");
const Origin = stdx.Origin;
const assert = stdx.assert;

pub const Place = struct {
    /// As the compiler knew it, which is usually the whole path.
    file: []const u8,
    line: u32,
    /// The function that has it.
    function: []const u8,
};

pub const SourceLines = struct {
    /// What was found, also when it was nothing. The oldest one leaves.
    known: [known_max]Known = @splat(.{}),
    next: u32 = 0,
    bytes: std.heap.ArenaAllocator,
    /// How many were looked for in the program.
    search_count: u64 = 0,

    const known_max = 256;

    const Known = struct { origin: Origin = .unknown, place: ?Place = null };

    pub fn init() SourceLines {
        // Not the allocator of the app. In a debug build that one looks at the stack for each piece
        // of memory, with the same lock that is held while a line is looked for.
        return .{ .bytes = .init(std.heap.page_allocator) };
    }

    pub fn deinit(lines: *SourceLines) void {
        lines.bytes.deinit();
        lines.* = undefined;
    }

    /// Null for a program without debug information. What it returns lasts as long as `lines`.
    pub fn find(lines: *SourceLines, origin: Origin) ?Place {
        if (origin == .unknown) return null;
        for (lines.known) |known| if (known.origin == origin) return known.place;
        const place = lines.search(origin);
        lines.known[lines.next] = .{ .origin = origin, .place = place };
        lines.next = (lines.next + 1) % known_max;
        return place;
    }

    fn search(lines: *SourceLines, origin: Origin) ?Place {
        lines.search_count += 1;
        const info = std.debug.getSelfDebugInfo() catch return null;
        const allocator = lines.bytes.allocator();
        var symbols: std.ArrayList(std.debug.Symbol) = .empty;
        // The call is before the place where it returns.
        const address: usize = @intCast(@backingInt(origin) - 1);
        const io = std.Options.debug_io;
        info.getSymbols(io, allocator, allocator, address, true, &symbols) catch return null;
        // The first one is the innermost, when some functions were put inside of others.
        for (symbols.items) |symbol| {
            const location = symbol.source_location orelse continue;
            return .{
                .file = location.file_name,
                .line = @intCast(location.line),
                .function = symbol.name orelse "",
            };
        }
        return null;
    }
};

/// It writes something, or two calls would be the same one for the compiler.
noinline fn ask(count: *u32) Origin {
    count.* += 1;
    return .of_caller();
}

test "source lines: a call is found in its file and its line, and remembered" {
    // A small program has none.
    if (@import("builtin").strip_debug_info) return;
    var lines: SourceLines = .init();
    defer lines.deinit();
    var count: u32 = 0;
    const here = @src();
    const origin = ask(&count);
    const place = lines.find(origin) orelse return error.NoDebugInformation;
    try std.testing.expect(std.mem.endsWith(u8, place.file, "source_lines.zig"));
    try std.testing.expectEqual(here.line + 1, place.line);
    try std.testing.expectEqual(place.line, lines.find(origin).?.line);
    try std.testing.expectEqual(1, lines.search_count);
    try std.testing.expectEqual(null, lines.find(.unknown));
}

test "source lines: a call in a loop has one line, also when the compiler repeats it" {
    // A small program has none.
    if (@import("builtin").strip_debug_info) return;
    var lines: SourceLines = .init();
    defer lines.deinit();
    var count: u32 = 0;
    const here = @src();
    for (0..3) |_| {
        const place = lines.find(ask(&count)) orelse return error.NoDebugInformation;
        try std.testing.expectEqual(here.line + 2, place.line);
    }
    try std.testing.expectEqual(3, count);
}
