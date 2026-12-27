//! Reads the pictures with loss of a WebP file: one key frame of VP8, as RFC 6386 describes it.
//!
//! Each square of 16 pixels is guessed from the ones above it and on its left, and the file says
//! what to add. In the end the edges between blocks are made smooth. That is only done when every
//! square is ready, because the guesses are made from what was there before.

const std = @import("std");
const stdx = @import("stdx");
const tables = @import("webp_tables.zig");
const lossless = @import("webp_lossless.zig");
const assert = stdx.assert;

pub const Error = lossless.Error;
pub const Room = lossless.Room;
pub const Size = lossless.Size;

pub fn read_size(bytes: []const u8) Error!Size {
    if (bytes.len < 10) return error.Damaged;
    // A frame that is not a key one needs others, and a picture has only one.
    if (bytes[0] & 1 != 0) return error.Damaged;
    if (!std.mem.eql(u8, bytes[3..6], "\x9d\x01\x2a")) return error.Damaged;
    const size: Size = .{
        .width = std.mem.readInt(u16, bytes[6..8], .little) & 0x3fff,
        .height = std.mem.readInt(u16, bytes[8..10], .little) & 0x3fff,
    };
    if (size.width == 0 or size.height == 0) return error.Damaged;
    return size;
}

/// The light of every pixel, and two colors for every four of them.
pub const Planes = struct {
    light: []u8,
    blue: []u8,
    red: []u8,
    /// From one row to the next. They have whole squares, and more than what is seen.
    light_stride: u32,
    color_stride: u32,
};

pub fn room_size(size: Size) usize {
    const squares = @as(usize, squares_in(size.width)) * squares_in(size.height);
    return squares * (256 + 128 + @sizeOf(Square)) +
        squares_in(size.width) * @sizeOf(Above) + 4 * lossless.room_alignment;
}

fn squares_in(length: u32) u32 {
    return (length + 15) / 16;
}

/// What the last pass needs to know of a square.
const Square = packed struct(u8) {
    level: u6,
    /// Its small blocks have edges too.
    has_inner_edges: bool,
    _: u1 = 0,
};

/// What is known of the squares above the ones that are read now.
const Above = struct {
    modes: [4]SmallMode = @splat(.average),
    /// Whether there was something in the last blocks of each kind: four of light, two of each
    /// color and the one of the averages.
    has_light: [4]bool = @splat(false),
    has_blue: [2]bool = @splat(false),
    has_red: [2]bool = @splat(false),
    has_averages: bool = false,
};

const Mode = enum { average, down, across, motion, small };

const SmallMode = enum(u4) {
    average,
    motion,
    down,
    across,
    left_down,
    right_down,
    down_right,
    down_left,
    across_down,
    across_up,
};

pub fn read(bytes: []const u8, room: *Room) Error!Planes {
    const size = try read_size(bytes);
    var decoder: Decoder = .{
        .columns = squares_in(size.width),
        .rows = squares_in(size.height),
        .planes = undefined,
        .squares = undefined,
        .above = undefined,
    };
    const count = @as(usize, decoder.columns) * decoder.rows;
    decoder.planes = .{
        .light = try room.take(u8, count * 256),
        .blue = try room.take(u8, count * 64),
        .red = try room.take(u8, count * 64),
        .light_stride = decoder.columns * 16,
        .color_stride = decoder.columns * 8,
    };
    decoder.squares = try room.take(Square, count);
    decoder.above = try room.take(Above, decoder.columns);
    @memset(decoder.above, .{});
    try decoder.run(bytes);
    if (!decoder.is_sharp) decoder.smooth();
    return decoder.planes;
}

/// Reads bits that are not equally probable. The more probable one takes less than one bit.
const Bits = struct {
    bytes: []const u8,
    at: u64 = 0,
    /// The highest 8 of its `count + 8` bits are compared with what each answer takes.
    value: u64 = 0,
    range: u32 = 255,
    count: i32 = -8,
    missing: u32 = 0,

    fn fill(bits: *Bits) void {
        while (bits.count < 40) {
            var byte: u8 = 0;
            if (bits.at < bits.bytes.len) {
                byte = bits.bytes[bits.at];
                bits.at += 1;
            } else bits.missing += 1;
            bits.value = bits.value << 8 | byte;
            bits.count += 8;
        }
    }

    /// `probability` is the one of a false, in parts of 256.
    inline fn read(bits: *Bits, probability: u8) bool {
        if (bits.count < 0) bits.fill();
        const split = 1 + (((bits.range - 1) * probability) >> 8);
        const place = @as(u64, split) << @intCast(bits.count);
        const is_true = bits.value >= place;
        if (is_true) {
            bits.value -= place;
            bits.range -= split;
        } else bits.range = split;
        // Until its highest bit is there again.
        const shift = @clz(@as(u8, @intCast(bits.range)));
        bits.range <<= @intCast(shift);
        bits.count -= shift;
        return is_true;
    }

    fn flag(bits: *Bits) bool {
        return bits.read(128);
    }

    fn number(bits: *Bits, size: u32) u32 {
        var value: u32 = 0;
        for (0..size) |_| value = value << 1 | @intFromBool(bits.flag());
        return value;
    }

    /// Its size, and then its sign.
    fn signed(bits: *Bits, size: u32) i32 {
        const value: i32 = @intCast(bits.number(size));
        return if (bits.flag()) -value else value;
    }

    /// Zero when the file does not say it.
    fn maybe_signed(bits: *Bits, size: u32) i32 {
        return if (bits.flag()) bits.signed(size) else 0;
    }

    /// Whether more bytes were used than there are. The last ones may be missing when they are
    /// zeros.
    fn is_over(bits: *const Bits) bool {
        return @as(i32, @intCast(bits.missing)) * 8 > bits.count + 24;
    }
};

const Steps = struct { light: [2]i32, averages: [2]i32, color: [2]i32 };

const partitions_max = 8;

