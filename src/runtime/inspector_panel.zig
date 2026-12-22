//! What the inspector shows over the window: the chosen element with its margin and its padding,
//! and beside it what is known of it. It is a view like any other, made with what every app has.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const Report = @import("inspector_report.zig").Report;

pub const Wish = union(enum) {
    /// The element that is this many steps around the chosen one.
    outer: u32,
    /// Copy where it was made, and open it if the app knows how.
    open,
};

const ink: scene.Color = .{ .red = 205, .green = 214, .blue = 244 };
const quiet: scene.Color = .{ .red = 147, .green = 153, .blue = 178 };
const blue: scene.Color = .{ .red = 137, .green = 180, .blue = 250 };
const behind: scene.Color = .{ .red = 24, .green = 24, .blue = 37, .alpha = 245 };
const line: scene.Color = .{ .red = 69, .green = 71, .blue = 90 };
const lit: scene.Color = .{ .red = 49, .green = 50, .blue = 68 };
const over_box: scene.Color = .{ .red = 137, .green = 180, .blue = 250, .alpha = 70 };
const over_padding: scene.Color = .{ .red = 166, .green = 227, .blue = 161, .alpha = 70 };
const over_margin: scene.Color = .{ .red = 250, .green = 179, .blue = 135, .alpha = 70 };

pub const width = 330;
const steps_shown = 6;
const facts_shown = 18;

pub const Panel = struct {
    pub const Context = core.Context(Panel);

    state: struct {
        wish: ?Wish = null,
        /// It stays with an element, whatever the pointer is over.
        is_held: bool = false,
        /// On the side where the element is not.
        is_left: bool = false,
        was_copied: bool = false,
    } = .{},
    data: struct { report: *const Report },

    /// The report belongs to the inspector.
    pub fn deinit(panel: *Panel) void {
        panel.* = undefined;
    }

    pub fn go_out(panel: *Panel, _: *Context, steps: u32) void {
        panel.state.wish = .{ .outer = steps };
    }

    pub fn open_place(panel: *Panel, _: *Context) void {
        panel.state.wish = .open;
    }

    pub fn describe(panel: *const Panel, context: *const Context, builder: *core.Builder) !void {
        const report = panel.data.report;
        try builder.open(.{});
        if (report.thing != null) try describe_boxes(report, builder);
        const side: layout.Length = .{ .points = 8 };
        try builder.open(.{
            .style = .{
                .position = .absolute,
                .inset = .{
                    .left = if (panel.state.is_left) side else .auto,
                    .right = if (panel.state.is_left) .auto else side,
                    .top = side,
                },
                .width = .{ .points = width },
                .padding = .all(12),
                .gap = 8,
            },
            .fill = behind,
            .radius = 10,
            .border_width = 1,
            .border_color = line,
            // What is under it is not chosen by pressing here.
            .pointer = .pointer,
        });
        if (report.thing == null) {
            try text(builder, "Point at something", ink, 14);
        } else try panel.describe_report(context, builder);
        const help = if (panel.state.is_held)
            "Click elsewhere to let it go. Arrows go around, Enter copies the place, Esc ends"
        else
            "Click to hold it. Arrows go around, Enter copies the place, Esc ends";
        try builder.leaf(.{ .text = .{
            .bytes = if (panel.state.was_copied) "The place was copied" else help,
            .style = .{ .size = 11, .color = if (panel.state.was_copied) blue else quiet },
        } });
        builder.close();
        builder.close();
    }

    fn describe_boxes(report: *const Report, builder: *core.Builder) !void {
        const box = report.box;
        const margin = report.margin;
        try place(builder, .{
            .x = box.x - margin.left,
            .y = box.y - margin.top,
            .width = @max(0, box.width + margin.left + margin.right),
            .height = @max(0, box.height + margin.top + margin.bottom),
        }, if (std.meta.eql(margin, .{})) .transparent else over_margin, false);
        const padding = report.padding;
        const has_padding = !std.meta.eql(padding, .{});
        try place(builder, box, if (has_padding) over_padding else over_box, true);
        if (has_padding) try place(builder, .{
            .x = box.x + padding.left,
            .y = box.y + padding.top,
            .width = @max(0, box.width - padding.left - padding.right),
            .height = @max(0, box.height - padding.top - padding.bottom),
        }, over_box, false);
    }

    fn place(builder: *core.Builder, box: scene.Rect, fill: scene.Color, has_line: bool) !void {
        try builder.leaf(.{
            .style = .{
                .position = .absolute,
                .inset = .{ .left = .{ .points = box.x }, .top = .{ .points = box.y } },
                .width = .{ .points = box.width },
                .height = .{ .points = box.height },
            },
            .fill = fill,
            .border_width = 1,
            .border_color = if (has_line) blue else .transparent,
        });
    }

    fn describe_report(panel: *const Panel, context: *const Context, builder: *core.Builder) !void {
        const report = panel.data.report;
        try text(builder, report.title, ink, 15);
        try builder.open(.{
            .key = 1,
            .style = .{ .padding = .{ .left = 8, .top = 5, .right = 8, .bottom = 5 } },
            .fill = lit,
            .radius = 6,
            .on_click = context.on(.open_place),
        });
        const has_place = report.place.len > 0;
        const said = if (has_place) report.place else "This build does not know its lines";
        try text(builder, said, if (has_place) blue else quiet, 13);
        if (report.function.len > 0) try text(builder, report.function, quiet, 11);
        builder.close();
        try builder.open(.{});
        for (report.facts[0..@min(facts_shown, report.fact_count)]) |fact| {
            try builder.open(.{ .style = .{ .direction = .row, .gap = 8 } });
            try builder.leaf(.{
                .style = .{ .width = .{ .points = 104 }, .shrink = 0 },
                .text = one_line(fact.name, quiet, 12),
            });
            try builder.leaf(.{
                .style = .{ .min_width = .{ .points = 0 } },
                .text = one_line(fact.value, ink, 12),
            });
            builder.close();
        }
        builder.close();
        if (report.around_count == 0) return;
        try text(builder, "Inside of", quiet, 11);
        try builder.open(.{});
        for (report.around[0..@min(steps_shown, report.around_count)], 0..) |step, index| {
            try builder.open(.{
                .key = 10 + index,
                .style = .{
                    .direction = .row,
                    .justify_content = .space_between,
                    .gap = 8,
                    .padding = .{ .left = 6, .top = 3, .right = 6, .bottom = 3 },
                },
                .hovered_fill = lit,
                .radius = 4,
                .on_click = context.on_with(.go_out, @intCast(index + 1)),
            });
            try builder.leaf(.{
                .style = .{ .min_width = .{ .points = 0 } },
                .text = one_line(step.title, ink, 12),
            });
            try builder.leaf(.{
                .style = .{ .shrink = 0 },
                .text = one_line(step.place, quiet, 11),
            });
            builder.close();
        }
        builder.close();
    }

    fn text(builder: *core.Builder, bytes: []const u8, color: scene.Color, size: f32) !void {
        try builder.leaf(.{ .text = one_line(bytes, color, size) });
    }

    fn one_line(bytes: []const u8, color: scene.Color, size: f32) core.Text {
        return .{ .bytes = bytes, .style = .{
            .size = size,
            .color = color,
            .wraps = false,
            .has_ellipsis = true,
        } };
    }
};
