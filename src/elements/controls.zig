//! The controls that every app has (ADR 0036). Each one but the progress bar is an entity with its
//! own view, as `TextField` is, so using one describes only that one again. Each takes the focus
//! with tab, answers the keys that a person expects, works with the mouse alone, and tells the app
//! through a handler.
//!
//! Enter and space press what has the focus, as a click would. The arrows and the other keys of a
//! group or a slider are the actions of `ControlAction`, which `shortcuts` gives the usual keys.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Line = @import("line.zig").Line;

pub const ControlAction = enum {
    previous,
    next,
    first,
    last,
    page_previous,
    page_next,
    close,

    pub const all = std.enums.values(ControlAction);
    /// Of a control that is not open, so that what is around it hears `close`, such as a dialog.
    const moving = all[0..@backingInt(ControlAction.close)];
};

pub const shortcuts = core.shortcuts(ControlAction, .{
    .{ "left", .previous },
    .{ "up", .previous },
    .{ "right", .next },
    .{ "down", .next },
    .{ "home", .first },
    .{ "end", .last },
    .{ "page_up", .page_previous },
    .{ "page_down", .page_next },
    .{ "escape", .close },
});

/// The colors and sizes that the controls share. An app gives its own to match its look.
pub const Theme = struct {
    text: core.Text.Style = .{ .size = 14, .color = .{ .red = 205, .green = 214, .blue = 244 } },
    surface: scene.Color = .{ .red = 49, .green = 50, .blue = 68 },
    hovered: scene.Color = .{ .red = 69, .green = 71, .blue = 90 },
    border: scene.Color = .{ .red = 88, .green = 91, .blue = 112 },
    accent: scene.Color = .{ .red = 137, .green = 180, .blue = 250 },
    /// Over the accent, such as the mark of a check box.
    on_accent: scene.Color = .{ .red = 30, .green = 30, .blue = 46 },
    /// Around what has the focus.
    focus: scene.Color = .{ .red = 180, .green = 190, .blue = 254 },
    /// The text of what cannot be used now.
    disabled: scene.Color = .{ .red = 108, .green = 112, .blue = 134 },
    radius: f32 = 6,
    /// Of a box, a circle or the knob of a switch.
    mark: f32 = 18,
    gap: f32 = 8,
    padding: layout.Edges = .{ .left = 12, .top = 6, .right = 12, .bottom = 6 },

    pub fn text_of(theme: *const Theme, enabled: bool) core.Text.Style {
        var style = theme.text;
        if (!enabled) style.color = theme.disabled;
        style.wraps = false;
        return style;
    }

    pub fn border_of(theme: *const Theme, focused: bool) scene.Color {
        return if (focused) theme.focus else theme.border;
    }
};

/// The key of the element that takes the focus in each control, for `ask_focus`.
pub const key = 1;

/// It is past the end of any list.
const none_chosen = std.math.maxInt(u32);

/// What a control shows besides its state. It is not saved with the state, so it has to stay.
pub const Labeled = struct {
    label: []const u8,
    theme: Theme = .{},
};

pub const Button = struct {
    pub const Context = core.Context(Button);

    state: struct {
        on_press: ?core.Handler = null,
        is_enabled: bool = true,
    } = .{},
    data: Labeled,

    /// The label belongs to the app, so there is nothing to free.
    pub fn deinit(button: *Button) void {
        button.* = undefined;
    }

    pub fn press(button: *Button, context: *Context) void {
        if (!button.state.is_enabled) return;
        if (button.state.on_press) |handler| context.tell(handler);
    }

    pub fn describe(button: *const Button, context: *const Context, builder: *core.Builder) !void {
        const theme = &button.data.theme;
        const enabled = button.state.is_enabled;
        try builder.leaf(.{
            .key = key,
            .style = .{ .padding = theme.padding, .align_self = .start },
            .fill = theme.surface,
            .hovered_fill = if (enabled) theme.hovered else .transparent,
            .pointer = if (enabled) .pointer else .default,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border_of(builder.has_focus(key)),
            .on_click = if (enabled) context.on(.press) else null,
            .keys = if (enabled) &.{ .takes_focus = true } else null,
            .text = .{ .bytes = button.data.label, .style = theme.text_of(enabled) },
        });
        try builder.say(.{ .role = .button, .states = .{ .is_disabled = !enabled } });
    }
};

