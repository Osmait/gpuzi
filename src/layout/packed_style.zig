//! A style as it is kept between frames. Apps write `Style`, where each length says by itself what
//! it means. That takes 8 bytes for a number of 4, and there are 11 lengths in each one of
//! thousands of boxes. Here the meanings are together, in 2 bits each.

const std = @import("std");
const stdx = @import("stdx");
const style_zig = @import("style.zig");
const Length = style_zig.Length;
const Style = style_zig.Style;
const assert = stdx.assert;

const lengths_count = 11;

const Unit = enum(u2) { auto, points, percent };

/// No grid has more than 16 columns, but an item may ask for any row that `Cells` can say.
const PackedColumns = PackedCells(16);
const PackedRows = PackedCells(256);

fn PackedCells(comptime count: comptime_int) type {
    const At = std.math.IntFittingRange(0, count);
    return packed struct(@Int(.unsigned, @bitSizeOf(At) + 4)) {
        const Self = @This();

        /// One more than it says, or zero for the next ones that are free.
        at: At,
        /// One less.
        span: u4,

        fn from(cells: style_zig.Cells) Self {
            const at: u32 = if (cells.at) |at| @as(u32, @min(at, count - 1)) + 1 else 0;
            const span = std.math.clamp(cells.span, 1, 16) - 1;
            return .{ .at = @intCast(at), .span = @intCast(span) };
        }

        inline fn unpack(cells: Self) style_zig.Cells {
            return .{
                .at = if (cells.at == 0) null else @intCast(cells.at - 1),
                .span = @as(u8, cells.span) + 1,
            };
        }
    };
}

const Choices = packed struct(u64) {
    units: u22,
    direction: style_zig.Direction,
    position: style_zig.Position,
    wrap: bool,
    has_align_self: bool,
    align_self: style_zig.Align,
    align_items: style_zig.Align,
    align_content: style_zig.AlignContent,
    justify_content: style_zig.Justify,
    margin_auto: style_zig.Sides,
    justify_items: style_zig.Align,
    column: PackedColumns,
    row: PackedRows,
};

pub const PackedStyle = struct {
    choices: Choices,
    /// In the order of `from`. Zero for `auto`.
    numbers: [lengths_count]f32,
    padding: style_zig.Edges,
    margin: style_zig.Edges,
    grow: f32,
    shrink: f32,
    gap: f32,
    content: style_zig.Size,

    comptime {
        // Whoever adds a field to `Style` has to give it a place here.
        assert(@typeInfo(Style).@"struct".field_names.len == 25);
        assert(@sizeOf(PackedStyle) == 104);
    }

    pub fn from(style: *const Style) PackedStyle {
        const lengths = [lengths_count]Length{
            style.width,     style.height,      style.min_width,    style.min_height,
            style.max_width, style.max_height,  style.basis,        style.inset.left,
            style.inset.top, style.inset.right, style.inset.bottom,
        };
        var units: u22 = 0;
        var numbers: [lengths_count]f32 = @splat(0);
        for (lengths, &numbers, 0..) |length, *number, index| {
            const unit: Unit = switch (length) {
                .auto => .auto,
                .points => .points,
                .percent => .percent,
            };
            units |= @as(u22, @backingInt(unit)) << shift_of(index);
            switch (length) {
                .auto => {},
                .points, .percent => |value| number.* = value,
            }
        }
        return .{
            .choices = .{
                .units = units,
                .direction = style.direction,
                .position = style.position,
                .wrap = style.wrap,
                .has_align_self = style.align_self != null,
                .align_self = style.align_self orelse .start,
                .align_items = style.align_items,
                .align_content = style.align_content,
                .justify_content = style.justify_content,
                .margin_auto = style.margin_auto,
                .justify_items = style.justify_items,
                .column = .from(style.column),
                .row = .from(style.row),
            },
            .numbers = numbers,
            .padding = style.padding,
            .margin = style.margin,
            .grow = style.grow,
            .shrink = style.shrink,
            .gap = style.gap,
            .content = style.content,
        };
    }

    /// Inline, so that whoever wants one field does not pay for the other 24. In a window that
    /// changes its size that was a third of the time.
    pub inline fn unpack(kept: *const PackedStyle) Style {
        const choices = kept.choices;
        return .{
            .direction = choices.direction,
            .width = kept.length_at(0),
            .height = kept.length_at(1),
            .min_width = kept.length_at(2),
            .min_height = kept.length_at(3),
            .max_width = kept.length_at(4),
            .max_height = kept.length_at(5),
            .basis = kept.length_at(6),
            .inset = .{
                .left = kept.length_at(7),
                .top = kept.length_at(8),
                .right = kept.length_at(9),
                .bottom = kept.length_at(10),
            },
            .grow = kept.grow,
            .shrink = kept.shrink,
            .padding = kept.padding,
            .margin = kept.margin,
            .margin_auto = choices.margin_auto,
            .gap = kept.gap,
            .wrap = choices.wrap,
            .justify_content = choices.justify_content,
            .align_items = choices.align_items,
            .align_self = if (choices.has_align_self) choices.align_self else null,
            .align_content = choices.align_content,
            .justify_items = choices.justify_items,
            .column = choices.column.unpack(),
            .row = choices.row.unpack(),
            .position = choices.position,
            .content = kept.content,
        };
    }

    inline fn length_at(kept: *const PackedStyle, index: u32) Length {
        const number = kept.numbers[index];
        const unit: u2 = @truncate(kept.choices.units >> shift_of(index));
        return switch (@as(Unit, @fromBackingInt(unit))) {
            .auto => .auto,
            .points => .{ .points = number },
            .percent => .{ .percent = number },
        };
    }
};

