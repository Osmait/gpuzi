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
    pub const Data = struct {
        title: []const u8,
        theme: Theme = .{},
        /// The three at the right, or the ones that the person chose for every window. The second
        /// one needs `sources.desktop`.
        buttons: enum { all, of_desktop } = .all,
    };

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
        const buttons: stdx.TitleButtons = if (!has_buttons)
            .{ .right = @splat(.none) }
        else if (bar.data.buttons == .of_desktop) context.title_buttons() else .{};
        try builder.open(.{
            .key = 1,
            .style = .{
                .direction = .row,
                .align_items = .center,
                .height = .{ .points = @max(height, @as(f32, @floatFromInt(taken.height))) },
                .shrink = 0,
                .padding = if (has_buttons)
                    .{
                        .left = if (buttons.left[0] == .none) 12 else 0,
                        .right = if (buttons.right[0] == .none) 12 else 0,
                    }
                else
                    .{ .left = @floatFromInt(taken.width), .right = 12 },
            },
            .fill = theme.surface,
            .keys = &.{ .moves_window = true },
        });
        try builder.say(.{ .role = .group });
        try bar.describe_buttons(context, builder, buttons.left);
        var title = theme.text_of(true);
        title.has_ellipsis = true;
        try builder.leaf(.{
            .style = .{ .grow = 1, .basis = .{ .points = 0 } },
            .text = .{ .bytes = bar.data.title, .style = title },
        });
        try bar.describe_buttons(context, builder, buttons.right);
        builder.close();
    }

    fn describe_buttons(
        bar: *const TitleBar,
        context: *const Context,
        builder: *core.Builder,
        side: stdx.TitleButtons.Side,
    ) !void {
        for (side) |button| switch (button) {
            .none => return,
            .minimize => if (!bar.state.only_closes) try bar.describe_minimize(context, builder),
            .maximize => if (!bar.state.only_closes) try bar.describe_maximize(context, builder),
            .close => try bar.describe_close(context, builder),
        };
    }

    fn describe_minimize(
        bar: *const TitleBar,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        try bar.open_button(builder, 2, "Minimize", context.on(.minimize));
        try builder.leaf(.{
            .style = .{ .width = .{ .points = mark }, .height = .{ .points = line } },
            .fill = bar.data.theme.text.color,
        });
        builder.close();
    }

    fn describe_maximize(
        bar: *const TitleBar,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        const is_maximized = context.window_state().is_maximized;
        const name = if (is_maximized) "Restore" else "Maximize";
        try bar.open_button(builder, 3, name, context.on(.maximize));
        // Smaller when it would become smaller.
        const side: f32 = if (is_maximized) mark - 3 else mark;
        try builder.leaf(.{
            .style = .{ .width = .{ .points = side }, .height = .{ .points = side } },
            .border_width = line,
            .border_color = bar.data.theme.text.color,
        });
        builder.close();
    }

    fn describe_close(
        bar: *const TitleBar,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        try bar.open_button(builder, 4, "Close", context.on(.close));
        // The letter is much smaller than its line.
        var cross = bar.data.theme.text_of(true);
        cross.size *= 1.6;
        try builder.leaf(.{ .text = .{ .bytes = "\u{d7}", .style = cross } });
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
