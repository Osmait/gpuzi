//! The title bar of a window, for where the desktop draws none (U14). Where it does, this describes
//! nothing, so an app has it always and it is seen only when somebody has to draw it. A Mac keeps
//! its own buttons over it, and then this has none.

const core = @import("core");
const scene = @import("scene");
const stdx = @import("stdx");
const Theme = @import("controls.zig").Theme;

/// Pulling it moves the window, a double press maximizes it and the right button opens the menu of
/// the desktop. Its buttons do not take the focus: the desktop has keys for all of it.
pub const TitleBar = struct {
    pub const Context = core.Context(TitleBar);

    state: struct {
        /// For a dialog, which is neither minimized nor maximized.
        only_closes: bool = false,
    } = .{},
    data: Data,

    /// It is not saved with the state, so it has to stay.
    pub const Data = struct { title: []const u8, theme: Theme = .{} };

    pub const height = 34;
    const mark = 10;

    /// The title belongs to the app, so there is nothing to free.
    pub fn deinit(bar: *TitleBar) void {
        bar.* = undefined;
    }

    pub fn minimize(_: *TitleBar, context: *Context) void {
        context.ask_window(.minimize);
    }

    pub fn maximize(_: *TitleBar, context: *Context) void {
        context.ask_window(.{ .maximize = !context.window_state().is_maximized });
    }

    pub fn close(_: *TitleBar, context: *Context) void {
        context.ask_window(.close);
    }

    pub fn describe(bar: *const TitleBar, context: *const Context, builder: *core.Builder) !void {
        const window = context.window_state();
        if (window.has_title_bar or window.is_full_screen) return builder.leaf(.{});
        const theme = &bar.data.theme;
        const taken = window.system_buttons;
        const has_buttons = taken.width == 0;
        try builder.open(.{
            .key = 1,
            .style = .{
                .direction = .row,
                .align_items = .center,
                .height = .{ .points = @max(height, @as(f32, @floatFromInt(taken.height))) },
                .shrink = 0,
                .padding = if (has_buttons)
                    .{ .left = 12 }
                else
                    .{ .left = @floatFromInt(taken.width), .right = 12 },
            },
            .fill = theme.surface,
            .keys = &.{ .moves_window = true },
        });
        try builder.say(.{ .role = .group });
        var title = theme.text_of(true);
        title.has_ellipsis = true;
        try builder.leaf(.{
            .style = .{ .grow = 1, .basis = .{ .points = 0 } },
            .text = .{ .bytes = bar.data.title, .style = title },
        });
        if (has_buttons and !bar.state.only_closes) {
            try bar.open_button(builder, 2, "Minimize", context.on(.minimize));
            try builder.leaf(.{
                .style = .{ .width = .{ .points = mark }, .height = .{ .points = line } },
                .fill = theme.text.color,
            });
            builder.close();
            const larger = if (window.is_maximized) "Restore" else "Maximize";
            try bar.open_button(builder, 3, larger, context.on(.maximize));
            // Smaller when it would become smaller.
            const side: f32 = if (window.is_maximized) mark - 3 else mark;
            try builder.leaf(.{
                .style = .{ .width = .{ .points = side }, .height = .{ .points = side } },
                .border_width = line,
                .border_color = theme.text.color,
            });
            builder.close();
        }
        if (has_buttons) {
            try bar.open_button(builder, 4, "Close", context.on(.close));
            // The letter is much smaller than its line.
            var cross = theme.text_of(true);
            cross.size *= 1.6;
            try builder.leaf(.{ .text = .{ .bytes = "\u{d7}", .style = cross } });
            builder.close();
        }
        builder.close();
    }

    const line = 1.5;

    /// As tall as the bar, so that it is also hit from the edge of the screen.
    fn open_button(
        bar: *const TitleBar,
        builder: *core.Builder,
        key: u64,
        name: []const u8,
        handler: core.Handler,
    ) !void {
        try builder.open(.{
            .key = key,
            .style = .{
                .width = .{ .points = height + 4 },
                .height = .{ .points = height },
                .align_items = .center,
                .justify_content = .center,
            },
            .hovered_fill = bar.data.theme.hovered,
            .on_click = handler,
        });
        try builder.say(.{ .role = .button, .name = name });
    }
};