pub const ToggleLook = enum { check_box, switch_ };

/// Something that is on or off, with a label beside it. A click anywhere on it, enter or space
/// turns it over.
pub fn Toggle(comptime look: ToggleLook) type {
    return struct {
        const Self = @This();
        pub const Context = core.Context(Self);

        state: struct {
            is_on: bool = false,
            /// Run after it turned over, with whether it is on.
            on_change: ?core.HandlerOf(bool) = null,
            is_enabled: bool = true,
        } = .{},
        data: Labeled,

        /// The label belongs to the app, so there is nothing to free.
        pub fn deinit(toggle: *Self) void {
            toggle.* = undefined;
        }

        pub fn flip(toggle: *Self, context: *Context) void {
            if (!toggle.state.is_enabled) return;
            toggle.state.is_on = !toggle.state.is_on;
            context.notify();
            if (toggle.state.on_change) |handler| context.tell(handler.with(toggle.state.is_on));
        }

        pub fn describe(
            toggle: *const Self,
            context: *const Context,
            builder: *core.Builder,
        ) !void {
            const theme = &toggle.data.theme;
            const enabled = toggle.state.is_enabled;
            try builder.open(.{
                .key = key,
                .style = .{ .direction = .row, .align_items = .center, .gap = theme.gap },
                .pointer = if (enabled) .pointer else .default,
                .on_click = if (enabled) context.on(.flip) else null,
                .keys = if (enabled) &.{ .takes_focus = true } else null,
            });
            try builder.say(.{
                .role = if (look == .check_box) .check_box else .switch_,
                .states = .{ .is_checked = toggle.state.is_on, .is_disabled = !enabled },
            });
            const focused = builder.has_focus(key);
            switch (look) {
                .check_box => try add_check_box(builder, theme, toggle.state.is_on, focused),
                .switch_ => try add_switch(builder, theme, toggle.state.is_on, focused),
            }
            try builder.leaf(.{
                .text = .{ .bytes = toggle.data.label, .style = theme.text_of(enabled) },
            });
            builder.close();
        }
    };
}

pub const CheckBox = Toggle(.check_box);
pub const Switch = Toggle(.switch_);

/// What a control draws beside its label keeps its size when the label is too long.
fn mark_size(width: f32, height: f32) layout.Style {
    return .{ .width = .{ .points = width }, .height = .{ .points = height }, .shrink = 0 };
}

fn add_check_box(builder: *core.Builder, theme: *const Theme, on: bool, focused: bool) !void {
    const side = theme.mark;
    try builder.open(.{
        .style = mark_size(side, side),
        .fill = if (on) theme.accent else theme.surface,
        .radius = theme.radius / 2,
        .border_width = if (on and !focused) 0 else 1.5,
        .border_color = theme.border_of(focused),
    });
    // A tick of two strokes, in the same place at any size.
    if (on) try (Line{
        .points = &.{
            .{ side * 0.24, side * 0.52 },
            .{ side * 0.42, side * 0.70 },
            .{ side * 0.76, side * 0.32 },
        },
        .width = side / 8,
        .color = theme.on_accent,
    }).add(builder);
    builder.close();
}

fn add_switch(builder: *core.Builder, theme: *const Theme, on: bool, focused: bool) !void {
    const height = theme.mark;
    const knob = height - 6;
    var style = mark_size(height * 1.8, height);
    style.padding = .all(3);
    style.direction = .row;
    style.justify_content = if (on) .end else .start;
    try builder.open(.{
        .style = style,
        .fill = if (on) theme.accent else theme.surface,
        .radius = height / 2,
        .border_width = 1,
        .border_color = theme.border_of(focused),
    });
    try builder.leaf(.{
        .style = .{ .width = .{ .points = knob }, .height = .{ .points = knob } },
        .fill = if (on) theme.on_accent else theme.text.color,
        .radius = knob / 2,
    });
    builder.close();
}