const Decoder = struct {
    columns: u32,
    rows: u32,
    planes: Planes,
    squares: []Square,
    above: []Above,
    /// The parts of a picture that have something in common. One when the file has none.
    part_probabilities: [3]u8 = @splat(255),
    has_parts: bool = false,
    says_parts: bool = false,
    steps: [4]Steps = undefined,
    levels: [4]i32 = undefined,
    sharpness: u32 = 0,
    is_simple: bool = false,
    is_sharp: bool = false,
    /// What is added to the level of a square of a key frame, and to one with small blocks.
    level_change: i32 = 0,
    level_change_small: i32 = 0,
    coefficients: tables.Coefficients = tables.coefficients,
    skip_probability: ?u8 = null,

    fn run(decoder: *Decoder, bytes: []const u8) Error!void {
        const tag = std.mem.readInt(u24, bytes[0..3], .little);
        const first_size = tag >> 5;
        const rest = bytes[10..];
        if (first_size > rest.len) return error.Damaged;
        var bits: Bits = .{ .bytes = rest[0..first_size] };
        const partition_count = decoder.read_header(&bits);
        var partitions: [partitions_max]Bits = undefined;
        try split(rest[first_size..], partitions[0..partition_count]);
        for (0..decoder.rows) |y| {
            const partition = &partitions[y % partition_count];
            var left: Above = .{};
            for (0..decoder.columns) |x| {
                decoder.read_square(&bits, partition, @intCast(x), @intCast(y), &left);
            }
            if (bits.is_over() or partition.is_over()) return error.Damaged;
        }
    }

    fn split(bytes: []const u8, partitions: []Bits) Error!void {
        const sizes = 3 * (partitions.len - 1);
        if (bytes.len < sizes) return error.Damaged;
        var rest = bytes[sizes..];
        for (partitions[0 .. partitions.len - 1], 0..) |*partition, index| {
            const size = std.mem.readInt(u24, bytes[3 * index ..][0..3], .little);
            if (size > rest.len) return error.Damaged;
            partition.* = .{ .bytes = rest[0..size] };
            rest = rest[size..];
        }
        partitions[partitions.len - 1] = .{ .bytes = rest };
    }

    /// Returns in how many partitions the coefficients are.
    fn read_header(decoder: *Decoder, bits: *Bits) u32 {
        // The colors that the format has, and whether a sum may go out of a byte. It is always
        // looked at.
        _ = bits.number(2);
        var part_steps: [4]i32 = @splat(0);
        var part_levels: [4]i32 = @splat(0);
        var is_absolute = false;
        decoder.has_parts = bits.flag();
        if (decoder.has_parts) {
            decoder.says_parts = bits.flag();
            if (bits.flag()) {
                is_absolute = bits.flag();
                for (&part_steps) |*step| step.* = bits.maybe_signed(7);
                for (&part_levels) |*level| level.* = bits.maybe_signed(6);
            }
            if (decoder.says_parts) for (&decoder.part_probabilities) |*probability| {
                if (bits.flag()) probability.* = @intCast(bits.number(8));
            };
        }
        decoder.is_simple = bits.flag();
        const level: i32 = @intCast(bits.number(6));
        decoder.sharpness = bits.number(3);
        if (bits.flag() and bits.flag()) {
            // For what each square is guessed from, and for how. Only the first of each matters in
            // a key frame.
            for (0..4) |index| {
                const change = bits.maybe_signed(6);
                if (index == 0) decoder.level_change = change;
            }
            for (0..4) |index| {
                const change = bits.maybe_signed(6);
                if (index == 0) decoder.level_change_small = change;
            }
        }
        const partition_count = @as(u32, 1) << @intCast(bits.number(2));
        const step: i32 = @intCast(bits.number(7));
        var changes: [5]i32 = undefined;
        for (&changes) |*change| change.* = bits.maybe_signed(4);
        for (0..4) |part| {
            const kept: i32 = if (is_absolute) 0 else 1;
            const base = if (decoder.has_parts) part_steps[part] + kept * step else step;
            decoder.steps[part] = steps_of(base, changes);
            decoder.levels[part] = if (decoder.has_parts)
                part_levels[part] + kept * level
            else
                level;
        }
        // Then nothing is made smooth, whatever its parts say.
        decoder.is_sharp = level == 0;
        // Whether the next frames start from these probabilities. There are none.
        _ = bits.flag();
        for (&decoder.coefficients, &tables.unchanged) |*band, *unchanged| {
            for (band, unchanged) |*context, *each| for (context, each) |*probability, same| {
                if (bits.read(same)) probability.* = @intCast(bits.number(8));
            };
        }
        if (bits.flag()) decoder.skip_probability = @intCast(bits.number(8));
        return partition_count;
    }

    fn steps_of(base: i32, changes: [5]i32) Steps {
        const averages = @divFloor(step_of(&tables.other_steps, base + changes[2]) * 155, 100);
        return .{
            .light = .{
                step_of(&tables.average_steps, base + changes[0]),
                step_of(&tables.other_steps, base),
            },
            .averages = .{
                2 * step_of(&tables.average_steps, base + changes[1]),
                @max(8, averages),
            },
            .color = .{
                @min(132, step_of(&tables.average_steps, base + changes[3])),
                step_of(&tables.other_steps, base + changes[4]),
            },
        };
    }

    fn step_of(table: *const [128]u16, index: i32) i32 {
        return table[@intCast(std.math.clamp(index, 0, 127))];
    }

    fn read_square(
        decoder: *Decoder,
        bits: *Bits,
        partition: *Bits,
        x: u32,
        y: u32,
        left: *Above,
    ) void {
        const above = &decoder.above[x];
        var part: u32 = 0;
        if (decoder.says_parts) {
            const probabilities = &decoder.part_probabilities;
            part = if (bits.read(probabilities[0]))
                2 + @as(u32, @intFromBool(bits.read(probabilities[2])))
            else
                @intFromBool(bits.read(probabilities[1]));
        }
        var is_empty = false;
        if (decoder.skip_probability) |probability| is_empty = bits.read(probability);
        var small: [16]SmallMode = undefined;
        const mode = read_mode(bits, above, left, &small);
        const color_mode = read_color_mode(bits);

        var blocks: [24][16]i16 = @splat(@splat(0));
        const has_averages = mode != .small;
        if (is_empty) {
            above.has_light = @splat(false);
            above.has_blue = @splat(false);
            above.has_red = @splat(false);
            left.has_light = @splat(false);
            left.has_blue = @splat(false);
            left.has_red = @splat(false);
            if (has_averages) {
                above.has_averages = false;
                left.has_averages = false;
            }
        } else {
            const steps = &decoder.steps[part];
            is_empty = !decoder.read_blocks(partition, steps, above, left, has_averages, &blocks);
        }
        decoder.rebuild(x, y, mode, &small, color_mode, &blocks);

        var level = decoder.levels[part] + decoder.level_change;
        if (mode == .small) level += decoder.level_change_small;
        decoder.squares[y * decoder.columns + x] = .{
            .level = @intCast(std.math.clamp(level, 0, 63)),
            .has_inner_edges = mode == .small or !is_empty,
        };
    }

    fn read_mode(bits: *Bits, above: *Above, left: *Above, small: *[16]SmallMode) Mode {
        if (bits.read(145)) {
            const mode: Mode = if (bits.read(156))
                (if (bits.read(128)) .motion else .across)
            else
                (if (bits.read(163)) .down else .average);
            // The small blocks next to it take it as the same one of them.
            const same: SmallMode = switch (mode) {
                .average => .average,
                .down => .down,
                .across => .across,
                .motion => .motion,
                .small => unreachable,
            };
            above.modes = @splat(same);
            left.modes = @splat(same);
            return mode;
        }
        for (0..4) |row| for (0..4) |column| {
            const up = @backingInt(above.modes[column]);
            const before = @backingInt(left.modes[row]);
            const mode = read_small_mode(bits, &tables.modes[up][before]);
            small[row * 4 + column] = mode;
            above.modes[column] = mode;
            left.modes[row] = mode;
        };
        return .small;
    }

    fn read_small_mode(bits: *Bits, said: *const [9]u8) SmallMode {
        if (!bits.read(said[0])) return .average;
        if (!bits.read(said[1])) return .motion;
        if (!bits.read(said[2])) return .down;
        if (!bits.read(said[3])) {
            if (!bits.read(said[4])) return .across;
            return if (bits.read(said[5])) .down_right else .right_down;
        }
        if (!bits.read(said[6])) return .left_down;
        if (!bits.read(said[7])) return .down_left;
        return if (bits.read(said[8])) .across_up else .across_down;
    }

    fn read_color_mode(bits: *Bits) Mode {
        if (!bits.read(142)) return .average;
        if (!bits.read(114)) return .down;
        return if (bits.read(183)) .motion else .across;
    }

    /// Returns whether there is something in any of them.
    fn read_blocks(
        decoder: *const Decoder,
        bits: *Bits,
        steps: *const Steps,
        above: *Above,
        left: *Above,
        has_averages: bool,
        blocks: *[24][16]i16,
    ) bool {
        var has_any = false;
        var first: u32 = 0;
        var kind: u32 = 3;
        if (has_averages) {
            var averages: [16]i16 = @splat(0);
            const has = decoder.read_block(
                bits,
                1,
                near_count(above.has_averages, left.has_averages),
                0,
                steps.averages,
                &averages,
            );
            above.has_averages = has;
            left.has_averages = has;
            has_any = has;
            if (has) spread(&averages, blocks);
            first = 1;
            kind = 0;
        }
        for (0..4) |row| for (0..4) |column| {
            const context = near_count(above.has_light[column], left.has_light[row]);
            const block = &blocks[row * 4 + column];
            const has = decoder.read_block(bits, kind, context, first, steps.light, block);
            above.has_light[column] = has;
            left.has_light[row] = has;
            has_any = has_any or has;
        };
        for ([_][2]*[2]bool{
            .{ &above.has_blue, &left.has_blue },
            .{ &above.has_red, &left.has_red },
        }, [_]u32{ 16, 20 }) |near, start| {
            for (0..2) |row| for (0..2) |column| {
                const context = near_count(near[0][column], near[1][row]);
                const block = &blocks[start + row * 2 + column];
                const has = decoder.read_block(bits, 2, context, 0, steps.color, block);
                near[0][column] = has;
                near[1][row] = has;
                has_any = has_any or has;
            };
        }
        return has_any;
    }

    fn near_count(a: bool, b: bool) u32 {
        return @as(u32, @intFromBool(a)) + @intFromBool(b);
    }

    /// Returns whether the file says something of it after `first`.
    fn read_block(
        decoder: *const Decoder,
        bits: *Bits,
        kind: u32,
        context: u32,
        first: u32,
        steps: [2]i32,
        block: *[16]i16,
    ) bool {
        const all = decoder.coefficients[kind * tables.bands ..][0..tables.bands];
        var place = first;
        var said = &all[band_of[place]][context];
        while (place < 16) {
            if (!bits.read(said[0])) return place > first;
            while (!bits.read(said[1])) {
                place += 1;
                if (place == 16) return true;
                said = &all[band_of[place]][0];
            }
            var value: i32 = 1;
            if (bits.read(said[2])) value = read_large(bits, said);
            const next: u32 = if (value == 1) 1 else 2;
            if (bits.flag()) value = -value;
            const step = steps[@intFromBool(place > 0)];
            block[zigzag[place]] = @truncate(value * step);
            place += 1;
            if (place < 16) said = &all[band_of[place]][next];
        }
        return true;
    }

    /// Two or more.
    fn read_large(bits: *Bits, said: *const [tables.steps]u8) i32 {
        if (!bits.read(said[3])) {
            if (!bits.read(said[4])) return 2;
            return if (bits.read(said[5])) 4 else 3;
        }
        if (!bits.read(said[6])) {
            if (!bits.read(said[7])) return 5 + read_more(bits, &.{159});
            return 7 + read_more(bits, &.{ 165, 145 });
        }
        if (!bits.read(said[8])) {
            if (!bits.read(said[9])) return 11 + read_more(bits, &.{ 173, 148, 140 });
            return 19 + read_more(bits, &.{ 176, 155, 140, 135 });
        }
        if (!bits.read(said[10])) return 35 + read_more(bits, &.{ 180, 157, 141, 134, 130 });
        return 67 + read_more(bits, &.{ 254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129 });
    }

    fn read_more(bits: *Bits, probabilities: []const u8) i32 {
        var value: i32 = 0;
        for (probabilities) |each| value = value << 1 | @intFromBool(bits.read(each));
        return value;
    }

    /// The guess of every block, and what the file adds to it.
    fn rebuild(
        decoder: *Decoder,
        x: u32,
        y: u32,
        mode: Mode,
        small: *const [16]SmallMode,
        color_mode: Mode,
        blocks: *const [24][16]i16,
    ) void {
        const planes = &decoder.planes;
        const light: Place = .{
            .plane = planes.light,
            .stride = planes.light_stride,
            .x = x * 16,
            .y = y * 16,
        };
        if (mode == .small) {
            const extra = decoder.above_right(x, y);
            for (small, blocks[0..16], 0..) |each, *block, index| {
                const place = light.moved(@intCast(index % 4 * 4), @intCast(index / 4 * 4));
                guess_small(place, each, if (index % 4 == 3) extra else null);
                add_block(place, block);
            }
        } else {
            guess(16, light, mode);
            for (blocks[0..16], 0..) |*block, index| {
                add_block(light.moved(@intCast(index % 4 * 4), @intCast(index / 4 * 4)), block);
            }
        }
        for ([_][]u8{ planes.blue, planes.red }, 0..) |plane, which| {
            const color: Place = .{
                .plane = plane,
                .stride = planes.color_stride,
                .x = x * 8,
                .y = y * 8,
            };
            guess(8, color, color_mode);
            for (blocks[16 + 4 * which ..][0..4], 0..) |*block, index| {
                add_block(color.moved(@intCast(index % 2 * 4), @intCast(index / 2 * 4)), block);
            }
        }
    }

    /// The four pixels after the ones above a square. Every small block on its right side uses
    /// them, because the ones that are really there are not known yet.
    fn above_right(decoder: *const Decoder, x: u32, y: u32) [4]u8 {
        if (y == 0) return @splat(127);
        const stride = decoder.planes.light_stride;
        const row = decoder.planes.light[(y * 16 - 1) * stride ..][0..stride];
        if (x + 1 < decoder.columns) return row[(x + 1) * 16 ..][0..4].*;
        // There is nothing there. It is not said what other programs do: they repeat the last one.
        return @splat(row[x * 16 + 15]);
    }

    /// Goes over every edge between two blocks, in the same order as they were read.
    fn smooth(decoder: *const Decoder) void {
        const planes = &decoder.planes;
        for (0..decoder.rows) |y| for (0..decoder.columns) |x| {
            const square = decoder.squares[y * decoder.columns + x];
            if (square.level == 0) continue;
            const edge: Edge = .of(square.level, decoder.sharpness);
            const light_at = y * 16 * planes.light_stride + x * 16;
            const color_at = y * 8 * planes.color_stride + x * 8;
            const all = [_]struct { []u8, u64, u32, u32 }{
                .{ planes.light, light_at, planes.light_stride, 16 },
                .{ planes.blue, color_at, planes.color_stride, 8 },
                .{ planes.red, color_at, planes.color_stride, 8 },
            };
            const seen = if (decoder.is_simple) all[0..1] else all[0..3];
            for (seen) |each| {
                const plane, const at, const stride, const side = each;
                // Across first, and then down.
                for ([_][2]u32{ .{ 1, stride }, .{ stride, 1 } }, [_]usize{ x, y }) |ways, from| {
                    var spot: Edge.Spot = .{ .plane = plane, .at = at, .ways = ways };
                    if (from > 0) edge.smooth(true, spot, side, decoder.is_simple);
                    if (!square.has_inner_edges) continue;
                    for (1..side / 4) |_| {
                        spot.at += 4 * ways[0];
                        edge.smooth(false, spot, side, decoder.is_simple);
                    }
                }
            }
        };
    }
};

