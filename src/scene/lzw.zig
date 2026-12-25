//! The table of codes of LZW, which a GIF and a TIFF make in the same way while they are read. How
//! its bits are put together, and when a code takes one more, is of each reader.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const codes_max = 4_096;
pub const Error = error{Damaged};

/// How many bytes of a code are written at once.
const part_size = 8;

/// The last bytes of what a code says, up to eight, and the code that says all those before them.
const Entry = struct {
    /// The first one in the lowest bits.
    part: u64,
    before: u16,
    /// Of everything that it says.
    length: u16,
    first: u8,
};

pub const Table = struct {
    entries: [codes_max]Entry,
    /// The code that starts again. The one after it is the end, and those before it are one byte
    /// each.
    clear: u16,
    /// The one that is made next.
    next: u16,
    last: ?u16,

    pub fn start(table: *Table, clear: u16) void {
        assert(clear + 2 < codes_max and clear <= 256);
        for (table.entries[0..clear], 0..) |*entry, byte| {
            entry.* = .{ .part = byte, .before = 0, .length = 1, .first = @intCast(byte) };
        }
        table.clear = clear;
        table.next = clear + 2;
        table.last = null;
    }

    /// Whether the code that was just read says something, and if it made a new one.
    pub fn follow(table: *Table, code: u16) Error!enum { cleared, said, made } {
        if (code == table.clear) {
            table.next = table.clear + 2;
            table.last = null;
            return .cleared;
        }
        // The end, before there is all that there should be.
        if (code == table.clear + 1) return error.Damaged;
        const last = table.last orelse {
            if (code > table.clear) return error.Damaged;
            table.last = code;
            return .said;
        };
        const next = table.next;
        // The one that is about to be made is allowed: it starts and ends with the same byte.
        if (code > next or (code == next and next == codes_max)) return error.Damaged;
        table.last = code;
        if (next == codes_max) return .said;
        const old = table.entries[last];
        const byte: u64 = if (code == next) old.first else table.entries[code].first;
        const inside: u6 = @intCast(old.length % part_size);
        table.entries[next] = .{
            .part = if (inside == 0) byte else old.part | byte << 8 * inside,
            .before = if (inside == 0) last else old.before,
            .length = old.length + 1,
            .first = old.first,
        };
        table.next += 1;
        return .made;
    }

    pub fn length_of(table: *const Table, code: u16) u16 {
        return table.entries[code].length;
    }

    /// At the start of `out`, as much as fits. Returns how much it was. What comes after it may
    /// change too, so it is written in order.
    pub fn write(table: *const Table, code: u16, out: []u8) u16 {
        const length = table.entries[code].length;
        var from = code;
        var at: usize = (length - 1) / part_size * part_size;
        while (true) {
            const entry = &table.entries[from];
            if (at < out.len) {
                var bytes: [part_size]u8 = undefined;
                std.mem.writeInt(u64, &bytes, entry.part, .little);
                const place = out[at..];
                if (place.len >= part_size) {
                    place[0..part_size].* = bytes;
                } else @memcpy(place, bytes[0..place.len]);
            }
            if (at == 0) return @intCast(@min(length, out.len));
            at -= part_size;
            from = entry.before;
        }
    }
};

/// What was said is kept whole, and a code is a piece of it. That is what the format says, and the
/// table has to say the same.
const TestSaid = struct {
    bytes: std.ArrayList(u8) = .empty,
    starts: [codes_max]u32 = undefined,
    lengths: [codes_max]u32 = undefined,

    fn say(said: *TestSaid, code: u16) !void {
        for (0..said.lengths[code]) |index| {
            const byte = said.bytes.items[said.starts[code] + index];
            try said.bytes.append(std.testing.allocator, byte);
        }
    }
};

test "lzw: a code says what it said when it was made, and is written in parts of eight" {
    var prng: stdx.Prng = .init(276);
    var longest: u32 = 0;
    var full_count: u32 = 0;
    for (0..40) |round| {
        const clear = @as(u16, 1) << @intCast(prng.between(2, 8));
        var said: TestSaid = .{};
        defer said.bytes.deinit(std.testing.allocator);
        var table: Table = undefined;
        table.start(clear);
        // How often the code is the one that is about to be made, which is how they grow.
        const growing = if (round % 4 == 0) 100 else prng.below(100);
        var last: ?[2]u32 = null;
        for (0..6_000) |_| {
            const next = table.next;
            if (prng.below(5_000) == 0) {
                try std.testing.expectEqual(.cleared, try table.follow(clear));
                last = null;
                continue;
            }
            var code: u16 = @intCast(prng.below(clear));
            if (last != null and next < codes_max and prng.chance(growing)) code = next;
            if (last != null and next > clear + 2 and code < clear and prng.chance(50)) {
                code = @intCast(prng.between(clear + 2, next - 1));
            }
            const start: u32 = @intCast(said.bytes.items.len);
            const is_made = try table.follow(code) == .made;
            try std.testing.expectEqual(last != null and next < codes_max, is_made);
            if (is_made) {
                said.starts[next], said.lengths[next] = .{ last.?[0], last.?[1] + 1 };
            }
            if (code < clear) {
                try said.bytes.append(std.testing.allocator, @intCast(code));
            } else try said.say(code);
            const expected = said.bytes.items[start..];
            last = .{ start, @intCast(expected.len) };
            longest = @max(longest, @as(u32, @intCast(expected.len)));
            full_count += @intFromBool(next == codes_max);

            var out: [codes_max + 8]u8 = undefined;
            try std.testing.expectEqual(expected.len, table.length_of(code));
            try std.testing.expectEqual(expected.len, table.write(code, &out));
            try std.testing.expectEqualSlices(u8, expected, out[0..expected.len]);
            // One that does not fit is cut, and nothing is written after the end.
            const less = prng.below(@intCast(expected.len + 1));
            @memset(out[0 .. less + 1], 77);
            try std.testing.expectEqual(less, table.write(code, out[0..less]));
            try std.testing.expectEqualSlices(u8, expected[0..less], out[0..less]);
            try std.testing.expectEqual(77, out[less]);

            var parts: usize = 1;
            var from = code;
            while (table.entries[from].length > part_size) : (parts += 1) {
                from = table.entries[from].before;
            }
            try std.testing.expectEqual((expected.len + 7) / 8, parts);
        }
    }
    try std.testing.expect(longest > 3_000 and full_count > 1_000);
}

test "lzw: a code that nobody made is refused, also when no more of them fit" {
    var table: Table = undefined;
    table.start(4);
    // The first one is a byte. There is nothing yet to make another one from.
    for ([_]u16{ 5, 6, 7, codes_max }) |code| {
        try std.testing.expectError(error.Damaged, table.follow(code));
    }
    try std.testing.expectEqual(.said, try table.follow(3));
    for ([_]u16{ 5, 7, codes_max }) |code| {
        try std.testing.expectError(error.Damaged, table.follow(code));
    }
    for (6..codes_max) |code| try std.testing.expectEqual(.made, try table.follow(@intCast(code)));
    try std.testing.expectEqual(codes_max - 5, table.length_of(codes_max - 1));
    try std.testing.expectError(error.Damaged, table.follow(codes_max));
    try std.testing.expectEqual(.said, try table.follow(codes_max - 1));
    try std.testing.expectEqual(.cleared, try table.follow(4));
    try std.testing.expectError(error.Damaged, table.follow(6));
}
