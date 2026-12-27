//! Reads the pictures without loss of a WebP file, as RFC 9649 describes them. The transparency of
//! a photo with loss comes in this format too.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const Error = error{ Damaged, NoRoom };

/// Memory that is taken from one end to the other, and given back all together.
pub const Room = struct {
    bytes: []u8,
    used: u64 = 0,

    pub fn take(room: *Room, comptime T: type, count: usize) Error![]T {
        const start = std.mem.alignForward(usize, room.used, @alignOf(T));
        const size = count * @sizeOf(T);
        if (start > room.bytes.len or size > room.bytes.len - start) return error.NoRoom;
        room.used = start + size;
        const words: []align(@alignOf(T)) u8 = @alignCast(room.bytes[start..][0..size]);
        return std.mem.bytesAsSlice(T, words);
    }
};

/// The room starts where this is a multiple.
pub const room_alignment = 8;

pub const Size = struct { width: u32, height: u32 };

const signature = 0x2f;

pub fn read_size(bytes: []const u8) Error!Size {
    if (bytes.len < 5 or bytes[0] != signature) return error.Damaged;
    const word = std.mem.readInt(u32, bytes[1..5], .little);
    if (word >> 29 != 0) return error.Damaged;
    return .{ .width = (word & 0x3fff) + 1, .height = (word >> 14 & 0x3fff) + 1 };
}

/// What reading a picture takes, with its pixels: four bytes each, one for the small pictures that
/// come with it, and the codes. A file of many small textures has a group of them for each one, of
/// about a kilobyte for 256 pixels or more. One with more than that is refused.
pub fn room_size(size: Size) usize {
    const count = @as(usize, size.width) * size.height;
    // Said with its type, because the least of both would be of one where four times does not fit.
    const codes_pixels: usize = @min(count, 1 << 20);
    return count * 4 + count + 128 * 1_024 + 4 * codes_pixels;
}

/// Alpha, red, green and blue of each pixel, from the highest byte to the lowest one. They are at
/// the start of `room`.
pub fn read(bytes: []const u8, room: *Room) Error![]u32 {
    const size = try read_size(bytes);
    return read_stream(bytes[5..], size, room);
}

/// Without the size, which whoever asks knows.
pub fn read_stream(bytes: []const u8, size: Size, room: *Room) Error![]u32 {
    const pixels = try room.take(u32, @as(usize, size.width) * size.height);
    var bits: Bits = .{ .bytes = bytes };
    var transforms: [4]Transform = undefined;
    var count: u32 = 0;
    var width = size.width;
    var seen: u4 = 0;
    while (bits.take(1) == 1) {
        const kind: Transform.Kind = @fromBackingInt(@intCast(bits.take(2)));
        const flag = @as(u4, 1) << @backingInt(kind);
        if (seen & flag != 0) return error.Damaged;
        seen |= flag;
        const transform = &transforms[count];
        count += 1;
        transform.* = .{ .kind = kind, .width = width };
        switch (kind) {
            .predict, .color => {
                transform.shift = @intCast(bits.take(3) + 2);
                transform.columns = parts_of(width, transform.shift);
                const rows = parts_of(size.height, transform.shift);
                transform.data = try room.take(u32, transform.columns * rows);
                const small: Size = .{ .width = transform.columns, .height = rows };
                try read_data(&bits, small, transform.data, room);
            },
            .add_green => {},
            .palette => {
                const colors = bits.take(8) + 1;
                transform.data = try room.take(u32, colors);
                const line: Size = .{ .width = colors, .height = 1 };
                try read_data(&bits, line, transform.data, room);
                for (1..colors) |index| {
                    transform.data[index] = add(transform.data[index], transform.data[index - 1]);
                }
                transform.shift = switch (colors) {
                    1...2 => 3,
                    3...4 => 2,
                    5...16 => 1,
                    else => 0,
                };
                width = parts_of(width, transform.shift);
            },
        }
    }
    const packed_size: Size = .{ .width = width, .height = size.height };
    try read_main(&bits, packed_size, pixels[0 .. @as(usize, width) * size.height], room);
    if (bits.is_over()) return error.Damaged;
    while (count > 0) {
        count -= 1;
        transforms[count].undo(pixels, size.height);
    }
    return pixels;
}

