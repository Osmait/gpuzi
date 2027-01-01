//! Which numbers of an element can be drawn. An app may work one out from data that came from
//! outside, and no data from outside may end the program. So they are looked at before anything
//! changes, and a wrong one refuses the frame.

const std = @import("std");
const layout = @import("layout");
const stdx = @import("stdx");
const Element = @import("element.zig").Element;
const Paint = @import("element.zig").Paint;
const BoxShadow = @import("element.zig").BoxShadow;
const Shadow = @import("element.zig").Shadow;
const scene = @import("scene");
const Text = texts.Text;
const texts = @import("texts.zig");

/// Positions further away than this would lose whole pixels, and adding many could overflow.
const distance_max = layout.extent_max;
/// Smaller letters cannot be seen, and dividing by their size would overflow.
const text_size_min = 0.1;
const line_height_max = 100;
/// Larger than any screen for the smallest of images.
const pose_scale_max = 10_000;
const pattern_length_min = 0.01;

pub fn are_right(element: *const Element) bool {
    return is_right_style(&element.style) and are_right_but_style(element);
}

/// Those that every element has, all at once. One that is not a number is in no range.
fn are_plain_right(element: anytype) bool {
    // Also of a shadow that is not seen: a wrong number is wrong anywhere.
    const shadow = element.shadow;
    comptime expect_fields(Shadow, 4);
    const far = std.math.floatMax(f32);
    const ranges = [_][3]f32{
        .{ element.radius, 0, distance_max },
        .{ element.border_width, 0, distance_max },
        .{ element.opacity, 0, far },
        .{ element.turn, -far, far },
        .{ shadow.x, -distance_max, distance_max },
        .{ shadow.y, -distance_max, distance_max },
        .{ shadow.blur, 0, distance_max },
    };
    var values: @Vector(ranges.len, f32) = undefined;
    var least: @Vector(ranges.len, f32) = undefined;
    var most: @Vector(ranges.len, f32) = undefined;
    inline for (ranges, 0..) |range, index| {
        values[index], least[index], most[index] = range;
    }
    return @reduce(.And, values >= least) and @reduce(.And, values <= most);
}

/// Of an `Element`, or of one that is kept.
pub fn are_right_but_style(element: anytype) bool {
    comptime expect_fields(Element, 22);
    if (!are_plain_right(element)) return false;
    if (element.paint) |paint| if (!is_right_paint(paint)) return false;
    if (element.text) |text| if (!is_right_text(text)) return false;
    if (element.scroll) |scroll| if (scroll.rows) |rows| {
        if (!is_amount(rows.height) or rows.height == 0) return false;
        // The number after the last row is one too, so nobody who adds has to care.
        if (rows.own) |own| _ = std.math.add(i64, own.numbered_from, rows.count) catch return false;
    };
    return true;
}

fn is_right_paint(paint: *const Paint) bool {
    comptime expect_fields(Paint, 15);
    if (!is_right_pose(paint.pose)) return false;
    if (paint.pattern) |pattern| if (!is_right_pattern(pattern)) return false;
    if (!is_distance(paint.shadow_spread)) return false;
    for (&paint.shadows) |*shadow| {
        comptime expect_fields(BoxShadow, 6);
        if (!is_distance(shadow.x) or !is_distance(shadow.y)) return false;
        if (!is_distance(shadow.spread)) return false;
        if (!is_amount(shadow.blur) or shadow.blur > distance_max) return false;
    }
    if (paint.gradient) |gradient| if (!std.math.isFinite(gradient.angle)) return false;
    if (paint.corners) |corners| {
        inline for (@typeInfo(scene.Corners).@"struct".field_names) |name| {
            if (!is_length(@field(corners, name))) return false;
        }
    }
    if (paint.sides) |sides| {
        inline for (@typeInfo(scene.Sides).@"struct".field_names) |name| {
            if (!is_length(@field(sides, name))) return false;
        }
    }
    return true;
}

fn is_right_pose(pose: scene.Pose) bool {
    comptime expect_fields(scene.Pose, 4);
    if (!is_distance(pose.x) or !is_distance(pose.y)) return false;
    return is_amount(pose.scale) and pose.scale <= pose_scale_max and
        std.math.isFinite(pose.turn);
}