fn shift_of(index: usize) u5 {
    assert(index < lengths_count);
    return @intCast(2 * index);
}

test "packed style: every field comes back, and each one is told apart" {
    const plain: Style = .{};
    try std.testing.expectEqual(plain, PackedStyle.from(&plain).unpack());
    inline for (@typeInfo(Style).@"struct".field_names) |name| {
        var style: Style = .{};
        const field = &@field(style, name);
        fill(field);
        const kept: PackedStyle = .from(&style);
        try std.testing.expectEqual(style, kept.unpack());
        try std.testing.expect(!std.meta.eql(kept, PackedStyle.from(&plain)));
    }
}

test "packed style: each length keeps its own number and its own unit" {
    var style: Style = .{
        .width = .{ .points = 1 },
        .height = .{ .percent = 2 },
        .min_width = .{ .points = 3 },
        .min_height = .{ .percent = 4 },
        .max_width = .{ .points = 5 },
        .max_height = .{ .percent = 6 },
        .basis = .{ .points = 7 },
        .inset = .{
            .left = .{ .percent = -8 },
            .top = .{ .points = -9 },
            .right = .{ .percent = 10 },
            .bottom = .{ .points = 11 },
        },
    };
    try std.testing.expectEqual(style, PackedStyle.from(&style).unpack());
    // Zero is not `auto`.
    style.basis = .{ .points = 0 };
    try std.testing.expectEqual(style, PackedStyle.from(&style).unpack());
}

/// Writes in every part of a field something that no default has.
fn fill(field: anytype) void {
    const Field = @typeInfo(@TypeOf(field)).pointer.child;
    switch (Field) {
        f32 => field.* = 7,
        bool => field.* = true,
        Length => field.* = .{ .percent = 7 },
        ?style_zig.Align => field.* = .center,
        else => switch (@typeInfo(Field)) {
            .@"enum" => |info| {
                const first = @field(Field, info.field_names[0]);
                field.* = if (field.* == first) @field(Field, info.field_names[1]) else first;
            },
            .@"struct" => field.* = filled(Field),
            else => comptime unreachable,
        },
    }
}

/// One level is enough: the parts of a style have no structs inside.
fn filled(comptime Field: type) Field {
    return switch (Field) {
        style_zig.Edges => .{ .left = 1, .top = 2, .right = 3, .bottom = 4 },
        style_zig.Sides => .{ .left = true, .top = false, .right = true, .bottom = true },
        style_zig.Size => .{ .width = 5, .height = 6 },
        style_zig.Cells => .{ .at = 0, .span = 16 },
        style_zig.Insets => .{ .left = .{ .points = 1 }, .bottom = .{ .percent = 2 } },
        else => comptime unreachable,
    };
}

test "packed style: a grid names each of its columns, and as many rows as a list may skip" {
    for (0..256) |at| {
        const asked: style_zig.Style = .{
            .column = .{ .at = @intCast(@min(at, 15)), .span = 2 },
            .row = .{ .at = @intCast(at), .span = 3 },
        };
        const kept = PackedStyle.from(&asked).unpack();
        try std.testing.expectEqual(asked.column, kept.column);
        try std.testing.expectEqual(asked.row, kept.row);
    }
}
