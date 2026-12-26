//! A question or a small form over the window, which has to be answered before anything else
//! (`core.Keys.is_modal`).

const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const ControlAction = @import("controls.zig").ControlAction;
const Theme = @import("controls.zig").Theme;
const key = @import("controls.zig").key;

/// Around a view of the app. While it is described nothing else in the window takes input: tab goes
/// around inside of it, and when it is gone the focus is where it was. The app makes it to open it,
/// describes it last in the view of the window, with `over` as its style, and destroys it to close
/// it, with the view that it shows.
///
/// What tab comes to first in it has the focus when it opens, or what the app asks it for. The keys
/// that close something are told to `on_close`, and the app decides: without that function they do
/// nothing, for what cannot be left without an answer.
pub const Dialog = struct {
    pub const Context = core.Context(Dialog);

    state: struct {
        on_close: ?core.Handler = null,
        /// A click out of it tells `on_close` too.
        closes_outside: bool = false,
    } = .{},
    data: struct {
        /// Over the content, and the name that a screen reader says.
        title: []const u8,
        content: stdx.Handle,
        /// Less in a window that is narrower.
        width: f32 = 400,
        theme: Theme = .{},
        /// Over the rest of the window.
        shade: scene.Color = .{ .red = 0, .green = 0, .blue = 0, .alpha = 128 },
    },

    /// For the element that shows it, which covers the one that it is in.
    pub const over: layout.Style = .{
        .position = .absolute,
        .inset = .{
            .left = .{ .points = 0 },
            .top = .{ .points = 0 },
            .right = .{ .points = 0 },
            .bottom = .{ .points = 0 },
        },
    };

    /// The title belongs to the app, so there is nothing to free.
    pub fn deinit(dialog: *Dialog) void {
        dialog.* = undefined;
    }

    pub fn act(dialog: *Dialog, context: *Context, _: ControlAction) void {
        dialog.leave(context);
    }

    pub fn leave(dialog: *Dialog, context: *Context) void {
        if (dialog.state.on_close) |handler| context.tell(handler);
    }

    pub fn describe(dialog: *const Dialog, context: *const Context, builder: *core.Builder) !void {
        const theme = &dialog.data.theme;
        try builder.open(.{
            .style = .{
                .grow = 1,
                .min_height = .{ .points = 0 },
                .padding = .all(16),
                .align_items = .center,
                .justify_content = .center,
            },
            .fill = dialog.data.shade,
        });
        try builder.open(.{
            .key = key,
            .style = .{
                .width = .{ .points = dialog.data.width },
                .max_width = .{ .percent = 100 },
                .max_height = .{ .percent = 100 },
                .padding = .all(16),
                .gap = 12,
            },
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
            .shadow = .{
                .y = 4,
                .blur = 16,
                .color = .{ .red = 0, .green = 0, .blue = 0, .alpha = 128 },
            },
            .keys = &.{
                .is_modal = true,
                .on_click_outside = if (dialog.state.closes_outside) context.on(.leave) else null,
                .answers = if (dialog.state.on_close != null)
                    context.answers(ControlAction, &.{.close}, .act)
                else
                    null,
            },
        });
        try builder.say(.{ .role = .dialog, .name = dialog.data.title });
        var style = theme.text;
        style.size *= 1.25;
        try builder.leaf(.{ .text = .{ .bytes = dialog.data.title, .style = style } });
        try builder.say(.{ .role = .heading, .level = 1 });
        // In a window that is lower than the dialog the content scrolls, and its title stays. What
        // scrolls is cut at its edges, so they are those of the panel: a ring around a control or
        // a shadow has the same room as without it.
        try builder.open(.{
            .key = key + 1,
            .style = .{
                .min_height = .{ .points = 0 },
                .margin = .{ .left = -16, .right = -16, .top = -8, .bottom = -16 },
                .padding = .{ .left = 16, .right = 16, .top = 8, .bottom = 16 },
            },
            .scroll = &.{ .thumb = theme.border },
        });
        try builder.leaf(.{ .view = dialog.data.content });
        builder.close();
        builder.close();
        builder.close();
    }
};