const zigzag = [16]u8{ 0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15 };
const band_of = [16]u8{ 0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7 };

/// The averages of the 16 blocks of light come as a block of their own.
fn spread(averages: *const [16]i16, blocks: *[24][16]i16) void {
    var middle: [16]i32 = undefined;
    for (0..4) |column| {
        const a = @as(i32, averages[column]) + averages[12 + column];
        const b = @as(i32, averages[4 + column]) + averages[8 + column];
        const c = @as(i32, averages[4 + column]) - averages[8 + column];
        const d = @as(i32, averages[column]) - averages[12 + column];
        middle[column] = a + b;
        middle[4 + column] = c + d;
        middle[8 + column] = a - b;
        middle[12 + column] = d - c;
    }
    for (0..4) |row| {
        const line = middle[row * 4 ..][0..4];
        const a = line[0] + line[3];
        const b = line[1] + line[2];
        const c = line[1] - line[2];
        const d = line[0] - line[3];
        for ([4]i32{ a + b, c + d, a - b, d - c }, 0..) |sum, column| {
            blocks[row * 4 + column][0] = @truncate((sum + 3) >> 3);
        }
    }
}

/// A corner of a block.
const Place = struct {
    plane: []u8,
    stride: u32,
    x: u32,
    y: u32,

    fn moved(place: Place, x: u32, y: u32) Place {
        var result = place;
        result.x += x;
        result.y += y;
        return result;
    }

    fn row(place: *const Place, down: u32, comptime side: u32) *[side]u8 {
        return place.plane[@as(usize, place.y + down) * place.stride + place.x ..][0..side];
    }

    /// The ones above it. Out of the picture there is always the same gray.
    fn above(place: *const Place, comptime side: u32) [side]u8 {
        if (place.y == 0) return @splat(127);
        return place.plane[@as(usize, place.y - 1) * place.stride + place.x ..][0..side].*;
    }

    fn left(place: *const Place, comptime side: u32) [side]u8 {
        if (place.x == 0) return @splat(129);
        var result: [side]u8 = undefined;
        for (&result, 0..) |*pixel, down| {
            pixel.* = place.plane[(place.y + down) * place.stride + place.x - 1];
        }
        return result;
    }

    fn corner(place: *const Place) u8 {
        if (place.y == 0) return 127;
        if (place.x == 0) return 129;
        return place.plane[@as(usize, place.y - 1) * place.stride + place.x - 1];
    }
};

