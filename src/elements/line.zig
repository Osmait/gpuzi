//! A line through many points, for a chart. Each piece is a box with round ends that turns, so
//! nothing new is needed to draw it (ADR 0036).

const std = @import("std");
const core = @import("core");
const scene = @import("scene");

pub const Line = struct {
    /// In units, from the top left corner of the element that is open. With less than two there is
    /// nothing to draw, as in a chart that has only started.
    points: []const [2]f32,
    width: f32 = 1.5,
    color: scene.Color,

    /// Inside the element that is open, which the pieces do not make larger: one element for
    /// each piece.
    pub fn add(line: Line, builder: *core.Builder) error{DescriptionFull}!void {
        if (line.points.len < 2 or line.width == 0) return;
        // Said as it is, so that the frame is refused for it as for any other wrong number.
        if (!(line.width > 0)) return builder.leaf(.{ .border_width = line.width });
        for (line.points[0 .. line.points.len - 1], line.points[1..]) |from, to| {
            const piece = scene.segment(from, to, line.width, line.color);
            try builder.leaf(.{
                .style = .{
                    .position = .absolute,
                    .inset = .{
                        .left = .{ .points = piece.bounds.x },
                        .top = .{ .points = piece.bounds.y },
                    },
                    .width = .{ .points = piece.bounds.width },
                    .height = .{ .points = piece.bounds.height },
                },
                .fill = line.color,
                .radius = piece.radius,
                .turn = piece.turn,
            });
        }
    }
};

test "line: one turned piece with round ends between each two points" {
    var builder: core.Builder = try .init(std.testing.allocator, .{ .elements = 8 });
    defer builder.deinit(std.testing.allocator);
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
    try builder.open(.{});
    const points = [_][2]f32{ .{ 0, 0 }, .{ 30, 40 }, .{ 60, 40 } };
    try (Line{ .points = &points, .width = 2, .color = white }).add(&builder);
    builder.close();
    const described = builder.described[0..builder.count];
    try std.testing.expectEqual(3, described.len);
    const first = described[1].element;
    // Half a width past each end, so that the pieces meet.
    try std.testing.expectEqual(52, first.style.unpack().width.points);
    try std.testing.expectEqual(1, first.radius);
    try std.testing.expectApproxEqAbs(std.math.atan2(@as(f32, 40), 30), first.turn, 1e-6);
    try std.testing.expectEqual(-11, first.style.unpack().inset.left.points);
    const second = described[2].element;
    try std.testing.expectEqual(0, second.turn);
    try std.testing.expectEqual(39, second.style.unpack().inset.top.points);
}

test "line: one that has nothing to join draws nothing, and a wrong width refuses the frame" {
    var builder: core.Builder = try .init(std.testing.allocator, .{ .elements = 8 });
    defer builder.deinit(std.testing.allocator);
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
    const points = [_][2]f32{ .{ 0, 0 }, .{ 30, 40 } };
    try builder.open(.{});
    for (0..points.len) |count| {
        try (Line{ .points = points[0..count], .color = white }).add(&builder);
    }
    try (Line{ .points = &points, .width = 0, .color = white }).add(&builder);
    try std.testing.expectEqual(1, builder.count);
    for ([_]f32{ std.math.nan(f32), -1, -std.math.inf(f32) }, 2..) |width, count| {
        try (Line{ .points = &points, .width = width, .color = white }).add(&builder);
        try std.testing.expectEqual(count, builder.count);
        const told = builder.described[count - 1].element.border_width;
        try std.testing.expect(!(told >= 0));
    }
    builder.close();
}
