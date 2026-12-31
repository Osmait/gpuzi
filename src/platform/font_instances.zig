//! Which of the named weights of a variable font is the one that is asked for. The libraries that
//! draw letters count them from one, in the order of the table `fvar`, and zero is what the file is
//! without choosing.

const std = @import("std");

/// The one whose weight is the nearest. Of several with it the first, which is the usual one in the
/// other axes. Zero for a font that is not variable, that has no weights, or whose table is wrong,
/// and when the file has that weight without choosing.
pub fn nearest(bytes: []const u8, face: u32, weight: u32) u32 {
    return nearest_to(bytes, face, @as(i64, weight) << 16);
}

/// The same for a weight as the file has it, with 16 bits after the point. Some old ones of Apple
/// count from 0.5 to 3, and not to 900.
pub fn nearest_to(bytes: []const u8, face: u32, wanted: i64) u32 {
    return find(bytes, face, wanted) orelse 0;
}

fn find(bytes: []const u8, face: u32, wanted: i64) ?u32 {
    const table = find_table(bytes, face) orelse return null;
    const axes_at = number(u16, table, 4) orelse return null;
    const axis_count = number(u16, table, 8) orelse return null;
    const axis_size = number(u16, table, 10) orelse return null;
    const count = number(u16, table, 12) orelse return null;
    const size = number(u16, table, 14) orelse return null;
    const axis = for (0..axis_count) |index| {
        const name = number(u32, table, axes_at + index * axis_size) orelse return null;
        if (name == comptime std.mem.readInt(u32, "wght", .big)) break index;
    } else return null;
    // Its name and the least go before it.
    const usual = number(i32, table, axes_at + axis * axis_size + 8) orelse return null;
    if (usual == wanted) return null;
    const first = axes_at + @as(usize, axis_count) * axis_size;
    var best: ?u32 = null;
    var best_far: u64 = std.math.maxInt(u64);
    for (0..count) |index| {
        // Two numbers go before the coordinates, each with 16 bits after the point.
        const said = number(u32, table, first + index * size + 4 + axis * 4) orelse return best;
        const far = @abs(@as(i64, @as(i32, @bitCast(said))) - wanted);
        if (far >= best_far) continue;
        best_far = far;
        best = @intCast(index + 1);
    }
    return best;
}

fn find_table(bytes: []const u8, face: u32) ?[]const u8 {
    const is_collection = std.mem.startsWith(u8, bytes, "ttcf");
    if (!is_collection and face != 0) return null;
    const start = if (is_collection) number(u32, bytes, 12 + @as(usize, face) * 4) orelse
        return null else 0;
    const count = number(u16, bytes, @as(usize, start) + 4) orelse return null;
    for (0..count) |index| {
        const record = @as(usize, start) + 12 + index * 16;
        const name = number(u32, bytes, record) orelse return null;
        if (name != comptime std.mem.readInt(u32, "fvar", .big)) continue;
        const at = number(u32, bytes, record + 8) orelse return null;
        const size = number(u32, bytes, record + 12) orelse return null;
        if (at > bytes.len or size > bytes.len - at) return null;
        return bytes[at..][0..size];
    }
    return null;
}

fn number(comptime T: type, bytes: []const u8, at: usize) ?T {
    if (at > bytes.len or bytes.len - at < @sizeOf(T)) return null;
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .big);
}

/// A file with nothing but the table: the axes of size and weight, and three weights in two sizes.
/// For tests, also those of who opens such a file.
pub fn sample(room: *[256]u8, usual_weight: u32) []const u8 {
    var writer: std.Io.Writer = .fixed(room);
    const put = struct {
        fn put(out: *std.Io.Writer, comptime T: type, values: []const T) void {
            for (values) |value| out.writeInt(T, value, .big) catch unreachable;
        }
    }.put;
    const table_size = 16 + 2 * 20 + 6 * 12;
    put(&writer, u32, &.{0x10000});
    put(&writer, u16, &.{ 1, 0, 0, 0 });
    writer.writeAll("fvar") catch unreachable;
    put(&writer, u32, &.{ 0, 28, table_size });
    put(&writer, u16, &.{ 1, 0, 16, 2, 2, 20, 6, 12 });
    for ([_]*const [4]u8{ "opsz", "wght" }, [_]u32{ 14, usual_weight }) |name, usual| {
        writer.writeAll(name) catch unreachable;
        put(&writer, u32, &.{ 0, usual << 16, 0, 0 });
    }
    for ([_]u32{ 8, 32 }) |points| for ([_]u32{ 300, 400, 700 }) |weight| {
        put(&writer, u32, &.{ 0, points << 16, weight << 16 });
    };
    return writer.buffered();
}

test "font instances: the weight that is asked for is found, or the nearest one" {
    var room: [256]u8 = undefined;
    const file = sample(&room, 100);
    try std.testing.expectEqual(1, nearest(file, 0, 300));
    try std.testing.expectEqual(2, nearest(file, 0, 400));
    try std.testing.expectEqual(3, nearest(file, 0, 700));
    try std.testing.expectEqual(3, nearest(file, 0, 900));
    try std.testing.expectEqual(1, nearest(file, 0, 0));
    try std.testing.expectEqual(2, nearest_to(file, 0, (549 << 16) + 0x8000));
    try std.testing.expectEqual(3, nearest_to(file, 0, (550 << 16) + 0x8000));
}

test "font instances: the weight that the file has without choosing needs no choice" {
    var room: [256]u8 = undefined;
    // The first one with this weight is for small letters, and nobody asked for those.
    try std.testing.expectEqual(0, nearest(sample(&room, 400), 0, 400));
    try std.testing.expectEqual(3, nearest(sample(&room, 400), 0, 700));
}

test "font instances: a file that is cut or is something else has none" {
    var room: [256]u8 = undefined;
    const file = sample(&room, 100);
    try std.testing.expectEqual(0, nearest(file, 1, 400));
    for (0..file.len) |size| try std.testing.expectEqual(0, nearest(file[0..size], 0, 400));
    // Any byte may be wrong, and what is found is still one that a table could have.
    var random: std.Random.DefaultPrng = .init(1);
    for (0..20_000) |_| {
        var broken: [256]u8 = undefined;
        @memcpy(broken[0..file.len], file);
        for (0..3) |_| {
            broken[random.random().uintLessThan(usize, file.len)] = random.random().int(u8);
        }
        const face = random.random().uintLessThan(u32, 3);
        try std.testing.expect(nearest(broken[0..file.len], face, 400) <= std.math.maxInt(u16));
    }
}