fn parts_of(length: u32, shift: u5) u32 {
    return (length + (@as(u32, 1) << shift) - 1) >> shift;
}

/// From the lowest bit of each byte.
const Bits = struct {
    bytes: []const u8,
    at: u64 = 0,
    held: u64 = 0,
    count: u32 = 0,
    /// How many of the held ones were made up because there were no more.
    missing: u32 = 0,

    fn fill(bits: *Bits) void {
        while (bits.count <= 56) {
            if (bits.at < bits.bytes.len) {
                bits.held |= @as(u64, bits.bytes[bits.at]) << @intCast(bits.count);
                bits.at += 1;
            } else bits.missing += 8;
            bits.count += 8;
        }
    }

    fn take(bits: *Bits, size: u5) u32 {
        if (bits.count < size) bits.fill();
        const value: u32 = @intCast(bits.held & ((@as(u64, 1) << size) - 1));
        bits.drop(size);
        return value;
    }

    fn drop(bits: *Bits, size: u5) void {
        bits.held >>= size;
        bits.count -= size;
    }

    fn is_over(bits: *const Bits) bool {
        return bits.missing > bits.count;
    }
};

const code_size_max = 15;

/// A code whose first bit is the highest one, in a stream that starts with the lowest one. So it is
/// kept turned around.
const Codes = struct {
    /// With the size of the code in its lowest 4 bits. When it is zero the code is longer.
    quick: []u16 = &.{},
    quick_size: u5 = 0,
    /// The ones that are not in `quick`, sorted by their size and then by their number.
    symbols: []u16 = &.{},
    counts: [code_size_max + 1]u16 = @splat(0),
    /// It takes no bits.
    only: ?u16 = null,

    const quick_size_max = 8;

    fn init(sizes: []const u8, room: *Room) Error!Codes {
        var codes: Codes = .{};
        var used: u32 = 0;
        var last: u16 = 0;
        for (sizes, 0..) |size, symbol| if (size > 0) {
            codes.counts[size] += 1;
            used += 1;
            last = @intCast(symbol);
        };
        // One symbol alone, or none at all, says nothing.
        if (used <= 1) {
            codes.only = last;
            return codes;
        }
        var left: i32 = 1;
        var longest: u5 = 0;
        for (codes.counts[1..], 1..) |count, size| {
            left = 2 * left - count;
            if (left < 0) return error.Damaged;
            if (count > 0) longest = @intCast(size);
        }
        // Some bits would mean nothing.
        if (left != 0) return error.Damaged;
        codes.symbols = try room.take(u16, used);
        var places: [code_size_max + 2]u16 = @splat(0);
        for (1..code_size_max + 1) |size| places[size + 1] = places[size] + codes.counts[size];
        for (sizes, 0..) |size, symbol| if (size > 0) {
            codes.symbols[places[size]] = @intCast(symbol);
            places[size] += 1;
        };
        codes.quick_size = @min(longest, quick_size_max);
        codes.quick = try room.take(u16, @as(usize, 1) << codes.quick_size);
        @memset(codes.quick, 0);
        var code: u32 = 0;
        var at: u32 = 0;
        for (1..@as(u32, codes.quick_size) + 1) |size| {
            for (0..codes.counts[size]) |_| {
                const turned = @bitReverse(@as(u16, @intCast(code))) >> @intCast(16 - size);
                var place: usize = turned;
                while (place < codes.quick.len) : (place += @as(usize, 1) << @intCast(size)) {
                    codes.quick[place] = codes.symbols[at] << 4 | @as(u16, @intCast(size));
                }
                code += 1;
                at += 1;
            }
            code <<= 1;
        }
        return codes;
    }

    fn read(codes: *const Codes, bits: *Bits) u16 {
        if (codes.only) |only| return only;
        if (bits.count < code_size_max) bits.fill();
        const mask = (@as(u64, 1) << codes.quick_size) - 1;
        const found = codes.quick[@intCast(bits.held & mask)];
        if (found != 0) {
            bits.drop(@intCast(found & 15));
            return found >> 4;
        }
        // Bit by bit: the codes of a size follow one another.
        var code: u32 = 0;
        var first: u32 = 0;
        var place: u32 = 0;
        for (1..code_size_max + 1) |size| {
            code |= @intCast(bits.held >> @intCast(size - 1) & 1);
            const count = codes.counts[size];
            if (code < first + count) {
                bits.drop(@intCast(size));
                return codes.symbols[place + code - first];
            }
            place += count;
            first = (first + count) << 1;
            code <<= 1;
        }
        // Every row of bits means something, because the code is whole.
        unreachable;
    }
};