fn guess(comptime side: u32, place: Place, mode: Mode) void {
    const above = place.above(side);
    const left = place.left(side);
    switch (mode) {
        .average => {
            // What is out of the picture does not count.
            var sum: u32 = 0;
            var count: u32 = 0;
            if (place.y > 0) {
                for (above) |pixel| sum += pixel;
                count += side;
            }
            if (place.x > 0) {
                for (left) |pixel| sum += pixel;
                count += side;
            }
            const pixel: u8 = if (count == 0) 128 else @intCast((sum + count / 2) / count);
            for (0..side) |down| @memset(place.row(@intCast(down), side), pixel);
        },
        .down => for (0..side) |down| {
            place.row(@intCast(down), side).* = above;
        },
        .across => for (0..side) |down| {
            @memset(place.row(@intCast(down), side), left[down]);
        },
        .motion => follow(side, place, &above, &left),
        .small => unreachable,
    }
}

/// Changes to the side as the row above does, and down as the column on the left does.
fn follow(comptime side: u32, place: Place, above: *const [side]u8, left: *const [side]u8) void {
    const Row = @Vector(side, i16);
    const corner: Row = @splat(place.corner());
    const changes = @as(Row, @as(@Vector(side, u8), above.*)) - corner;
    for (0..side) |down| {
        const sum = changes + @as(Row, @splat(left[down]));
        place.row(@intCast(down), side).* = bytes_of(side, sum);
    }
}