/// A length of zero would divide by it.
fn is_right_pattern(pattern: scene.Pattern) bool {
    comptime expect_fields(scene.Pattern.Stripes, 5);
    comptime expect_fields(scene.Pattern.Squares, 2);
    return switch (pattern) {
        .stripes => |stripes| is_pattern_length(stripes.width) and
            is_pattern_length(stripes.gap) and std.math.isFinite(stripes.angle) and
            is_distance(stripes.shift),
        .squares => |squares| is_pattern_length(squares.side),
    };
}

fn is_pattern_length(length: f32) bool {
    return is_length(length) and length >= pattern_length_min;
}

fn is_right_text(text: Text) bool {
    const style = text.style;
    comptime expect_fields(Text.Style, 8);
    if (!std.math.isFinite(style.size) or style.size < text_size_min) return false;
    // Cut to the size of the atlas, a larger letter would look as a mistake of ours.
    if (style.size > texts.size_max) return false;
    if (!(@abs(style.letter_spacing) <= texts.size_max)) return false;
    if (!is_amount(style.line_height) or style.line_height > line_height_max) return false;
    // Where a part is may come from a file too, such as the changes of color of some code.
    comptime expect_fields(Text.Part, 12);
    var end: u32 = 0;
    for (text.parts) |part| {
        if (part.start < end or part.end <= part.start or part.end > text.bytes.len) return false;
        end = part.end;
        if (!std.math.isFinite(part.scale)) return false;
        const size = style.size * part.scale;
        if (size < text_size_min or size > texts.size_max) return false;
        if (!(part.opacity >= 0 and part.opacity <= 1)) return false;
        comptime expect_fields(Text.Line, 3);
        if (!is_length(part.under.thickness) or !is_length(part.through.thickness)) return false;
    }
    return true;
}

pub fn is_right_style(style: *const layout.Style) bool {
    comptime expect_fields(layout.Style, 29);
    const sizes = [_]layout.Length{
        style.width,     style.height,     style.min_width, style.min_height,
        style.max_width, style.max_height, style.basis,
    };
    for (sizes) |size| switch (size) {
        .auto => {},
        // The layout cuts a size that is too big. It means "as much as possible".
        .points => |points| if (!is_amount(points)) return false,
        .percent => |percent| if (!is_amount(percent) or percent > distance_max) return false,
    };
    const insets = [_]layout.Length{
        style.inset.left, style.inset.top, style.inset.right, style.inset.bottom,
    };
    for (insets) |inset| switch (inset) {
        .auto => {},
        .points, .percent => |distance| if (!is_distance(distance)) return false,
    };
    for ([_]layout.Edges{ style.padding, style.margin }) |edges| {
        for ([_]f32{ edges.left, edges.top, edges.right, edges.bottom }) |edge| {
            if (!is_distance(edge)) return false;
        }
    }
    const padding = style.padding;
    for ([_]f32{ padding.left, padding.top, padding.right, padding.bottom }) |edge| {
        if (edge < 0) return false;
    }
    for ([_]f32{ style.gap, style.row_gap orelse 0 }) |gap| if (!is_length(gap)) return false;
    // A box that is a thousand times wider than tall is a line, and its height still has digits.
    if (style.aspect != 0 and !(style.aspect >= 0.001 and style.aspect <= 1000)) return false;
    for ([_]f32{ style.grow, style.shrink, style.content.width, style.content.height }) |amount| {
        if (!is_amount(amount)) return false;
    }
    return true;
}

fn is_amount(value: f32) bool {
    return std.math.isFinite(value) and value >= 0;
}

fn is_length(value: f32) bool {
    return is_amount(value) and value <= distance_max;
}

fn is_distance(value: f32) bool {
    return std.math.isFinite(value) and @abs(value) <= distance_max;
}

/// Somebody who adds a field has to come here and say which of its values are wrong.
fn expect_fields(comptime T: type, comptime count: u32) void {
    if (@typeInfo(T).@"struct".field_names.len == count) return;
    @compileError("look at the new field of " ++ @typeName(T) ++ " in src/core/numbers.zig");
}