const Group = struct { green: Codes, red: Codes, blue: Codes, alpha: Codes, distance: Codes };

const length_codes = 24;
const distance_codes = 40;
const cache_shift_max = 11;
const symbols_max = 256 + length_codes + (1 << cache_shift_max);

/// Which group of codes each square of a picture has. Without `places` all of it is one square.
const Squares = struct {
    places: []u32 = &.{},
    shift: u5 = 0,
    columns: u32 = 0,
    group_count: u32 = 1,

    fn group_at(squares: *const Squares, x: u32, y: u32) u32 {
        if (squares.places.len == 0) return 0;
        return squares.places[(y >> squares.shift) * squares.columns + (x >> squares.shift)];
    }
};

/// The picture itself.
fn read_main(bits: *Bits, size: Size, pixels: []u32, room: *Room) Error!void {
    const cache_shift = try read_cache_shift(bits);
    var squares: Squares = .{};
    if (bits.take(1) == 1) {
        squares.shift = @intCast(bits.take(3) + 2);
        squares.columns = parts_of(size.width, squares.shift);
        const rows = parts_of(size.height, squares.shift);
        squares.places = try room.take(u32, squares.columns * rows);
        const small: Size = .{ .width = squares.columns, .height = rows };
        try read_data(bits, small, squares.places, room);
        for (squares.places) |*place| {
            place.* = place.* >> 8 & 0xffff;
            squares.group_count = @max(squares.group_count, place.* + 1);
        }
    }
    try read_pixels(bits, size, pixels, room, cache_shift, &squares);
}

/// What belongs to a picture comes as a small picture too, with one group of codes.
fn read_data(bits: *Bits, size: Size, pixels: []u32, room: *Room) Error!void {
    const cache_shift = try read_cache_shift(bits);
    try read_pixels(bits, size, pixels, room, cache_shift, &.{});
}

fn read_cache_shift(bits: *Bits) Error!u5 {
    if (bits.take(1) == 0) return 0;
    const shift: u5 = @intCast(bits.take(4));
    if (shift < 1 or shift > cache_shift_max) return error.Damaged;
    return shift;
}