fn bytes_of(comptime side: u32, values: @Vector(side, i16)) [side]u8 {
    const low: @Vector(side, i16) = @splat(0);
    const high: @Vector(side, i16) = @splat(255);
    const bytes: @Vector(side, u8) = @intCast(@min(high, @max(low, values)));
    return bytes;
}

fn guess_small(place: Place, mode: SmallMode, extra: ?[4]u8) void {
    const left = place.left(4);
    // From the lowest one on the left, up to the corner, and then along the row above.
    var edge: [13]u8 = undefined;
    for (left, 0..) |pixel, down| edge[3 - down] = pixel;
    edge[4] = place.corner();
    edge[5..9].* = place.above(4);
    edge[9..13].* = extra orelse place.moved(4, 0).above(4);
    const above = edge[5..13];
    var out: [4][4]u8 = undefined;
    switch (mode) {
        .average => {
            var sum: u32 = 4;
            for (left, above[0..4]) |a, b| sum += @as(u32, a) + b;
            out = @splat(@splat(@intCast(sum >> 3)));
        },
        .motion => return follow(4, place, above[0..4], &left),
        .down => out = @splat(.{
            three(&edge, 5), three(&edge, 6), three(&edge, 7), three(&edge, 8),
        }),
        .across => {
            for (0..3) |down| out[down] = @splat(three(&edge, 3 - down));
            out[3] = @splat(mean3(left[2], left[3], left[3]));
        },
        .left_down => for (&out, 0..) |*row, y| for (row, 0..) |*pixel, x| {
            const at = 6 + x + y;
            pixel.* = if (at < 12) three(&edge, at) else mean3(edge[11], edge[12], edge[12]);
        },
        .right_down => for (&out, 0..) |*row, y| for (row, 0..) |*pixel, x| {
            pixel.* = three(&edge, 4 + x - y);
        },
        .down_right, .down_left, .across_down, .across_up => out = steep(&edge, mode),
    }
    for (out, 0..) |row, down| place.row(@intCast(down), 4).* = row;
}

/// Along lines that go two pixels one way for each one of the other.
fn steep(edge: *const [13]u8, mode: SmallMode) [4][4]u8 {
    var out: [4][4]u8 = undefined;
    switch (mode) {
        .down_right => {
            out[3][0] = three(edge, 2);
            out[2][0] = three(edge, 3);
            for (0..4) |x| {
                out[1][x] = three(edge, 4 + x);
                out[0][x] = two(edge, 4 + x);
            }
            out[3][1..4].* = out[1][0..3].*;
            out[2][1..4].* = out[0][0..3].*;
        },
        .down_left => {
            for (0..4) |x| {
                out[0][x] = two(edge, 5 + x);
                out[1][x] = three(edge, 6 + x);
            }
            out[2][0..3].* = out[0][1..4].*;
            out[3][0..3].* = out[1][1..4].*;
            // These two do not follow the others.
            out[2][3] = three(edge, 10);
            out[3][3] = three(edge, 11);
        },
        .across_down => {
            for (0..4) |down| {
                const at = 3 - down;
                out[down][0] = two(edge, at);
                out[down][1] = three(edge, at + 1);
            }
            out[0][2] = three(edge, 5);
            out[0][3] = three(edge, 6);
            for (1..4) |down| out[down][2..4].* = out[down - 1][0..2].*;
        },
        .across_up => {
            const left = [4]u8{ edge[3], edge[2], edge[1], edge[0] };
            const last = left[3];
            const line = [10]u8{
                mean2(left[0], left[1]),
                mean3(left[0], left[1], left[2]),
                mean2(left[1], left[2]),
                mean3(left[1], left[2], last),
                mean2(left[2], last),
                mean3(left[2], last, last),
                last,
                last,
                last,
                last,
            };
            for (&out, 0..) |*row, down| row.* = line[2 * down ..][0..4].*;
        },
        else => unreachable,
    }
    return out;
}

fn mean2(a: u8, b: u8) u8 {
    return @intCast((@as(u32, a) + b + 1) >> 1);
}