test "numbers: each kind of wrong number is found, and the odd ones that are right are not" {
    const infinity = std.math.inf(f32);
    const nan = std.math.nan(f32);
    const wrong = [_]Element{
        .{ .opacity = infinity },
        .{ .radius = -1 },
        .{ .radius = 1e37 },
        .{ .border_width = nan },
        .{ .turn = nan },
        .{ .turn = -infinity },
        .{ .opacity = nan },
        .{ .paint = &.{ .corners = .{ .top_left = 1e37 } } },
        .{ .paint = &.{ .sides = .{ .top = 1e37 } } },
        .{ .scroll = &.{ .rows = .{ .count = 1, .height = nan } } },
        .{ .scroll = &.{ .rows = .{ .count = 1, .height = 0 } } },
        .{ .paint = &.{ .corners = .{ .top_right = -1 } } },
        .{ .paint = &.{ .shadow_spread = nan } },
        .{ .paint = &.{ .shadows = .{ .none, .none, .{ .blur = -1, .color = .transparent } } } },
        .{ .paint = &.{ .shadows = .{ .{ .spread = nan, .color = .transparent }, .none, .none } } },
        .{ .paint = &.{ .sides = .{ .left = infinity } } },
        .{ .paint = &.{ .gradient = .{ .to = .transparent, .angle = nan } } },
        .{ .paint = &.{ .pose = .{ .scale = -0.5 } } },
        .{ .paint = &.{ .pose = .{ .scale = 1e30 } } },
        .{ .paint = &.{ .pose = .{ .turn = nan } } },
        .{ .paint = &.{ .pose = .{ .x = infinity } } },
        .{ .paint = &.{ .pattern = .{ .squares = .{ .color = .transparent, .side = 0 } } } },
        .{ .paint = &.{ .pattern = .{
            .stripes = .{ .color = .transparent, .width = 1, .gap = 0 },
        } } },
        .{ .paint = &.{ .pattern = .{
            .stripes = .{ .color = .transparent, .width = 1, .gap = 1, .shift = nan },
        } } },
        .{ .shadow = .{ .blur = -1, .color = .transparent } },
        .{ .shadow = .{ .x = infinity, .blur = 0, .color = .transparent } },
        .{ .style = .{ .width = .{ .points = -1 } } },
        .{ .style = .{ .max_height = .{ .percent = nan } } },
        .{ .style = .{ .inset = .{ .left = .{ .points = infinity } } } },
        .{ .style = .{ .margin = .{ .top = 1e30 } } },
        .{ .style = .{ .padding = .{ .right = -1 } } },
        .{ .style = .{ .gap = -1 } },
        .{ .style = .{ .row_gap = nan } },
        .{ .style = .{ .aspect = 1e-9 } },
        .{ .style = .{ .shrink = nan } },
        .{ .style = .{ .content = .{ .height = -1 } } },
        .{ .text = .{ .bytes = "abc", .parts = &.{.{ .start = 1, .end = 4 }} } },
        .{ .text = .{ .bytes = "abc", .parts = &.{.{ .start = 1, .end = 1 }} } },
        .{ .text = .{ .bytes = "abc", .parts = &.{.{ .start = 0, .end = 1, .scale = nan }} } },
        .{ .text = .{ .bytes = "abc", .parts = &.{.{ .start = 0, .end = 1, .scale = 0 }} } },
        .{ .text = .{ .bytes = "abc", .parts = &.{.{ .start = 0, .end = 1, .opacity = nan }} } },
        .{ .text = .{ .bytes = "abc", .parts = &.{.{ .start = 0, .end = 1, .opacity = 2 }} } },
        .{ .text = .{ .bytes = "abc", .parts = &.{
            .{ .start = 0, .end = 1, .under = .{ .thickness = -1 } },
        } } },
        .{ .text = .{ .bytes = "abc", .parts = &.{
            .{ .start = 0, .end = 2 },
            .{ .start = 1, .end = 3 },
        } } },
    };
    for (&wrong) |*element| try std.testing.expect(!are_right(element));
    const right = [_]Element{
        .{},
        .{ .style = .{ .width = .{ .points = 1e30 } } },
        // The list opens at that row, and the rest of what a file says is not heard.
        .{ .scroll = &.{ .rows = .{
            .count = 1,
            .height = 1,
            .own = .{ .opens_at = .{ .number = std.math.maxInt(i64), .hidden = -infinity } },
        } } },
        .{ .style = .{ .margin = .{ .left = -5 }, .inset = .{ .top = .{ .percent = -50 } } } },
    };
    for (&right) |*element| try std.testing.expect(are_right(element));
}