fn read_pixels(
    bits: *Bits,
    size: Size,
    pixels: []u32,
    room: *Room,
    cache_shift: u5,
    squares: *const Squares,
) Error!void {
    assert(pixels.len == @as(usize, size.width) * size.height);
    // The codes are only of this picture, and one may bring four small ones with it.
    const used = room.used;
    defer room.used = used;
    var cache_store: [1 << cache_shift_max]u32 = @splat(0);
    const cache_size = if (cache_shift == 0) 0 else @as(usize, 1) << cache_shift;
    const cache = cache_store[0..cache_size];
    const groups = try room.take(Group, squares.group_count);
    for (groups) |*group| {
        group.green = try read_codes(bits, @intCast(256 + length_codes + cache.len), room);
        group.red = try read_codes(bits, 256, room);
        group.blue = try read_codes(bits, 256, room);
        group.alpha = try read_codes(bits, 256, room);
        group.distance = try read_codes(bits, distance_codes, room);
        if (bits.is_over()) return error.Damaged;
    }
    var reader: Pixels = .{
        .bits = bits,
        .width = size.width,
        .pixels = pixels,
        .cache = cache,
        // Nobody asks for it without one.
        .cache_shift = if (cache.len == 0) 0 else @intCast(@as(u6, 32) - cache_shift),
    };
    var at: usize = 0;
    var x: u32 = 0;
    var y: u32 = 0;
    var group = &groups[squares.group_at(0, 0)];
    const mask = (@as(u32, 1) << squares.shift) - 1;
    while (at < pixels.len) {
        const length = try reader.next(group, at);
        at += length;
        x += length;
        if (x >= size.width) {
            y += x / size.width;
            x %= size.width;
            if (bits.is_over()) return error.Damaged;
            if (at == pixels.len) return;
        } else if (length == 1 and x & mask != 0) continue;
        // It may be another square.
        group = &groups[squares.group_at(x, y)];
    }
}

const Pixels = struct {
    bits: *Bits,
    width: u32,
    pixels: []u32,
    cache: []u32,
    cache_shift: u5,

    /// Returns how many it wrote.
    fn next(reader: *Pixels, group: *const Group, at: usize) Error!u32 {
        const bits = reader.bits;
        const symbol = group.green.read(bits);
        if (symbol < 256) {
            const red: u32 = group.red.read(bits);
            const blue: u32 = group.blue.read(bits);
            const alpha: u32 = group.alpha.read(bits);
            const pixel = alpha << 24 | red << 16 | @as(u32, symbol) << 8 | blue;
            reader.pixels[at] = pixel;
            reader.keep(pixel);
            return 1;
        }
        if (symbol >= 256 + length_codes) {
            const pixel = reader.cache[symbol - 256 - length_codes];
            reader.pixels[at] = pixel;
            // It is there already.
            return 1;
        }
        const length = reader.number(symbol - 256);
        const said = reader.number(group.distance.read(bits));
        const distance = reader.distance_of(said);
        if (distance > at or length > reader.pixels.len - at) return error.Damaged;
        for (at..at + length) |place| {
            const pixel = reader.pixels[place - distance];
            reader.pixels[place] = pixel;
            reader.keep(pixel);
        }
        return length;
    }

    fn keep(reader: *Pixels, pixel: u32) void {
        if (reader.cache.len == 0) return;
        reader.cache[(pixel *% 0x1e35a7bd) >> reader.cache_shift] = pixel;
    }

    /// A length or a distance.
    fn number(reader: *Pixels, code: u32) u32 {
        if (code < 4) return code + 1;
        const extra: u5 = @intCast((code - 2) >> 1);
        return ((2 + (code & 1)) << extra) + reader.bits.take(extra) + 1;
    }

    /// The first ones are the closest pixels, which may be in the rows above.
    fn distance_of(reader: *const Pixels, said: u32) usize {
        if (said > near.len) return said - near.len;
        const place = near[said - 1];
        const distance = @as(i64, place[0]) + @as(i64, place[1]) * reader.width;
        return @intCast(@max(1, distance));
    }
};

