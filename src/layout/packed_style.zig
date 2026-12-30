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

const Choices = packed struct(u32) {
    units: u22,
    direction: style_zig.Direction,
    position: style_zig.Position,
    reverse: bool,
    wrap: bool,
    wrap_reverse: bool,
    has_row_gap: bool,
    margin_auto: style_zig.Sides,
};

/// Where the items go, across and along.
const Places = packed struct(u16) {
    has_align_self: bool,
    align_self: style_zig.Align,
    align_items: style_zig.Align,
    align_content: style_zig.AlignContent,
    justify_content: style_zig.Justify,
    justify_items: style_zig.Align,
};

/// Only inside a grid, but for the last two.
const Cell = packed struct(u32) {
    column: PackedColumns,
    row: PackedRows,
    /// What `aspect` gave from the height, which nobody said.
    followed: style_zig.Followed,
    /// Almost no box has one, and all of them are asked.
    has_aspect: bool,
    /// Of a box with an `aspect`: what is larger than it is cut, or scrolls.
    cuts: bool = false,
    _: u6 = 0,
};

pub const PackedStyle = struct {
    choices: Choices,
    cell: Cell,
    places: Places,
    /// In the order of `from`. Zero for `auto`, but for the first of the width and the height that
    /// is `auto`, which has `aspect`: once it is settled, one of them is.
    numbers: [lengths_count]f32,
    padding: style_zig.Edges,
    margin: style_zig.Edges,
    grow: f32,
    shrink: f32,
    gap: f32,
    row_gap: f32,
    content: style_zig.Size,

    comptime {
        // Whoever adds a field to `Style` has to give it a place here.
        assert(@typeInfo(Style).@"struct".field_names.len == 29);
        assert(@sizeOf(PackedStyle) == 112);
    }

    /// Bit by bit, which is faster than field by field. It never says that two are the same when
    /// they are not, and two ways to say zero are not the same.
    pub fn is_same(style: *const PackedStyle, other: *const PackedStyle) bool {
        const count = @divExact(@sizeOf(PackedStyle), 4);
        // As an array of bytes, the compiler would take them one by one.
        const one: @Vector(count, u32) = @as(*const [count]u32, @ptrCast(style)).*;
        const two: @Vector(count, u32) = @as(*const [count]u32, @ptrCast(other)).*;
        return @reduce(.And, one == two);
    }

    pub fn from(asked: *const Style) PackedStyle {
        // Almost no box has one, and a style is large to copy.
        var settled: Style = undefined;
        const has_aspect = asked.aspect != 0;
        if (has_aspect) settled = asked.*;
        const followed: style_zig.Followed =
            if (has_aspect) style_zig.settle_aspect(&settled) else .{};
        const style = if (has_aspect) &settled else asked;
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
        if (style.width == .auto) {
            numbers[0] = style.aspect;
        } else if (style.height == .auto) numbers[1] = style.aspect;
        return .{
            .choices = .{
                .units = units,
                .direction = style.direction,
                .position = style.position,
                .reverse = style.reverse,
                .wrap = style.wrap,
                .wrap_reverse = style.wrap_reverse,
                .has_row_gap = style.row_gap != null,
                .margin_auto = style.margin_auto,
            },
            .cell = .{
                .column = .from(style.column),
                .row = .from(style.row),
                .followed = followed,
                .has_aspect = style.aspect != 0,
            },
            .places = .{
                .has_align_self = style.align_self != null,
                .align_self = style.align_self orelse .start,
                .align_items = style.align_items,
                .align_content = style.align_content,
                .justify_content = style.justify_content,
                .justify_items = style.justify_items,
            },
            .numbers = numbers,
            .padding = style.padding,
            .margin = style.margin,
            .grow = style.grow,
            .shrink = style.shrink,
            .gap = style.gap,
            .row_gap = style.row_gap orelse 0,
            .content = style.content,
        };
    }

    /// The same style for a box that cuts what does not fit in it, or that scrolls. A style does
    /// not say it, and it only matters with an `aspect`.
    pub fn cutting(kept: PackedStyle, cuts: bool) PackedStyle {
        var result = kept;
        result.cell.cuts = cuts and kept.cell.has_aspect;
        return result;
    }

    /// Whether the content counts when the width follows the height, as `min_width` says when it is
    /// `auto`.
    pub fn may_widen(kept: *const PackedStyle) bool {
        if (!kept.cell.has_aspect or kept.cell.cuts) return false;
        const units = kept.choices.units;
        const follows = units & 0b11 == 0 or kept.cell.followed.width;
        return follows and (units >> shift_of(2) & 0b11 == 0 or kept.cell.followed.min_width);
    }

    /// The same for a height that follows the width, and `min_height`.
    pub fn may_heighten(kept: *const PackedStyle) bool {
        if (!kept.cell.has_aspect or kept.cell.cuts) return false;
        const units = kept.choices.units;
        return units >> shift_of(1) & 0b11 == 0 and units >> shift_of(3) & 0b11 == 0;
    }

    /// Whether what is inside counts for the same sides in both. A style that is not packed says
    /// neither whether the box cuts, nor whether `aspect` wrote its `min_width`.
    pub fn grows_as(kept: *const PackedStyle, other: *const PackedStyle) bool {
        return kept.may_widen() == other.may_widen() and
            kept.may_heighten() == other.may_heighten();
    }

    /// Inline, so that whoever wants one field does not pay for the other 28. In a window that
    /// changes its size that was a third of the time.
    pub inline fn unpack(kept: *const PackedStyle) Style {
        const choices = kept.choices;
        const places = kept.places;
        return .{
            .direction = choices.direction,
            .reverse = choices.reverse,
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
            .aspect = kept.aspect(),
            .grow = kept.grow,
            .shrink = kept.shrink,
            .padding = kept.padding,
            .margin = kept.margin,
            .margin_auto = choices.margin_auto,
            .gap = kept.gap,
            .row_gap = if (choices.has_row_gap) kept.row_gap else null,
            .wrap = choices.wrap,
            .wrap_reverse = choices.wrap_reverse,
            .justify_content = places.justify_content,
            .align_items = places.align_items,
            .align_self = if (places.has_align_self) places.align_self else null,
            .align_content = places.align_content,
            .justify_items = places.justify_items,
            .column = kept.cell.column.unpack(),
            .row = kept.cell.row.unpack(),
            .position = choices.position,
            .content = kept.content,
        };
    }

    inline fn aspect(kept: *const PackedStyle) f32 {
        if (!kept.cell.has_aspect) return 0;
        const units = kept.choices.units;
        if (units & 0b11 == 0) return kept.numbers[0];
        if (units & 0b1100 == 0) return kept.numbers[1];
        if (!kept.cell.followed.width) return 0;
        if (kept.numbers[1] == 0) return 1;
        // The limits may have changed it. Nobody works out a length with it again, but it has to be
        // a number, also when there is almost no height.
        return @min(kept.numbers[0] / kept.numbers[1], std.math.floatMax(f32));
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
        ?f32 => field.* = 0,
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