fn mean3(a: u8, b: u8, c: u8) u8 {
    return @intCast((@as(u32, a) + 2 * @as(u32, b) + c + 2) >> 2);
}

fn two(edge: *const [13]u8, at: usize) u8 {
    return mean2(edge[at], edge[at + 1]);
}

/// Around the one at `at`.
fn three(edge: *const [13]u8, at: usize) u8 {
    return mean3(edge[at - 1], edge[at], edge[at + 1]);
}

/// From how much of each wave there is to what is added to each pixel.
fn add_block(place: Place, block: *const [16]i16) void {
    const Four = @Vector(4, i32);
    if (@reduce(.Or, @as(@Vector(16, i16), block.*)) == 0) return;
    var rows: [4]Four = undefined;
    for (&rows, 0..) |*row, index| row.* = @as(@Vector(4, i16), block[index * 4 ..][0..4].*);
    rows = turned(wave_sums(rows));
    const half: Four = @splat(4);
    const eight: @Vector(4, u5) = @splat(3);
    rows = wave_sums(rows);
    for (&rows) |*row| row.* = (row.* +% half) >> eight;
    rows = turned(rows);
    for (rows, 0..) |row, down| {
        const pixels = place.row(@intCast(down), 4);
        const old: Four = @as(@Vector(4, u8), pixels.*);
        const low: Four = @splat(0);
        const high: Four = @splat(255);
        const new: @Vector(4, u8) = @intCast(@min(high, @max(low, old +% row)));
        pixels.* = new;
    }
}

/// Around, because a damaged file may ask for more than any sum holds.
fn wave_sums(rows: [4]@Vector(4, i32)) [4]@Vector(4, i32) {
    const a = rows[0] +% rows[2];
    const b = rows[0] -% rows[2];
    const c = by_sine(rows[1]) -% by_cosine(rows[3]);
    const d = by_cosine(rows[1]) +% by_sine(rows[3]);
    return .{ a +% d, b +% c, b -% c, a -% d };
}

/// The square root of two by the cosine of an eighth of a turn, and by its sine.
fn by_cosine(values: @Vector(4, i32)) @Vector(4, i32) {
    const sixteen: @Vector(4, u5) = @splat(16);
    return values +% ((values *% @as(@Vector(4, i32), @splat(20_091))) >> sixteen);
}

fn by_sine(values: @Vector(4, i32)) @Vector(4, i32) {
    const sixteen: @Vector(4, u5) = @splat(16);
    return (values *% @as(@Vector(4, i32), @splat(35_468))) >> sixteen;
}

/// Rows become columns, by mixing each one with the one that is two further, two times.
fn turned(rows: [4]@Vector(4, i32)) [4]@Vector(4, i32) {
    const low = @Vector(4, i32){ 0, -1, 1, -2 };
    const high = @Vector(4, i32){ 2, -3, 3, -4 };
    var result = rows;
    inline for (0..2) |_| {
        const before = result;
        inline for (0..2) |index| {
            result[2 * index] = @shuffle(i32, before[index], before[index + 2], low);
            result[2 * index + 1] = @shuffle(i32, before[index], before[index + 2], high);
        }
    }
    return result;
}

/// How different two pixels may be for the edge between them to be one of the format, and not one
/// of the picture.
const Edge = struct {
    outer_limit: u8,
    inner_limit: u8,
    /// Between one pixel and the next on each side.
    flat_limit: u8,
    /// With more than this only the two closest pixels are changed.
    sharp_limit: u8,

    fn of(level: u32, sharpness: u32) Edge {
        var flat = level;
        if (sharpness > 0) {
            flat >>= if (sharpness > 4) 2 else 1;
            flat = @min(flat, 9 - sharpness);
        }
        flat = @max(1, flat);
        return .{
            .outer_limit = @intCast((level + 2) * 2 + flat),
            .inner_limit = @intCast(level * 2 + flat),
            .flat_limit = @intCast(flat),
            .sharp_limit = if (level >= 40) 2 else if (level >= 15) 1 else 0,
        };
    }

    const Spot = struct {
        plane: []u8,
        at: u64,
        /// The steps over the edge and along it.
        ways: [2]u32,
    };

    /// Between two squares, or else between two blocks of one. `side` is how long the edge is.
    fn smooth(edge: Edge, comptime is_outer: bool, spot: Spot, side: u32, is_simple: bool) void {
        switch (side) {
            inline 8, 16 => |count| edge.smooth_all(is_outer, count, spot, is_simple),
            else => unreachable,
        }
    }

    fn smooth_all(
        edge: Edge,
        comptime is_outer: bool,
        comptime side: u32,
        spot: Spot,
        is_simple: bool,
    ) void {
        const All = Lines(side);
        var lines: All = .read(spot);
        var changes = lines.are_soft(if (is_outer) edge.outer_limit else edge.inner_limit);
        if (!is_simple) changes = changes & lines.are_flat(edge.flat_limit);
        if (!@reduce(.Or, changes)) return;
        const all: All.Mask = @splat(true);
        const sharp = if (is_simple) all else lines.are_sharp(edge.sharp_limit);
        if (is_outer) lines.smooth_outer(changes, sharp) else lines.smooth_inner(changes, sharp);
        lines.write(spot);
    }
};