/// To the left, and up.
const near = [120][2]i8{
    .{ 0, 1 },  .{ 1, 0 },  .{ 1, 1 },  .{ -1, 1 }, .{ 0, 2 },  .{ 2, 0 },  .{ 1, 2 },  .{ -1, 2 },
    .{ 2, 1 },  .{ -2, 1 }, .{ 2, 2 },  .{ -2, 2 }, .{ 0, 3 },  .{ 3, 0 },  .{ 1, 3 },  .{ -1, 3 },
    .{ 3, 1 },  .{ -3, 1 }, .{ 2, 3 },  .{ -2, 3 }, .{ 3, 2 },  .{ -3, 2 }, .{ 0, 4 },  .{ 4, 0 },
    .{ 1, 4 },  .{ -1, 4 }, .{ 4, 1 },  .{ -4, 1 }, .{ 3, 3 },  .{ -3, 3 }, .{ 2, 4 },  .{ -2, 4 },
    .{ 4, 2 },  .{ -4, 2 }, .{ 0, 5 },  .{ 3, 4 },  .{ -3, 4 }, .{ 4, 3 },  .{ -4, 3 }, .{ 5, 0 },
    .{ 1, 5 },  .{ -1, 5 }, .{ 5, 1 },  .{ -5, 1 }, .{ 2, 5 },  .{ -2, 5 }, .{ 5, 2 },  .{ -5, 2 },
    .{ 4, 4 },  .{ -4, 4 }, .{ 3, 5 },  .{ -3, 5 }, .{ 5, 3 },  .{ -5, 3 }, .{ 0, 6 },  .{ 6, 0 },
    .{ 1, 6 },  .{ -1, 6 }, .{ 6, 1 },  .{ -6, 1 }, .{ 2, 6 },  .{ -2, 6 }, .{ 6, 2 },  .{ -6, 2 },
    .{ 4, 5 },  .{ -4, 5 }, .{ 5, 4 },  .{ -5, 4 }, .{ 3, 6 },  .{ -3, 6 }, .{ 6, 3 },  .{ -6, 3 },
    .{ 0, 7 },  .{ 7, 0 },  .{ 1, 7 },  .{ -1, 7 }, .{ 5, 5 },  .{ -5, 5 }, .{ 7, 1 },  .{ -7, 1 },
    .{ 4, 6 },  .{ -4, 6 }, .{ 6, 4 },  .{ -6, 4 }, .{ 2, 7 },  .{ -2, 7 }, .{ 7, 2 },  .{ -7, 2 },
    .{ 3, 7 },  .{ -3, 7 }, .{ 7, 3 },  .{ -7, 3 }, .{ 5, 6 },  .{ -5, 6 }, .{ 6, 5 },  .{ -6, 5 },
    .{ 8, 0 },  .{ 4, 7 },  .{ -4, 7 }, .{ 7, 4 },  .{ -7, 4 }, .{ 8, 1 },  .{ 8, 2 },  .{ 6, 6 },
    .{ -6, 6 }, .{ 8, 3 },  .{ 5, 7 },  .{ -5, 7 }, .{ 7, 5 },  .{ -7, 5 }, .{ 8, 4 },  .{ 6, 7 },
    .{ -6, 7 }, .{ 7, 6 },  .{ -7, 6 }, .{ 8, 5 },  .{ 7, 7 },  .{ -7, 7 }, .{ 8, 6 },  .{ 8, 7 },
};

/// In which order the sizes of the codes for sizes come.
const size_order = [19]u8{ 17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };

fn read_codes(bits: *Bits, count: u32, room: *Room) Error!Codes {
    var store: [symbols_max]u8 = @splat(0);
    const sizes = store[0..count];
    if (bits.take(1) == 1) {
        const has_two = bits.take(1) == 1;
        const first = bits.take(if (bits.take(1) == 1) 8 else 1);
        if (first >= count) return error.Damaged;
        sizes[first] = 1;
        if (has_two) {
            const second = bits.take(8);
            if (second >= count) return error.Damaged;
            sizes[second] = 1;
        }
        return .init(sizes, room);
    }
    var size_sizes: [size_order.len]u8 = @splat(0);
    const said = bits.take(4) + 4;
    if (said > size_order.len) return error.Damaged;
    for (size_order[0..said]) |place| size_sizes[place] = @intCast(bits.take(3));
    // These are only needed here.
    const used = room.used;
    const size_codes: Codes = try .init(&size_sizes, room);
    var left = count;
    if (bits.take(1) == 1) {
        const width: u5 = @intCast(2 + 2 * bits.take(3));
        left = 2 + bits.take(width);
        if (left > count) return error.Damaged;
    }
    var at: u32 = 0;
    var last: u8 = 8;
    while (at < count and left > 0) : (left -= 1) {
        const symbol = size_codes.read(bits);
        if (symbol < 16) {
            sizes[at] = @intCast(symbol);
            if (symbol > 0) last = @intCast(symbol);
            at += 1;
            continue;
        }
        const repeats = switch (symbol) {
            16 => 3 + bits.take(2),
            17 => 3 + bits.take(3),
            18 => 11 + bits.take(7),
            else => unreachable,
        };
        if (repeats > count - at) return error.Damaged;
        if (symbol == 16) @memset(sizes[at..][0..repeats], last);
        at += repeats;
    }
    room.used = used;
    return .init(sizes, room);
}