/// One choice among a few, all of them in sight. The group is one stop of tab, and the arrows move
/// the choice, as in every desktop.
pub const RadioGroup = struct {
    pub const Context = core.Context(RadioGroup);
    /// For `chosen`, when nothing is.
    pub const none = none_chosen;

    state: struct {
        /// Or `none`, for a question that nobody has answered.
        chosen: u32 = 0,
        /// Run after the choice changed, with its index.
        on_change: ?core.HandlerOf(u32) = null,
        is_enabled: bool = true,
    } = .{},
    data: struct {
        /// They have to stay. Without any there is nothing to choose.
        options: []const []const u8,
        theme: Theme = .{},
    },

    /// The options belong to the app, so there is nothing to free.
    pub fn deinit(group: *RadioGroup) void {
        group.* = undefined;
    }

    pub fn choose(group: *RadioGroup, context: *Context, index: u32) void {
        if (!group.state.is_enabled or group.data.options.len == 0) return;
        const chosen = @min(index, group.data.options.len - 1);
        if (chosen == group.state.chosen) return;
        group.state.chosen = @intCast(chosen);
        context.notify();
        if (group.state.on_change) |handler| context.tell(handler.with(group.state.chosen));
    }

    pub fn act(group: *RadioGroup, context: *Context, action: ControlAction) void {
        const last: u32 = @intCast(group.data.options.len -| 1);
        const chosen = group.state.chosen;
        group.choose(context, switch (action) {
            .previous => if (chosen == 0 or chosen > last) last else chosen - 1,
            .next => if (chosen >= last) 0 else chosen + 1,
            .first, .page_previous => 0,
            .last, .page_next => last,
            .close => return,
        });
    }

    pub fn describe(
        group: *const RadioGroup,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        const theme = &group.data.theme;
        const enabled = group.state.is_enabled;
        try builder.open(.{
            .key = key,
            .style = .{ .gap = theme.gap, .align_items = .start },
            .keys = if (enabled) &.{
                .takes_focus = true,
                .answers = context.answers(ControlAction, ControlAction.moving, .act),
            } else null,
        });
        try builder.say(.{ .role = .radio_group, .states = .{ .is_disabled = !enabled } });
        const focused = builder.has_focus(key);
        for (group.data.options, 0..) |option, index| {
            const is_chosen = index == group.state.chosen;
            try builder.open(.{
                .key = 2 + index,
                .style = .{ .direction = .row, .align_items = .center, .gap = theme.gap },
                .pointer = if (enabled) .pointer else .default,
                .on_click = if (enabled) context.on_with(.choose, @intCast(index)) else null,
            });
            try builder.say(.{
                .role = .radio_button,
                .states = .{ .is_checked = is_chosen, .is_disabled = !enabled },
            });
            const side = theme.mark;
            var style = mark_size(side, side);
            style.padding = .all(side / 4);
            try builder.open(.{
                .style = style,
                .fill = theme.surface,
                .radius = side / 2,
                .border_width = 1.5,
                .border_color = if (is_chosen) theme.accent else theme.border_of(focused),
            });
            if (is_chosen) try builder.leaf(.{
                .style = .{ .grow = 1 },
                .fill = theme.accent,
                .radius = side / 4,
            });
            builder.close();
            try builder.leaf(.{ .text = .{ .bytes = option, .style = theme.text_of(enabled) } });
            builder.close();
        }
        builder.close();
    }
};