/// All the lines of pixels over an edge that is `side` of them long, at once. Each line has four
/// pixels before the edge and four after it, and `pixels` has the first one of every line, then the
/// second one of every line, and so on.
///
/// The format counts with bytes that have a sign, and what does not fit in them stays at the most
/// that they can say. Here that is what the sums with a `|` do.
fn Lines(comptime side: u32) type {
    return struct {
        const All = @This();
        const Bytes = @Vector(side, u8);
        const Signed = @Vector(side, i8);
        const Wide = @Vector(side, i16);
        const Mask = @Vector(side, bool);
        const Eight = @Vector(8, u8);

        pixels: [8]Bytes,

        fn read(spot: Edge.Spot) All {
            const start = spot.at - 4 * spot.ways[0];
            var lines: All = undefined;
            if (spot.ways[1] == 1) {
                for (&lines.pixels, 0..) |*row, index| {
                    row.* = spot.plane[start + index * spot.ways[0] ..][0..side].*;
                }
                return lines;
            }
            var columns: [8][side]u8 = undefined;
            for (0..side / 8) |part| {
                var rows: [8]Eight = undefined;
                for (&rows, part * 8..) |*row, index| {
                    row.* = spot.plane[start + index * spot.ways[1] ..][0..8].*;
                }
                for (&columns, turned_bytes(rows)) |*column, row| column[part * 8 ..][0..8].* = row;
            }
            for (&lines.pixels, columns) |*row, column| row.* = column;
            return lines;
        }

        fn write(lines: *const All, spot: Edge.Spot) void {
            const start = spot.at - 4 * spot.ways[0];
            if (spot.ways[1] == 1) {
                // The first one and the last one never change.
                for (lines.pixels[1..7], 1..) |row, index| {
                    spot.plane[start + index * spot.ways[0] ..][0..side].* = row;
                }
                return;
            }
            var columns: [8][side]u8 = undefined;
            for (&columns, lines.pixels) |*column, row| column.* = row;
            for (0..side / 8) |part| {
                var rows: [8]Eight = undefined;
                for (&rows, columns) |*row, column| row.* = column[part * 8 ..][0..8].*;
                for (turned_bytes(rows), part * 8..) |row, index| {
                    spot.plane[start + index * spot.ways[1] ..][0..8].* = row;
                }
            }
        }

        fn apart(lines: *const All, a: usize, b: usize) Bytes {
            return @max(lines.pixels[a], lines.pixels[b]) - @min(lines.pixels[a], lines.pixels[b]);
        }

        fn are_soft(lines: *const All, limit: u8) Mask {
            const near = lines.apart(3, 4);
            const far = lines.apart(2, 5) >> @splat(1);
            // No limit is as large as the most of a byte.
            return near +| near +| far <= @as(Bytes, @splat(limit));
        }

        fn are_flat(lines: *const All, limit: u8) Mask {
            var most: Bytes = @splat(0);
            for ([_]usize{ 0, 1, 2, 4, 5, 6 }) |index| {
                most = @max(most, lines.apart(index, index + 1));
            }
            return most <= @as(Bytes, @splat(limit));
        }

        fn are_sharp(lines: *const All, limit: u8) Mask {
            return @max(lines.apart(2, 3), lines.apart(5, 4)) > @as(Bytes, @splat(limit));
        }

        /// As numbers from -128 on.
        fn signed(lines: *const All, index: usize) Signed {
            return @bitCast(lines.pixels[index] ^ @as(Bytes, @splat(128)));
        }

        /// The same amount is more for the ones before the edge and less for the ones after it.
        fn move(lines: *All, before: usize, after: usize, amounts: [2]Signed) void {
            const middle: Bytes = @splat(128);
            const more = lines.signed(before) +| amounts[0];
            const less = lines.signed(after) -| amounts[1];
            lines.pixels[before] = @as(Bytes, @bitCast(more)) ^ middle;
            lines.pixels[after] = @as(Bytes, @bitCast(less)) ^ middle;
        }

        fn only(mask: Mask, values: Signed) Signed {
            return @select(i8, mask, values, @as(Signed, @splat(0)));
        }

        /// How far the two closest pixels of each line are, three times, and what the ones beside
        /// them are apart.
        fn sum_of(lines: *const All, far: Signed) Signed {
            const near = lines.signed(4) -| lines.signed(3);
            return far +| near +| near +| near;
        }

        /// For the pixels before the edge and after it. They add up to the change of both.
        fn halves_of(sum: Signed) [2]Signed {
            const less = sum +| @as(Signed, @splat(3));
            const more = sum +| @as(Signed, @splat(4));
            return .{ less >> @splat(3), more >> @splat(3) };
        }

        fn smooth_outer(lines: *All, changes: Mask, sharp: Mask) void {
            const sum = lines.sum_of(lines.signed(2) -| lines.signed(5));
            const halves = halves_of(only(changes & sharp, sum));
            const wide: Wide = only(changes & ~sharp, sum);
            lines.move(3, 4, halves);
            for ([_]i16{ 27, 18, 9 }, 0..) |weight, index| {
                const amounts = wide * @as(Wide, @splat(weight)) + @as(Wide, @splat(63));
                const amount: Signed = @intCast(amounts >> @splat(7));
                lines.move(3 - index, 4 + index, .{ amount, amount });
            }
        }

        fn smooth_inner(lines: *All, changes: Mask, sharp: Mask) void {
            const far = only(sharp, lines.signed(2) -| lines.signed(5));
            const halves = halves_of(only(changes, lines.sum_of(far)));
            lines.move(3, 4, halves);
            const rounded = halves[1] + @as(Signed, @splat(1));
            const amount = only(~sharp, rounded >> @splat(1));
            lines.move(2, 5, .{ amount, amount });
        }
    };
}

/// Rows become columns, by mixing each one with the one that is four further, three times.
fn turned_bytes(rows: [8]@Vector(8, u8)) [8]@Vector(8, u8) {
    const low = @Vector(8, i32){ 0, -1, 1, -2, 2, -3, 3, -4 };
    const high = @Vector(8, i32){ 4, -5, 5, -6, 6, -7, 7, -8 };
    var result = rows;
    inline for (0..3) |_| {
        const before = result;
        inline for (0..4) |index| {
            result[2 * index] = @shuffle(u8, before[index], before[index + 4], low);
            result[2 * index + 1] = @shuffle(u8, before[index], before[index + 4], high);
        }
    }
    return result;
}