/// What was done to the pixels before they were written, so that they take less.
const Transform = struct {
    const Kind = enum(u2) { predict, color, add_green, palette };

    kind: Kind,
    /// Of the picture when it was done.
    width: u32,
    /// How large a square is that shares its data, or how many pixels share one.
    shift: u5 = 0,
    columns: u32 = 0,
    data: []u32 = &.{},

    fn undo(transform: *const Transform, pixels: []u32, height: u32) void {
        const seen = pixels[0 .. @as(usize, transform.width) * height];
        switch (transform.kind) {
            .predict => transform.undo_predict(seen),
            .color => transform.undo_color(seen),
            .add_green => for (seen) |*pixel| {
                const green = pixel.* >> 8 & 0xff;
                pixel.* = add(pixel.*, green << 16 | green);
            },
            .palette => transform.undo_palette(seen, height),
        }
    }

    fn undo_predict(transform: *const Transform, pixels: []u32) void {
        const width = transform.width;
        pixels[0] = add(pixels[0], 0xff00_0000);
        for (1..width) |x| pixels[x] = add(pixels[x], pixels[x - 1]);
        var start: usize = width;
        var y: u32 = 1;
        while (start < pixels.len) : (start += width) {
            const modes = transform.data[(y >> transform.shift) * transform.columns ..];
            // The one after the last of the row above is the first of this one, as the format says.
            const above = pixels[start - width ..][0 .. width + 1];
            const row = pixels[start..][0..width];
            row[0] = add(row[0], above[0]);
            var x: u32 = 1;
            while (x < width) {
                const square = x >> transform.shift;
                const end = @min(width, (square + 1) << transform.shift);
                const mode: u4 = @truncate(modes[square] >> 8);
                switch (mode) {
                    inline else => |known| for (x..end) |at| {
                        const said = predicted(known, row[at - 1], above[at - 1 ..][0..3]);
                        row[at] = add(row[at], said);
                    },
                }
                x = end;
            }
            y += 1;
        }
    }

    fn undo_color(transform: *const Transform, pixels: []u32) void {
        const width = transform.width;
        var start: usize = 0;
        var y: u32 = 0;
        while (start < pixels.len) : (start += width) {
            const row = pixels[start..][0..width];
            const squares = transform.data[(y >> transform.shift) * transform.columns ..];
            var x: u32 = 0;
            while (x < width) {
                const square = x >> transform.shift;
                const end = @min(width, (square + 1) << transform.shift);
                const said = squares[square];
                for (row[x..end]) |*pixel| {
                    const green = pixel.* >> 8;
                    const red = (pixel.* >> 16) +% share(said, green);
                    const blue = pixel.* +% share(said >> 8, green) +% share(said >> 16, red);
                    pixel.* = (pixel.* & 0xff00_ff00) | (red & 0xff) << 16 | (blue & 0xff);
                }
                x = end;
            }
            y += 1;
        }
    }

    /// How much of a channel goes to another one, in parts of 32.
    fn share(said: u32, channel: u32) u32 {
        const part: i32 = @as(i8, @bitCast(@as(u8, @truncate(said))));
        const value: i32 = @as(i8, @bitCast(@as(u8, @truncate(channel))));
        return @bitCast(part * value >> 5);
    }

    /// From the end, because there are more pixels than before and they are in the same place.
    fn undo_palette(transform: *const Transform, pixels: []u32, height: u32) void {
        const width = transform.width;
        const each = @as(u32, 1) << transform.shift;
        const size: u5 = @intCast(@as(u32, 8) >> transform.shift);
        const mask = (@as(u32, 1) << size) - 1;
        const columns = parts_of(width, transform.shift);
        var y = height;
        while (y > 0) {
            y -= 1;
            var column = columns;
            while (column > 0) {
                column -= 1;
                const joined = pixels[@as(usize, y) * columns + column] >> 8 & 0xff;
                const first = column * each;
                const count = @min(each, width - first);
                for (pixels[@as(usize, y) * width + first ..][0..count], 0..) |*pixel, index| {
                    const color = joined >> @intCast(index * size) & mask;
                    pixel.* = if (color < transform.data.len) transform.data[color] else 0;
                }
            }
        }
    }
};