/// One choice among many, shown as the one chosen, with a list that opens under it over everything
/// else. Closed, the arrows change the choice at once. Open, they move the one that enter or space
/// chooses, and escape closes it as it was. Page up and page down go as far as the list shows at
/// once. A click on it opens the list, a click on an option chooses it, and a click anywhere else
/// closes it as it was.
///
/// The open list is a `SelectList` of its own, made when it opens and destroyed when it closes, so
/// an app gives room for as many lists as selects may be open at once.
pub const Select = struct {
    pub const Context = core.Context(Select);
    /// For `chosen`, when nothing is.
    pub const none = none_chosen;

    state: struct {
        /// Or `none`, and then it shows no option.
        chosen: u32 = 0,
        /// The one that enter chooses while it is open.
        highlighted: u32 = 0,
        list: ?core.Entity(SelectList) = null,
        /// Run after the choice changed, with its index.
        on_change: ?core.HandlerOf(u32) = null,
        is_enabled: bool = true,
    } = .{},
    data: struct {
        /// They have to stay. Without any it does not open. `set_options` changes them.
        options: []const []const u8,
        /// What it chooses, for who does not see what is around it. It has to stay.
        name: []const u8 = "",
        width: f32 = 160,
        theme: Theme = .{},
    },

    /// Nobody else knows of the list.
    pub fn before_destroy(select: *Select, context: *Context) void {
        select.close(context);
    }

    /// The options belong to the app, so there is nothing to free.
    pub fn deinit(select: *Select) void {
        select.* = undefined;
    }

    /// Other options, and which of them is chosen, without telling `on_change`. An open list shows
    /// them at once, with the same one highlighted if it is still there. Nothing looks at the
    /// ones before any more.
    pub fn set_options(
        select: *Select,
        context: *Context,
        options: []const []const u8,
        chosen: u32,
    ) void {
        select.data.options = options;
        select.state.chosen = chosen;
        context.notify();
        if (options.len == 0) return select.close(context);
        {
            var lease = context.lease(select.state.list orelse return) orelse return;
            defer lease.release();
            const list = lease.value;
            const before = list.data.options;
            const highlighted = place_of(options, before, list.state.highlighted) orelse
                first_lit(chosen, options);
            select.state.highlighted = highlighted;
            list.data.options = options;
            list.state = .{
                .highlighted = highlighted,
                .chosen = chosen,
                .pick = list.state.pick,
                .change = list.state.change +% 1,
            };
            lease.context.notify();
        }
        select.show_highlighted(context);
    }

    /// Where an option of another list is in this one. The same place wins over another with the
    /// same name.
    fn place_of(options: []const []const u8, others: []const []const u8, index: u32) ?u32 {
        if (index >= others.len) return null;
        const name = others[index];
        if (index < options.len and std.mem.eql(u8, options[index], name)) return index;
        for (options, 0..) |option, place| {
            if (std.mem.eql(u8, option, name)) return @intCast(place);
        }
        return null;
    }

    /// Whether the open list has other options, because the app wrote `data.options` by itself.
    /// What a row says there is not what its number means here, and the old ones may be gone.
    fn is_list_old(select: *const Select, context: *const Context) bool {
        const list = context.read(select.state.list orelse return false) orelse return false;
        const ours = select.data.options;
        const theirs = list.data.options;
        return ours.ptr != theirs.ptr or ours.len != theirs.len;
    }

    /// A click on an option of the open list.
    pub fn pick(select: *Select, context: *Context, index: u32) void {
        if (select.is_list_old(context)) return select.close(context);
        select.choose(context, index);
    }

    /// A click, enter or space: opens it, or chooses what is highlighted.
    pub fn toggle(select: *Select, context: *Context) void {
        if (select.is_list_old(context)) return select.close(context);
        if (!select.state.is_enabled or select.data.options.len == 0) return;
        if (select.state.list != null) {
            select.choose(context, select.state.highlighted);
            return;
        }
        const highlighted = first_lit(select.state.chosen, select.data.options);
        // Without room for its list it stays closed, and the arrows still change the choice.
        const list = context.create(SelectList, .{
            .state = .{
                .highlighted = highlighted,
                .chosen = select.state.chosen,
                .pick = context.on(.pick),
            },
            .data = .{
                .options = select.data.options,
                .width = select.data.width,
                .theme = select.data.theme,
            },
        }) catch return;
        select.state.list = list;
        select.state.highlighted = highlighted;
        select.show_highlighted(context);
        context.notify();
    }

    pub fn choose(select: *Select, context: *Context, index: u32) void {
        select.close(context);
        if (!select.state.is_enabled or select.data.options.len == 0) return;
        const chosen: u32 = @intCast(@min(index, select.data.options.len - 1));
        if (chosen == select.state.chosen) return;
        select.state.chosen = chosen;
        context.notify();
        if (select.state.on_change) |handler| context.tell(handler.with(chosen));
    }

    pub fn act(select: *Select, context: *Context, action: ControlAction) void {
        if (select.is_list_old(context)) return select.close(context);
        if (select.data.options.len == 0) return;
        const last: u32 = @intCast(select.data.options.len - 1);
        const list = select.state.list orelse {
            return select.choose(context, moved(select.state.chosen, action, last) orelse return);
        };
        select.state.highlighted = moved(select.state.highlighted, action, last) orelse
            return select.close(context);
        if (context.lease(list)) |leased| {
            var lease = leased;
            defer lease.release();
            lease.value.state.highlighted = select.state.highlighted;
            lease.context.notify();
        }
        select.show_highlighted(context);
    }

    /// Where an action goes from an option, or from none. Null for the one that closes.
    fn moved(from: u32, action: ControlAction, last: u32) ?u32 {
        const page = SelectList.rows_shown_max - 1;
        const is_none = from > last;
        return switch (action) {
            .previous => if (is_none) last else from -| 1,
            .next => if (is_none) 0 else @min(from + 1, last),
            .page_previous => if (is_none) 0 else from -| page,
            .page_next => @min(if (is_none) page else from + page, last),
            .first => 0,
            .last => last,
            .close => null,
        };
    }

    /// The one that is lit when the list opens.
    fn first_lit(chosen: u32, options: []const []const u8) u32 {
        return if (chosen < options.len) chosen else 0;
    }

    /// A long list scrolls to it.
    fn show_highlighted(select: *const Select, context: *Context) void {
        if (select.data.options.len <= SelectList.rows_shown_max) return;
        var lease = context.lease(select.state.list orelse return) orelse return;
        defer lease.release();
        lease.context.reveal_row(SelectList.list_key, select.state.highlighted);
    }

    /// A press outside of the open list.
    pub fn dismiss(select: *Select, context: *Context) void {
        select.close(context);
    }

    fn close(select: *Select, context: *Context) void {
        const list = select.state.list orelse return;
        _ = context.destroy(list);
        select.state.list = null;
        context.notify();
    }

    pub fn describe(select: *const Select, context: *const Context, builder: *core.Builder) !void {
        const theme = &select.data.theme;
        const enabled = select.state.is_enabled;
        const options = select.data.options;
        const chosen = select.state.chosen;
        // The list is of the app, and may have become shorter than what was chosen.
        const shown = if (chosen < options.len) options[chosen] else "";
        try builder.open(.{
            .key = key,
            .style = .{
                .direction = .row,
                .align_items = .center,
                .gap = theme.gap,
                .padding = theme.padding,
                .width = .{ .points = select.data.width },
            },
            .fill = theme.surface,
            .hovered_fill = if (enabled) theme.hovered else .transparent,
            .pointer = if (enabled) .pointer else .default,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border_of(builder.has_focus(key)),
            .on_click = if (enabled) context.on(.toggle) else null,
            .keys = if (enabled) &.{
                .takes_focus = true,
                .answers = if (select.state.list != null)
                    context.answers(ControlAction, ControlAction.all, .act)
                else
                    context.answers(ControlAction, ControlAction.moving, .act),
            } else null,
        });
        try builder.say(.{
            .role = .combo_box,
            .name = select.data.name,
            .states = .{
                .is_disabled = !enabled,
                .can_open = true,
                .is_open = enabled and select.state.list != null,
            },
        });
        var style = theme.text_of(enabled);
        // It is as wide as the app said, so a long option is cut.
        style.has_ellipsis = true;
        try builder.leaf(.{
            .style = .{ .grow = 1 },
            // Without an option it is as tall as with one.
            .text = .{ .bytes = shown, .style = style, .marks = &.{ .keeps_line = true } },
        });
        // A small arrow that points down.
        const side = theme.text.size * 0.6;
        try builder.open(.{ .style = mark_size(side, side) });
        try (Line{
            .points = &.{ .{ 0, side * 0.3 }, .{ side * 0.5, side * 0.75 }, .{ side, side * 0.3 } },
            .width = side / 6,
            .color = style.color,
        }).add(builder);
        builder.close();
        if (select.state.list) |list| try select.describe_list(context, builder, list);
        builder.close();
    }

    fn describe_list(
        select: *const Select,
        context: *const Context,
        builder: *core.Builder,
        list: core.Entity(SelectList),
    ) !void {
        const theme = &select.data.theme;
        const padding = theme.padding;
        const tall = padding.top + padding.bottom + theme.text.size * theme.text.line_height;
        try builder.leaf(.{
            .view = list.view(),
            .floats = true,
            .is_dismissed = !select.state.is_enabled,
            .on_click = context.on(.dismiss),
            .style = .{
                .position = .absolute,
                .inset = .{ .left = .{ .points = 0 }, .top = .{ .points = tall } },
            },
        });
    }
};

