//! A button that shows a drawing. Its tooltip says what it does.

const gpuzi = @import("gpuzi");

pub const IconButton = struct {
    pub const Context = gpuzi.Context(IconButton);

    const side = 28;
    const icon_side = 16;

    state: struct { on_press: ?gpuzi.Handler = null } = .{},
    data: struct {
        image: gpuzi.Image,
        /// For who does not see the drawing. It has to stay.
        name: []const u8,
        theme: gpuzi.Theme,
    },

    /// The image belongs to the interface, so there is nothing to free.
    pub fn deinit(button: *IconButton) void {
        button.* = undefined;
    }

    pub fn press(button: *IconButton, context: *Context) void {
        if (button.state.on_press) |handler| context.tell(handler);
    }

    pub fn describe(
        button: *const IconButton,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        const theme = &button.data.theme;
        const has_focus = builder.has_focus(gpuzi.controls_key);
        try builder.leaf(.{
            .key = gpuzi.controls_key,
            .style = .{
                .width = .{ .points = side },
                .height = .{ .points = side },
                .padding = .all((side - icon_side) / 2),
            },
            .hovered_fill = theme.hovered,
            .pointer = .pointer,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = if (has_focus) theme.focus else .transparent,
            .on_click = context.on(.press),
            .keys = &.{ .takes_focus = true },
            .image = button.data.image,
            .tint = theme.text.color,
        });
        try builder.say(.{ .role = .button, .name = button.data.name });
    }
};