/// Every channel on its own, and around.
fn add(a: u32, b: u32) u32 {
    const high = (a & 0xff00_ff00) +% (b & 0xff00_ff00);
    const low = (a & 0x00ff_00ff) +% (b & 0x00ff_00ff);
    return (high & 0xff00_ff00) | (low & 0x00ff_00ff);
}

fn middle(a: u32, b: u32) u32 {
    // Without the lowest bits of what is different, no channel reaches the next one.
    return (a & b) + (((a ^ b) & 0xfefe_fefe) >> 1);
}

/// From the pixel on the left, and the three above it.
inline fn predicted(comptime mode: u4, left: u32, above: *const [3]u32) u32 {
    const corner = above[0];
    const top = above[1];
    const right = above[2];
    return switch (mode) {
        1 => left,
        2 => top,
        3 => right,
        4 => corner,
        5 => middle(middle(left, right), top),
        6 => middle(left, corner),
        7 => middle(left, top),
        8 => middle(corner, top),
        9 => middle(top, right),
        10 => middle(middle(left, corner), middle(top, right)),
        11 => closest(left, top, corner),
        12 => each_of(left, top, corner, false),
        13 => each_of(middle(left, top), corner, corner, true),
        // The last two mean nothing, and other readers take them for the first one.
        0, 14, 15 => 0xff00_0000,
    };
}

/// The left one or the top one, whichever is closer to following both.
fn closest(left: u32, top: u32, corner: u32) u32 {
    const a: @Vector(4, u8) = @bitCast(left);
    const b: @Vector(4, u8) = @bitCast(top);
    const c: @Vector(4, u8) = @bitCast(corner);
    // How far it is from the left one is how far the top one is from the corner.
    const to_left = @reduce(.Add, @as(@Vector(4, u32), @max(b, c) - @min(b, c)));
    const to_top = @reduce(.Add, @as(@Vector(4, u32), @max(a, c) - @min(a, c)));
    return if (to_left < to_top) left else top;
}

fn each_of(a: u32, b: u32, c: u32, comptime is_half: bool) u32 {
    const x: @Vector(4, i32) = @as(@Vector(4, u8), @bitCast(a));
    const y: @Vector(4, i32) = @as(@Vector(4, u8), @bitCast(b));
    const z: @Vector(4, i32) = @as(@Vector(4, u8), @bitCast(c));
    const sum = if (is_half)
        x + @divTrunc(x - y, @as(@Vector(4, i32), @splat(2)))
    else
        x + y - z;
    const low: @Vector(4, i32) = @splat(0);
    const high: @Vector(4, i32) = @splat(255);
    const bytes: @Vector(4, u8) = @intCast(@min(high, @max(low, sum)));
    return @bitCast(bytes);
}