/// The list of a `Select` while it is open. Only the select makes one. With more than
/// twelve options it is as tall as twelve and scrolls, and each one has one line.
pub const SelectList = struct {
    pub const Context = core.Context(SelectList);

    /// How many options are seen at once.
    const rows_shown_max = 12;
    const list_key = 1;
    const padding = 4;

    state: struct {
        highlighted: u32,
        chosen: u32,
        /// What a click on an option tells, with the index of the option.
        pick: core.HandlerOf(u32),
        /// Grows when the options are others.
        change: u32 = 0,
    },
    data: struct {
        options: []const []const u8,
        width: f32,
        theme: Theme,
    },

    /// The options belong to the app, so there is nothing to free.
    pub fn deinit(list: *SelectList) void {
        list.* = undefined;
    }

    /// A row, and of which options.
    pub const Pressed = packed struct(u64) { index: u32, change: u32 };

    /// Nothing when the row that was on the screen is not there any more.
    pub fn press(list: *SelectList, context: *Context, pressed: Pressed) void {
        if (pressed.change != list.state.change) return;
        context.tell(list.state.pick.with(pressed.index));
    }

    pub fn describe(
        list: *const SelectList,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        const theme = &list.data.theme;
        const count: u32 = @intCast(list.data.options.len);
        const around = theme.padding;
        const row_height = around.top + around.bottom + theme.text.size * theme.text.line_height;
        var box: core.Element = .{
            .key = list_key,
            .style = .{ .width = .{ .points = list.data.width }, .padding = .all(padding) },
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
            .shadow = .{
                .y = 2,
                .blur = 8,
                .color = .{ .red = 0, .green = 0, .blue = 0, .alpha = 96 },
            },
        };
        var rows: core.Builder.Range = .{ .first = 0, .end = count };
        const is_long = count > rows_shown_max;
        if (is_long) {
            box.style.height = .{ .points = rows_shown_max * row_height + 2 * padding };
            box.scroll = &.{ .thumb = theme.border };
            rows = try builder.open_rows(box, .{ .count = count, .row_height = row_height });
        } else try builder.open(box);
        try builder.say(.{ .role = .list });
        for (rows.first..rows.end) |index| {
            const option = list.data.options[index];
            var style = theme.text_of(true);
            if (index == list.state.chosen) style.color = theme.accent;
            style.wraps = !is_long;
            style.has_ellipsis = is_long;
            try builder.leaf(.{
                .key = 2 + index,
                .style = .{
                    .padding = around,
                    .height = if (is_long) .{ .points = row_height } else .auto,
                },
                .fill = if (index == list.state.highlighted) theme.hovered else .transparent,
                .hovered_fill = theme.hovered,
                .radius = theme.radius / 2,
                .pointer = .pointer,
                .on_click = context.on_with(.press, .{
                    .index = @intCast(index),
                    .change = list.state.change,
                }),
                .text = .{ .bytes = option, .style = style },
            });
            try builder.say(.{
                .role = .list_item,
                .states = .{ .is_chosen = index == list.state.highlighted },
                .row = .{ .index = @intCast(index), .count = count },
            });
        }
        builder.close();
    }
};