/// Four pixels before an edge and four after it, one by one as the format says it. Only the tests
/// use it.
const Line = struct {
    pixels: [8]i32,

    fn read(plane: []const u8, at: usize, step: u32, is_simple: bool) Line {
        var line: Line = .{ .pixels = @splat(0) };
        const first: usize = if (is_simple) 2 else 0;
        for (first..8 - first) |index| line.pixels[index] = plane[at + index * step - 4 * step];
        return line;
    }

    /// The first one and the last one never change.
    fn write(line: *const Line, plane: []u8, at: usize, step: u32, is_simple: bool) void {
        const first: usize = if (is_simple) 2 else 1;
        for (first..8 - first) |index| {
            plane[at + index * step - 4 * step] = @intCast(line.pixels[index]);
        }
    }

    fn apart(line: *const Line, a: usize, b: usize) i32 {
        return @intCast(@abs(line.pixels[a] - line.pixels[b]));
    }

    fn is_soft(line: *const Line, limit: i32) bool {
        return line.apart(3, 4) * 2 + (line.apart(2, 5) >> 1) <= limit;
    }

    fn is_flat(line: *const Line, limit: i32) bool {
        for ([_]usize{ 0, 1, 2, 4, 5, 6 }) |index| {
            if (line.apart(index, index + 1) > limit) return false;
        }
        return true;
    }

    fn is_sharp(line: *const Line, limit: i32) bool {
        return line.apart(2, 3) > limit or line.apart(5, 4) > limit;
    }

    /// Returns how much was taken from the one after the edge.
    fn change_two(line: *Line, uses_outer: bool) i32 {
        const far = if (uses_outer) small(line.pixels[2] - line.pixels[5]) else 0;
        const sum = small(far + 3 * (line.pixels[4] - line.pixels[3]));
        const after = small(sum + 4) >> 3;
        const before = small(sum + 3) >> 3;
        line.pixels[4] = byte(line.pixels[4] - after);
        line.pixels[3] = byte(line.pixels[3] + before);
        return after;
    }

    fn change_six(line: *Line) void {
        const far = small(line.pixels[2] - line.pixels[5]);
        const sum = small(far + 3 * (line.pixels[4] - line.pixels[3]));
        line.move(3, 4, small((27 * sum + 63) >> 7));
        line.move(2, 5, small((18 * sum + 63) >> 7));
        line.move(1, 6, small((9 * sum + 63) >> 7));
    }

    fn move(line: *Line, before: usize, after: usize, amount: i32) void {
        line.pixels[before] = byte(line.pixels[before] + amount);
        line.pixels[after] = byte(line.pixels[after] - amount);
    }

    /// The format says it with bytes that have a sign.
    fn small(value: i32) i32 {
        return std.math.clamp(value, -128, 127);
    }

    fn byte(value: i32) i32 {
        return std.math.clamp(value, 0, 255);
    }
};

fn smooth_by_line(edge: Edge, is_outer: bool, spot: Edge.Spot, side: u32, is_simple: bool) u32 {
    var kinds: u32 = 0;
    for (0..side) |index| {
        const at = spot.at + index * spot.ways[1];
        var line: Line = .read(spot.plane, at, spot.ways[0], is_simple);
        if (!line.is_soft(if (is_outer) edge.outer_limit else edge.inner_limit)) continue;
        if (!is_simple and !line.is_flat(edge.flat_limit)) continue;
        const is_sharp = is_simple or line.is_sharp(edge.sharp_limit);
        kinds |= if (is_sharp) 1 else 2;
        if (is_outer) {
            if (is_sharp) _ = line.change_two(true) else line.change_six();
        } else {
            const change = line.change_two(is_sharp);
            if (!is_sharp) line.move(2, 5, (change + 1) >> 1);
        }
        line.write(spot.plane, at, spot.ways[0], is_simple);
    }
    return kinds;
}

test "webp_lossy: an edge that is made smooth at once is what each of its lines is" {
    const stride = 40;
    var prng: stdx.Prng = .init(275);
    // Of the changes of the two kinds, how many edges had both, for each case.
    var both_count: [2][2]u32 = @splat(@splat(0));
    for (0..20_000) |round| {
        // From nearly flat to anything, around some gray, so that some are at the ends of a byte.
        const middle: i32 = @intCast(prng.below(256));
        const apart: i32 = @as(i32, 1) << @intCast(prng.below(8));
        var plane: [stride * stride]u8 = undefined;
        for (&plane) |*pixel| {
            const more = @as(i32, @intCast(prng.below(@intCast(2 * apart + 1)))) - apart;
            pixel.* = @intCast(std.math.clamp(middle + more, 0, 255));
        }
        var expected = plane;
        const edge: Edge = .of(prng.between(1, 63), prng.below(8));
        const is_outer = round % 2 == 0;
        const is_simple = round % 8 >= 6;
        const side: u32 = if (prng.chance(50)) 8 else 16;
        const ways: [2]u32 = if (prng.chance(50)) .{ 1, stride } else .{ stride, 1 };
        const at = prng.between(4, 20) * stride + prng.between(4, 20);
        const kinds = smooth_by_line(
            edge,
            is_outer,
            .{ .plane = &expected, .at = at, .ways = ways },
            side,
            is_simple,
        );
        const spot: Edge.Spot = .{ .plane = &plane, .at = at, .ways = ways };
        if (is_outer) {
            edge.smooth(true, spot, side, is_simple);
        } else edge.smooth(false, spot, side, is_simple);
        both_count[@intFromBool(is_outer)][side / 16] += @intFromBool(kinds == 3);
        try std.testing.expectEqualSlices(u8, &expected, &plane);
    }
    for (both_count) |counts| for (counts) |count| try std.testing.expect(count > 100);
}

test "webp_lossy: a part may take all that is left, and no more" {
    // Two parts, and how large the first one is before them.
    for ([_]struct { u8, ?usize }{ .{ 0, 4 }, .{ 3, 1 }, .{ 4, 0 }, .{ 5, null } }) |case| {
        const bytes = [_]u8{ case[0], 0, 0, 1, 2, 3, 4 };
        var parts: [2]Bits = undefined;
        const left = case[1] orelse {
            try std.testing.expectError(error.Damaged, Decoder.split(&bytes, &parts));
            continue;
        };
        try Decoder.split(&bytes, &parts);
        try std.testing.expectEqual(case[0], parts[0].bytes.len);
        try std.testing.expectEqual(left, parts[1].bytes.len);
    }
}