test "webp: the codes of a small picture leave their room to the one that uses it" {
    var bytes: [4_096]u8 align(room_alignment) = undefined;
    var room: Room = .{ .bytes = &bytes, .used = 24 };
    // Five codes of one letter, which take no bits in the picture.
    var bits: Bits = .{ .bytes = &.{ 0x11, 0x11, 0x11, 0, 0, 0, 0, 0 } };
    var pixels: [6]u32 = undefined;
    const size: Size = .{ .width = 3, .height = 2 };
    try read_pixels(&bits, size, &pixels, &room, 0, &.{});
    try std.testing.expectEqual(24, room.used);
    // Also when they are wrong.
    var short: Bits = .{ .bytes = &.{} };
    try std.testing.expectError(error.Damaged, read_pixels(&short, size, &pixels, &room, 0, &.{}));
    try std.testing.expectEqual(24, room.used);
}

const TestBits = struct {
    bytes: [8_192]u8 = @splat(0),
    count: u32 = 0,

    fn put(bits: *TestBits, value: u32, size: u32) void {
        for (0..size) |index| {
            const bit: u8 = @intCast(value >> @intCast(index) & 1);
            bits.bytes[bits.count / 8] |= bit << @intCast(bits.count % 8);
            bits.count += 1;
        }
    }

    /// A code with one symbol, or with two.
    fn code(bits: *TestBits, symbols: []const u8) void {
        bits.put(1, 1);
        bits.put(@intCast(symbols.len - 1), 1);
        bits.put(1, 1);
        for (symbols) |symbol| bits.put(symbol, 8);
    }
};

/// Of 64 x 64 pixels, without transforms or cache, in squares of four pixels. The first one has the
/// last of `400 + 1` groups or of `1_000 + 1`, and all of them say the same color.
fn write_groups(bits: *TestBits, last: enum { few, many }) void {
    bits.put(0b100, 3);
    bits.put(0, 3);
    bits.put(0, 1);
    const count: u32 = if (last == .few) 401 else 1_001;
    const greens = [_]u8{ 0, @truncate(count - 1) };
    const reds = [_]u8{ 0, @intCast((count - 1) >> 8) };
    for ([_][]const u8{ &greens, &reds, &.{0}, &.{0}, &.{0} }) |symbols| bits.code(symbols);
    for (0..16 * 16) |index| bits.put(if (index == 0) 0b11 else 0, 2);
    for (0..count) |_| for ([_]u8{ 200, 10, 20, 255, 0 }) |symbol| bits.code(&.{symbol});
}

test "webp: a small picture may have hundreds of groups of codes, as libwebp writes them" {
    const size: Size = .{ .width = 64, .height = 64 };
    const allocator = std.testing.allocator;
    const bytes = try allocator.alignedAlloc(u8, .fromByteUnits(room_alignment), room_size(size));
    defer allocator.free(bytes);
    var few: TestBits = .{};
    write_groups(&few, .few);
    var room: Room = .{ .bytes = bytes };
    const pixels = try read_stream(few.bytes[0 .. (few.count + 7) / 8], size, &room);
    for (pixels) |pixel| try std.testing.expectEqual(0xff0a_c814, pixel);
    // No program writes more groups than squares, and there is no end to them.
    var many: TestBits = .{};
    write_groups(&many, .many);
    room = .{ .bytes = bytes };
    const stream = many.bytes[0 .. (many.count + 7) / 8];
    try std.testing.expectError(error.NoRoom, read_stream(stream, size, &room));
    // A large picture is counted in a type that holds its pixels.
    try std.testing.expect(room_size(.{ .width = 1_024, .height = 1_024 }) > 9 << 20);
}

test "webp_lossless: a room is taken to its last byte and no further" {
    var bytes: [16]u8 align(room_alignment) = undefined;
    var room: Room = .{ .bytes = &bytes };
    try std.testing.expectEqual(1, (try room.take(u8, 1)).len);
    // It starts where a number of that size may be.
    try std.testing.expectEqual(3, (try room.take(u32, 3)).len);
    try std.testing.expectError(error.NoRoom, room.take(u8, 1));
    try std.testing.expectEqual(0, (try room.take(u8, 0)).len);
}