/// A number between two others, in steps. The arrows move it one step, page up and page down ten,
/// and home and end to the ends. A press beside its knob puts the value there, one on the knob only
/// takes it, and it follows the pointer while the button is held.
pub const Slider = struct {
    pub const Context = core.Context(Slider);

    state: struct {
        value: f32 = 0,
        min: f32 = 0,
        max: f32 = 1,
        /// Zero is no steps.
        step: f32 = 0,
        /// Run after the value changed, with the new one.
        on_change: ?core.HandlerOf(f32) = null,
        is_enabled: bool = true,
        /// How far from the middle of the knob the pointer took it.
        grip: f32 = 0,
    } = .{},
    data: struct {
        /// What it changes, for who does not see what is around it. It has to stay.
        name: []const u8 = "",
        width: f32 = 200,
        theme: Theme = .{},
    } = .{},

    pub fn deinit(slider: *Slider) void {
        slider.* = undefined;
    }

    /// From one end to the other. Null when there is nowhere to go, as in a video that is still
    /// loading: its ends are the same one, or are not numbers yet.
    fn length(slider: *const Slider) ?f32 {
        const state = &slider.state;
        const way = state.max - state.min;
        return if (std.math.isFinite(way) and way > 0) way else null;
    }

    /// What is shown. The app may say a first value that is not between the ends, or none.
    fn shown(slider: *const Slider) f32 {
        const state = &slider.state;
        if (slider.length() == null) return if (std.math.isFinite(state.value)) state.value else 0;
        if (!std.math.isFinite(state.value)) return state.min;
        return std.math.clamp(state.value, state.min, state.max);
    }

    /// Kept between the ends and on a step.
    fn put(slider: *Slider, context: *Context, wanted: f32) void {
        const state = &slider.state;
        if (slider.length() == null) return;
        if (!state.is_enabled or !std.math.isFinite(wanted)) return;
        var value = std.math.clamp(wanted, state.min, state.max);
        if (slider.has_steps()) value = slider.nearest_step(value);
        if (value == state.value) return;
        state.value = value;
        context.notify();
        if (state.on_change) |handler| context.tell(handler.with(value));
    }

    /// The end is one too, also when the last step does not fit whole.
    fn nearest_step(slider: *const Slider, value: f32) f32 {
        const state = &slider.state;
        const nearest = state.min + @round((value - state.min) / state.step) * state.step;
        const to_end = state.max - value;
        return if (to_end <= @abs(value - nearest)) state.max else @min(nearest, state.max);
    }

    /// Up to `count` steps up, or down when it is less than zero. From between two steps, the first
    /// one goes to the next.
    fn moved(slider: *const Slider, count: f32) f32 {
        const state = &slider.state;
        const value = slider.shown();
        if (!slider.has_steps()) return value + count * (state.max - state.min) / 100;
        const at = (value - state.min) / state.step;
        // What comes out of a division is not exactly a step.
        const is_on_step = @abs(at - @round(at)) <= @max(1e-3, at * 1e-6);
        const from = if (count < 0 and slider.is_past_steps(@round(at)))
            @round(at) + 1
        else if (is_on_step) @round(at) else if (count > 0) @floor(at) else @ceil(at);
        return state.min + (from + count) * state.step;
    }

    /// At the end, when the last step is so short that the division nearly gives the one before.
    fn is_past_steps(slider: *const Slider, step: f32) bool {
        const state = &slider.state;
        if (state.value != state.max) return false;
        const largest = @max(@abs(state.min), @abs(state.max));
        const rounding = 4 * std.math.floatEps(f32) * largest;
        return state.max - (state.min + step * state.step) > rounding;
    }

    /// One that is no number, or so small that nobody could count them, is as if there were none.
    fn has_steps(slider: *const Slider) bool {
        const way = slider.length() orelse return false;
        const step = slider.state.step;
        return step > 0 and std.math.isFinite(step) and std.math.isFinite(way / step);
    }

    /// For who does it by voice.
    pub fn set(slider: *Slider, context: *Context, value: f32) void {
        slider.put(context, value);
    }

    pub fn act(slider: *Slider, context: *Context, action: ControlAction) void {
        const state = slider.state;
        if (slider.length() == null) return;
        slider.put(context, switch (action) {
            .previous => slider.moved(-1),
            .next => slider.moved(1),
            .page_previous => slider.moved(-10),
            .page_next => slider.moved(10),
            .first => state.min,
            .last => state.max,
            .close => return,
        });
    }

    pub fn dragged(slider: *Slider, context: *Context, where: core.Dragged) void {
        // The last move said where it is already.
        if (where.what == .release or where.what == .cancel) return;
        const state = &slider.state;
        const width = slider.data.width;
        const knob = slider.data.theme.mark;
        const x = where.fraction_x() * width;
        // The knob goes from edge to edge, so its middle never gets to them.
        const way = width - knob;
        if (where.what == .press) {
            const from_middle = x - (way * slider.done() + knob / 2);
            const is_on_knob = @abs(from_middle) <= knob / 2;
            state.grip = if (is_on_knob) from_middle else 0;
            // Whoever takes the knob does not move it yet.
            if (is_on_knob) return;
        }
        const part = if (way > 0) (x - state.grip - knob / 2) / way else where.fraction_x();
        slider.put(context, state.min + part * (state.max - state.min));
    }

    /// How much of the way there is up to what is shown, from 0 to 1.
    fn done(slider: *const Slider) f32 {
        const way = slider.length() orelse return 0;
        return (slider.shown() - slider.state.min) / way;
    }

    pub fn describe(slider: *const Slider, context: *const Context, builder: *core.Builder) !void {
        const theme = &slider.data.theme;
        const state = slider.state;
        const width = slider.data.width;
        const knob = theme.mark;
        const value = slider.shown();
        const part = slider.done();
        const has_length = slider.length() != null;
        try builder.open(.{
            .key = key,
            .style = .{ .width = .{ .points = width }, .height = .{ .points = knob } },
            .pointer = if (state.is_enabled) .pointer else .default,
            .keys = if (state.is_enabled) &.{
                .takes_focus = true,
                .answers = context.answers(ControlAction, ControlAction.moving, .act),
                .on_drag = context.on(.dragged),
            } else null,
        });
        try builder.say(.{
            .role = .slider,
            .name = slider.data.name,
            .states = .{ .is_disabled = !state.is_enabled },
            .value = .{
                .now = value,
                .min = if (has_length) state.min else value,
                .max = if (has_length) state.max else value,
                .step = if (slider.has_steps()) state.step else 0,
                .on_set = if (state.is_enabled) context.on(.set) else null,
            },
            .orientation = .horizontal,
        });
        const track = knob / 4;
        const middle = (knob - track) / 2;
        try builder.leaf(.{
            .style = absolute(0, middle, width, track),
            .fill = theme.surface,
            .radius = track / 2,
        });
        try builder.leaf(.{
            .style = absolute(0, middle, width * part, track),
            .fill = if (state.is_enabled) theme.accent else theme.disabled,
            .radius = track / 2,
        });
        try builder.leaf(.{
            .style = absolute((width - knob) * part, 0, knob, knob),
            .fill = theme.text.color,
            .radius = knob / 2,
            .border_width = 2,
            .border_color = if (builder.has_focus(key)) theme.focus else theme.surface,
        });
        builder.close();
    }
};

