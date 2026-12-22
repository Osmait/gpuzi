//! The small pieces that the parts of the dashboard share. Sizes are the ones of the specification.

const gpuzi = @import("gpuzi");
const data = @import("dashboard_data.zig");
const Color = gpuzi.Color;
const Element = gpuzi.Element;
const Style = gpuzi.Style;

pub const Error = error{DescriptionFull};

/// Where each weight is in the families of the app.
pub const Weight = enum(u8) { regular, semibold, bold };

pub const families = [_]gpuzi.FontFamily{
    .{ .name = "sans-serif" },
    .{ .name = "sans-serif", .weight = 600 },
    .{ .name = "sans-serif", .weight = 700 },
};

pub const Look = struct {
    size: f32 = 14,
    /// The height of the line. A text alone in a box is centered by giving its line that height.
    line: f32 = 20,
    color: Color = data.ink,
    weight: Weight = .regular,
    alignment: @FieldType(gpuzi.Text.Style, "alignment") = .start,
    wraps: bool = false,
};

pub fn text(bytes: []const u8, look: Look) gpuzi.Text {
    return .{ .bytes = bytes, .style = .{
        .family = @backingInt(look.weight),
        .size = look.size,
        .line_height = look.line / look.size,
        .color = look.color,
        .alignment = look.alignment,
        .wraps = look.wraps,
    } };
}

pub fn points(value: f32) @FieldType(Style, "width") {
    return .{ .points = value };
}

/// A box of a known size in a known place of its parent.
pub fn at(left: f32, top: f32, width: f32, height: f32) Style {
    return .{
        .position = .absolute,
        .inset = .{ .left = points(left), .top = points(top) },
        .width = points(width),
        .height = points(height),
    };
}

/// A text in a known place, as wide as it needs.
pub fn label(left: f32, top: f32, bytes: []const u8, look: Look) Element {
    return .{
        .style = .{
            .position = .absolute,
            .inset = .{ .left = points(left), .top = points(top) },
        },
        .text = text(bytes, look),
    };
}

pub const card: Element = .{
    .fill = data.white,
    .radius = 12,
    .shadow = .{ .y = 4, .blur = 12, .color = faded(0.10) },
};

pub const shadow_small: @FieldType(Element, "shadow") = .{
    .y = 1,
    .blur = 3,
    .color = faded(0.25),
};

fn faded(comptime alpha: f32) Color {
    var color = data.ink;
    color.alpha = @intFromFloat(@round(255 * alpha));
    return color;
}

pub fn avatar(style: Style, size: f32, initials: []const u8, fill: Color) Element {
    return .{
        .style = style,
        .fill = fill,
        .radius = size / 2,
        .text = text(initials, .{
            .size = if (size > 30) 13 else 11,
            .line = size,
            .color = data.white,
            .weight = .semibold,
            .alignment = .center,
        }),
    };
}

pub fn pill(left: f32, top: f32, padding: f32, bytes: []const u8, colors: data.Pill) Element {
    return .{
        .style = .{
            .position = .absolute,
            .inset = .{ .left = points(left), .top = points(top) },
            .height = points(22),
            .padding = .{ .left = padding, .right = padding },
        },
        .fill = colors.fill,
        .radius = 11,
        .text = text(bytes, .{
            .size = 12,
            .line = 22,
            .color = colors.ink,
            .weight = .semibold,
        }),
    };
}

pub fn button(style: Style, bytes: []const u8, is_primary: bool, handler: ?gpuzi.Handler) Element {
    return .{
        .style = style,
        .fill = if (is_primary) data.primary else data.white,
        .radius = 8,
        .border_width = if (is_primary) 0 else 1,
        .border_color = if (is_primary) .transparent else data.control_border,
        .shadow = if (is_primary) shadow_small else .none,
        .on_click = handler,
        .text = text(bytes, .{
            .line = 36,
            .color = if (is_primary) data.white else data.ink,
            .weight = .semibold,
            .alignment = .center,
        }),
    };
}

/// gpuzi has no switch of its own.
pub fn toggle(
    builder: *gpuzi.Builder,
    left: f32,
    top: f32,
    is_on: bool,
    handler: gpuzi.Handler,
) Error!void {
    try builder.open(.{
        .style = at(left, top, 40, 22),
        .fill = if (is_on) data.primary else data.control_border,
        .radius = 11,
        .on_click = handler,
    });
    try builder.leaf(.{
        .style = at(if (is_on) 20 else 2, 2, 18, 18),
        .fill = data.white,
        .radius = 9,
        .shadow = shadow_small,
    });
    builder.close();
}