fn absolute(x: f32, y: f32, width: f32, height: f32) layout.Style {
    return .{
        .position = .absolute,
        .inset = .{ .left = .{ .points = x }, .top = .{ .points = y } },
        .width = .{ .points = width },
        .height = .{ .points = height },
    };
}

/// How much of something is done, from 0 to 1. It only shows, so it is not an entity.
pub const ProgressBar = struct {
    /// One that is not a number is none, as in what is left of something whose size is not known.
    done: f32,
    /// What is being done, for who does not see what is around it.
    name: []const u8 = "",
    width: f32 = 200,
    height: f32 = 6,
    theme: Theme = .{},

    pub fn add(bar: ProgressBar, builder: *core.Builder) error{DescriptionFull}!void {
        const done = if (std.math.isNan(bar.done)) 0 else std.math.clamp(bar.done, 0, 1);
        try builder.open(.{
            .style = .{
                .direction = .row,
                .width = .{ .points = bar.width },
                .height = .{ .points = bar.height },
            },
            .fill = bar.theme.surface,
            .radius = bar.height / 2,
            .clips = true,
        });
        try builder.say(.{ .role = .progress_bar, .name = bar.name, .value = .{ .now = done } });
        if (done > 0) try builder.leaf(.{
            .style = .{ .width = .{ .percent = done * 100 } },
            .fill = bar.theme.accent,
            .radius = bar.height / 2,
        });
        builder.close();
    }
};

test "controls: a progress bar is as full as what is done, and never more" {
    var builder: core.Builder = try .init(std.testing.allocator, .{ .elements = 8 });
    defer builder.deinit(std.testing.allocator);
    const nan = std.math.nan(f32);
    const infinite = std.math.inf(f32);
    const parts = [_]f32{ 0, 0.25, 2, nan, infinite, -infinite };
    for (parts, [_]u32{ 1, 2, 2, 1, 2, 1 }) |done, count| {
        builder.clear();
        try (ProgressBar{ .done = done }).add(&builder);
        try std.testing.expectEqual(count, builder.count);
        if (count == 2) {
            const percent = builder.described[1].element.style.unpack().width.percent;
            try std.testing.expectEqual(@min(done, 1) * 100, percent);
        }
    }
}
