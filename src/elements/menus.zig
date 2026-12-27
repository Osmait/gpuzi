//! Menus and tooltips, over the popups of ADR 0038 (ADR 0043).
//!
//! Each entry of a menu takes the focus, and the pointer gives it too. So what is lit, what enter
//! chooses and what a screen reader has to say are one thing. When a menu closes, the focus goes
//! back to who had it.

const std = @import("std");
const controls = @import("controls.zig");
const core = @import("core");
const layout = @import("layout");
const stdx = @import("stdx");
const Line = @import("line.zig").Line;
const Theme = controls.Theme;
const assert = stdx.assert;
const key = controls.key;

pub const MenuAction = enum {
    previous,
    next,
    first,
    last,
    /// Into the menu of the entry with the focus.
    enter,
    /// Back to the menu that opened this one.
    leave,
    close,
    /// The menu of what has the focus, as the right button does.
    open,

    /// What an open menu answers.
    const inside: []const MenuAction = &.{
        .previous, .next, .first, .last, .enter, .leave, .close,
    };
};

pub const shortcuts = core.shortcuts(MenuAction, .{
    .{ "up", .previous },
    .{ "shift+tab", .previous },
    .{ "down", .next },
    .{ "tab", .next },
    .{ "home", .first },
    .{ "end", .last },
    .{ "right", .enter },
    .{ "left", .leave },
    .{ "escape", .close },
    .{ "menu", .open },
    .{ "shift+f10", .open },
});

pub const MenuEntry = union(enum) {
    item: Item,
    separator,
    submenu: Submenu,

    pub const Item = struct {
        label: []const u8,
        /// What the app is told when it is chosen. It may come from an enum.
        choice: u32,
        /// Only shown. The app has it in its own shortcuts.
        shortcut: []const u8 = "",
        is_enabled: bool = true,
        is_checked: bool = false,
    };

    pub const Submenu = struct {
        label: []const u8,
        entries: []const MenuEntry,
        is_enabled: bool = true,
    };

    fn is_enabled(entry: MenuEntry) bool {
        return switch (entry) {
            .item => |item| item.is_enabled,
            .submenu => |submenu| submenu.is_enabled,
            .separator => false,
        };
    }
};

/// The entries belong to the app and have to stay, as the options of a `Select`. Without any the
/// menu does not open.
pub const MenuContent = struct {
    /// Up to `menu_entries_max`, counting the lines between them. The rest is left out.
    entries: []const MenuEntry,
    width_min: f32 = 160,
    /// A taller one scrolls.
    height_max: f32 = 640,
    theme: Theme = .{},

    fn cut(content: MenuContent) MenuContent {
        const count = content.entries.len;
        if (count <= menu_entries_max) return content;
        stdx.log.warn("a menu has {d} entries, and only the first {d} are in it", .{
            count, menu_entries_max,
        });
        var result = content;
        result.entries = content.entries[0..menu_entries_max];
        return result;
    }
};

/// More than these in one menu are for a list where one can search.
pub const menu_entries_max = 64;

/// A menu while it is open. Only a `MenuButton`, a `ContextMenu` or another menu makes one.
pub const Menu = struct {
    pub const Context = core.Context(Menu);

    state: struct {
        /// How many menus it is inside of.
        depth: u32 = 0,
        /// Of the app, which gets the choice.
        choose: core.HandlerOf(u32),
        /// Closes every menu.
        done: core.Handler,
        /// Closes only this one.
        back: core.Handler,
        /// Tells the menu around this one that the pointer got here.
        reached: ?core.Handler = null,
        child: ?Child = null,
        /// The pointer was here for the last time.
        pointed: u32 = 0,
        timer: ?core.Timer = null,
        /// The keys moved a menu that scrolls, so what comes under a pointer that is still does
        /// not count.
        keys_lead: bool = false,
    },
    data: MenuContent,

    /// The menu of an entry, while it is open.
    pub const Child = struct {
        menu: core.Entity(Menu),
        /// The entry.
        at: u32,
    };

    /// On its way to a submenu the pointer crosses other entries, and they wait this long.
    const wait_ns = 150 * std.time.ns_per_ms;
    /// The keys of the entries come after the one of the menu.
    const key_first = key + 1;
    /// The menu itself hears the pointer too, so that who is behind it does not.
    const nowhere = std.math.maxInt(u32);
    /// Around the entries.
    const padding = 4;
    /// Above and below the line between two entries.
    const beside = 4;

    /// The entries belong to the app, so there is nothing to free.
    pub fn deinit(menu: *Menu) void {
        menu.* = undefined;
    }

    pub fn act(menu: *Menu, context: *Context, action: MenuAction) void {
        switch (action) {
            .previous, .next, .first, .last => menu.move(context, action),
            .enter => {
                const index = menu.focused(context) orelse return;
                if (menu.data.entries[index] == .submenu) menu.open_child(context, index, true);
            },
            .leave => if (menu.state.depth > 0) context.tell(menu.state.back),
            .close => context.tell(menu.state.back),
            .open => {},
        }
    }

    /// The next entry that can be used, going around the end.
    fn move(menu: *Menu, context: *Context, action: MenuAction) void {
        const entries = menu.data.entries;
        const count: u32 = @intCast(entries.len);
        if (count == 0) return;
        const is_back = action == .previous or action == .last;
        const at: ?u32 = switch (action) {
            .previous, .next => menu.focused(context),
            else => null,
        };
        var index = at orelse if (is_back) 0 else count - 1;
        for (0..count) |_| {
            index = if (is_back) (index + count - 1) % count else (index + 1) % count;
            if (entries[index].is_enabled()) break;
        } else return;
        menu.stop_waiting(context);
        menu.close_child(context);
        menu.state.keys_lead = menu.is_tall();
        context.ask_focus(key_first + index);
    }

    /// Whether it does not fit in the height that it may have, so it scrolls.
    fn is_tall(menu: *const Menu) bool {
        const theme = &menu.data.theme;
        const row = theme.padding.top + theme.padding.bottom +
            theme.text.size * theme.text.line_height;
        var height: f32 = 2 * padding;
        for (menu.data.entries) |entry| height += if (entry == .separator) 1 + 2 * beside else row;
        return height > menu.data.height_max;
    }

    fn focused(menu: *const Menu, context: *const Context) ?u32 {
        const id = context.focus() orelse return null;
        if (!std.meta.eql(id.view, context.entity.handle)) return null;
        if (id.key < key_first or id.key >= key_first + menu.data.entries.len) return null;
        return @intCast(id.key - key_first);
    }

    /// The pointer came over an entry, or over the space around them.
    pub fn point(menu: *Menu, context: *Context, hovered: core.Hovered) void {
        if (!hovered.is_over) {
            // It rests on nothing now, so what it was over does not open.
            if (hovered.tag >= menu.data.entries.len or hovered.tag != menu.state.pointed) return;
            if (menu.data.entries[hovered.tag] == .submenu) menu.stop_waiting(context);
            return;
        }
        if (menu.state.reached) |reached| context.tell(reached);
        if (hovered.tag >= menu.data.entries.len or menu.state.keys_lead) return;
        context.ask_focus(key_first + hovered.tag);
        menu.state.pointed = hovered.tag;
        menu.stop_waiting(context);
        if (menu.state.child) |child| {
            if (child.at == hovered.tag) return;
        } else if (menu.data.entries[hovered.tag] != .submenu) return;
        menu.state.timer = context.timers().after(context.on(.settle), wait_ns) catch null;
        if (menu.state.timer == null) menu.settle(context);
    }

    /// The pointer moved over an entry, and leads again.
    pub fn lead(menu: *Menu, context: *Context, index: u32) void {
        if (!menu.state.keys_lead) return;
        menu.state.keys_lead = false;
        menu.point(context, .{ .tag = index, .is_over = true });
    }

    /// The pointer rested on an entry.
    pub fn settle(menu: *Menu, context: *Context) void {
        menu.state.timer = null;
        const index = menu.state.pointed;
        if (menu.data.entries[index] == .submenu) return menu.open_child(context, index, false);
        menu.close_child(context);
    }

    /// The pointer is in the menu of an entry, so the ones that it crossed do not count.
    pub fn keep(menu: *Menu, context: *Context) void {
        menu.stop_waiting(context);
        if (menu.state.reached) |reached| context.tell(reached);
    }

    fn stop_waiting(menu: *Menu, context: *Context) void {
        const timer = menu.state.timer orelse return;
        _ = context.timers().cancel(timer);
        menu.state.timer = null;
    }

    /// A click or enter on an entry.
    pub fn choose(menu: *Menu, context: *Context, index: u32) void {
        if (index >= menu.data.entries.len) return;
        const entry = menu.data.entries[index];
        if (!entry.is_enabled()) return;
        switch (entry) {
            .item => |item| {
                // The focus goes back first, so the app may give it to something else.
                context.tell(menu.state.done);
                context.tell(menu.state.choose.with(item.choice));
            },
            .submenu => menu.open_child(context, index, true),
            .separator => unreachable,
        }
    }

    fn open_child(menu: *Menu, context: *Context, index: u32, takes_focus: bool) void {
        const submenu = menu.data.entries[index].submenu;
        assert(submenu.is_enabled);
        // A window has no popup for more menus inside each other, so this one stays closed.
        if (menu.state.depth + 1 >= core.floats_max) return;
        menu.stop_waiting(context);
        if (menu.child_of(index) == null) {
            menu.close_child(context);
            var content = menu.data;
            content.entries = submenu.entries;
            // Without room for it, it stays closed.
            const child = context.create(Menu, .{
                .state = .{
                    .depth = menu.state.depth + 1,
                    .choose = menu.state.choose,
                    .done = menu.state.done,
                    .back = context.on(.close_submenu),
                    .reached = context.on(.keep),
                },
                .data = content.cut(),
            }) catch return;
            menu.state.child = .{ .menu = child, .at = index };
            context.notify();
        }
        if (!takes_focus) return;
        const child = menu.state.child.?.menu;
        // It starts again, so the menus that were open inside of it are closed.
        if (context.lease(child)) |leased| {
            var lease = leased;
            defer lease.release();
            lease.value.stop_waiting(&lease.context);
            lease.value.close_child(&lease.context);
        }
        focus_first(context, child);
    }

    /// The menu that an entry has open.
    fn child_of(menu: *const Menu, index: u32) ?core.Entity(Menu) {
        const child = menu.state.child orelse return null;
        return if (child.at == index) child.menu else null;
    }

    /// Escape or the left arrow in the menu of an entry, which gets the focus back.
    pub fn close_submenu(menu: *Menu, context: *Context) void {
        const child = menu.state.child orelse return;
        context.ask_focus(key_first + child.at);
        menu.close_child(context);
    }

    fn close_child(menu: *Menu, context: *Context) void {
        const child = menu.state.child orelse return;
        destroy_menus(context, child.menu);
        menu.state.child = null;
        context.notify();
    }

    pub fn describe(menu: *const Menu, context: *const Context, builder: *core.Builder) !void {
        const theme = &menu.data.theme;
        const entries = menu.data.entries;
        assert(entries.len <= menu_entries_max);
        try builder.open(.{
            .key = key,
            .style = .{
                .padding = .all(padding),
                .min_width = .{ .points = menu.data.width_min },
                .max_height = .{ .points = menu.data.height_max },
            },
            .scroll = if (menu.is_tall()) &.{ .thumb = theme.border } else null,
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
            .shadow = .{
                .y = 2,
                .blur = 8,
                .color = .{ .red = 0, .green = 0, .blue = 0, .alpha = 96 },
            },
            .keys = &.{
                .takes_focus = true,
                .answers = context.answers(MenuAction, MenuAction.inside, .act),
                .on_hover = context.on_hover(.point, nowhere),
            },
        });
        try builder.say(.{ .role = .menu });
        const has_marks = for (entries) |entry| {
            if (entry == .item and entry.item.is_checked) break true;
        } else false;
        for (entries, 0..) |entry, index| {
            if (entry == .separator) {
                const side = theme.padding.left;
                try builder.leaf(.{
                    .style = .{
                        .height = .{ .points = 1 },
                        .shrink = 0,
                        .margin = .{ .left = side, .top = beside, .right = side, .bottom = beside },
                    },
                    .fill = theme.border,
                });
                try builder.say(.{ .role = .separator });
                continue;
            }
            try menu.describe_entry(context, builder, @intCast(index), has_marks);
        }
        builder.close();
    }

    fn describe_entry(
        menu: *const Menu,
        context: *const Context,
        builder: *core.Builder,
        index: u32,
        has_marks: bool,
    ) !void {
        const theme = &menu.data.theme;
        const entry = menu.data.entries[index];
        const enabled = entry.is_enabled();
        const child = menu.child_of(index);
        const is_lit = child != null or builder.has_focus(key_first + index);
        const on_move = if (menu.state.keys_lead)
            context.on_with(.lead, index).ignoring(core.Moved)
        else
            null;
        try builder.open(.{
            .key = key_first + index,
            .style = .{
                .direction = .row,
                .align_items = .center,
                .gap = theme.gap,
                .padding = theme.padding,
                .shrink = 0,
            },
            .fill = if (is_lit) theme.hovered else .transparent,
            .radius = theme.radius / 2,
            .pointer = if (enabled) .pointer else .default,
            .on_click = if (enabled) context.on_with(.choose, index) else null,
            .keys = if (enabled) &.{
                .takes_focus = true,
                .on_hover = context.on_hover(.point, index),
                .on_move = on_move,
            } else null,
        });
        const style = theme.text_of(enabled);
        const label = switch (entry) {
            .item => |item| item.label,
            .submenu => |submenu| submenu.label,
            .separator => unreachable,
        };
        const check: []const [2]f32 = &.{ .{ 0.1, 0.55 }, .{ 0.4, 0.85 }, .{ 0.9, 0.2 } };
        const arrow: []const [2]f32 = &.{ .{ 0.3, 0 }, .{ 0.75, 0.5 }, .{ 0.3, 1 } };
        const is_checked = entry == .item and entry.item.is_checked;
        try builder.say(.{
            .role = if (is_checked) .menu_item_check else .menu_item,
            // Without the shortcut, which is a text too.
            .name = label,
            .states = .{
                .is_disabled = !enabled,
                .is_checked = is_checked,
                .can_open = entry == .submenu,
                .is_open = child != null,
            },
        });
        if (has_marks) try sign(builder, style, if (is_checked) check else &.{});
        try builder.leaf(.{ .style = .{ .grow = 1 }, .text = .{ .bytes = label, .style = style } });
        switch (entry) {
            .item => |item| if (item.shortcut.len > 0) try builder.leaf(.{
                .text = .{ .bytes = item.shortcut, .style = theme.text_of(false) },
            }),
            .submenu => try sign(builder, style, arrow),
            .separator => unreachable,
        }
        if (child) |open| try describe_child(builder, open);
        builder.close();
    }

    /// It has no `on_click`: a press outside of every menu is told to who opened the first one.
    fn describe_child(builder: *core.Builder, child: core.Entity(Menu)) !void {
        try builder.leaf(.{
            .view = child.view(),
            .floats = true,
            .style = .{
                .position = .absolute,
                .inset = .{ .left = .{ .percent = 100 }, .top = .{ .points = -4 } },
            },
        });
    }

    /// A small drawing as wide as it is tall. The points are parts of its side.
    fn sign(builder: *core.Builder, style: core.Text.Style, points: []const [2]f32) !void {
        const side = style.size * 0.6;
        try builder.open(.{ .style = .{
            .width = .{ .points = side },
            .height = .{ .points = side },
            .shrink = 0,
        } });
        var placed: [3][2]f32 = undefined;
        for (points, placed[0..points.len]) |from, *to| to.* = .{ from[0] * side, from[1] * side };
        if (points.len > 0) try (Line{
            .points = placed[0..points.len],
            .width = side / 6,
            .color = style.color,
        }).add(builder);
        builder.close();
    }
};

/// A menu and the ones that are open inside it. None of them may be running.
fn destroy_menus(context: anytype, first: core.Entity(Menu)) void {
    var next: ?core.Entity(Menu) = first;
    for (0..core.floats_max) |_| {
        const menu = next orelse return;
        const state = (context.read(menu) orelse return).state;
        if (state.timer) |timer| _ = context.timers().cancel(timer);
        next = if (state.child) |child| child.menu else null;
        _ = context.destroy(menu);
    }
    assert(next == null);
}

/// Of the entries that the menu has, which may be less than the ones that it was given.
fn focus_first(context: anytype, menu: core.Entity(Menu)) void {
    const made = context.read(menu) orelse return;
    const index = for (made.data.entries, 0..) |entry, index| {
        if (entry.is_enabled()) break index;
    } else return context.ask_focus_of(menu, key);
    context.ask_focus_of(menu, Menu.key_first + index);
}

/// The menu that somebody opened, and who had the focus before.
const Opened = struct {
    menu: core.Entity(Menu),
    focus: ?core.ElementId,

    /// Null without room for it, or when there is nothing in it. `done` is what closes it.
    fn open(
        context: anytype,
        content: MenuContent,
        choose: core.HandlerOf(u32),
        done: core.Handler,
    ) ?Opened {
        if (content.entries.len == 0) return null;
        const menu = context.create(Menu, .{
            .state = .{ .choose = choose, .done = done, .back = done },
            .data = content.cut(),
        }) catch return null;
        context.notify();
        return .{ .menu = menu, .focus = context.focus() };
    }

    fn close(opened: Opened, context: anytype) void {
        destroy_menus(context, opened.menu);
        if (opened.focus) |id| context.give_focus(id);
        context.notify();
    }
};

/// A button that opens a menu under it.
pub const MenuButton = struct {
    pub const Context = core.Context(MenuButton);

    state: struct {
        /// Gets the choice. For a function that takes an enum there is `by_number`.
        on_choose: ?core.HandlerOf(u32) = null,
        opened: ?Opened = null,
        is_enabled: bool = true,
    } = .{},
    data: struct {
        label: []const u8,
        menu: MenuContent,
    },

    /// Nobody else knows of the menu.
    pub fn before_destroy(button: *MenuButton, context: *Context) void {
        button.close(context);
    }

    /// The label and the entries belong to the app, so there is nothing to free.
    pub fn deinit(button: *MenuButton) void {
        button.* = undefined;
    }

    pub fn open(button: *MenuButton, context: *Context) void {
        if (!button.state.is_enabled or button.state.opened != null) return;
        const choose = button.state.on_choose orelse return;
        const content = button.data.menu;
        // As a `Select` without options.
        if (content.entries.len == 0) return;
        const opened = Opened.open(context, content, choose, context.on(.close)) orelse return;
        button.state.opened = opened;
        focus_first(context, opened.menu);
    }

    pub fn act(button: *MenuButton, context: *Context, action: MenuAction) void {
        if (action == .open) button.open(context);
    }

    pub fn close(button: *MenuButton, context: *Context) void {
        const opened = button.state.opened orelse return;
        button.state.opened = null;
        opened.close(context);
    }

    pub fn describe(
        button: *const MenuButton,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        const theme = &button.data.menu.theme;
        const enabled = button.state.is_enabled;
        try builder.open(.{
            .key = key,
            .style = .{
                .direction = .row,
                .align_items = .center,
                .align_self = .start,
                .gap = theme.gap,
                .padding = theme.padding,
            },
            .fill = if (button.state.opened != null) theme.hovered else theme.surface,
            .hovered_fill = if (enabled) theme.hovered else .transparent,
            .pointer = if (enabled) .pointer else .default,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border_of(builder.has_focus(key)),
            .on_click = if (enabled) context.on(.open) else null,
            .keys = if (enabled) &.{
                .takes_focus = true,
                .answers = context.answers(MenuAction, &.{.open}, .act),
            } else null,
        });
        try builder.say(.{
            .role = .menu_button,
            .states = .{
                .is_disabled = !enabled,
                .can_open = true,
                .is_open = button.state.opened != null,
            },
        });
        const style = theme.text_of(enabled);
        try builder.leaf(.{ .text = .{ .bytes = button.data.label, .style = style } });
        try Menu.sign(builder, style, &.{ .{ 0, 0.3 }, .{ 0.5, 0.75 }, .{ 1, 0.3 } });
        if (button.state.opened) |opened| try builder.leaf(.{
            .view = opened.menu.view(),
            .floats = true,
            .is_dismissed = !enabled,
            .on_click = context.on(.close),
            .style = .{
                .position = .absolute,
                .inset = .{ .left = .{ .points = 0 }, .top = .{ .percent = 100 } },
            },
        });
        builder.close();
    }
};

/// Around a view: the right button opens a menu there, and so do the keys that open the menu of
/// what has the focus inside of it.
pub const ContextMenu = struct {
    pub const Context = core.Context(ContextMenu);

    state: struct {
        /// Gets the choice. For a function that takes an enum there is `by_number`.
        on_choose: ?core.HandlerOf(u32) = null,
        /// Told right before a press opens it, and not when a key does, so that the app first
        /// chooses what was pressed, which `x` and `y` say, and writes the entries that it has.
        on_open: ?core.Handler = null,
        opened: ?Opened = null,
        /// Where it was pressed, from the corner of what it is around.
        x: f32 = 0,
        y: f32 = 0,
    } = .{},
    data: struct {
        /// The view that it is around.
        content: stdx.Handle,
        menu: MenuContent,
        style: layout.Style = .{},
    },

    /// Nobody else knows of the menu.
    pub fn before_destroy(around: *ContextMenu, context: *Context) void {
        around.close(context);
    }

    /// The entries belong to the app, so there is nothing to free.
    pub fn deinit(around: *ContextMenu) void {
        around.* = undefined;
    }

    pub fn press(around: *ContextMenu, context: *Context, pressed: core.Pressed) void {
        assert(pressed.button == .right);
        if (around.state.opened != null or around.state.on_choose == null) return;
        around.state.x = pressed.x_points();
        around.state.y = pressed.y_points();
        // What is told runs in order, so the app changes the entries before they are taken.
        if (around.state.on_open) |handler| context.tell(handler);
        context.tell(context.on(.open_pressed));
    }

    /// Where it was pressed, once the app knows.
    pub fn open_pressed(around: *ContextMenu, context: *Context) void {
        // Nothing is lit until the pointer comes over an entry, and the arrows work already.
        if (!around.open(context, around.state.x, around.state.y)) return;
        context.ask_focus_of(around.state.opened.?.menu, key);
    }

    pub fn act(around: *ContextMenu, context: *Context, action: MenuAction) void {
        if (action != .open) return;
        const gap = around.data.menu.theme.gap;
        if (!around.open(context, gap, gap)) return;
        focus_first(context, around.state.opened.?.menu);
    }

    fn open(around: *ContextMenu, context: *Context, x: f32, y: f32) bool {
        if (around.state.opened != null) return false;
        const choose = around.state.on_choose orelse return false;
        const content = around.data.menu;
        if (content.entries.len == 0) return false;
        around.state.opened = Opened.open(context, content, choose, context.on(.close));
        around.state.x = x;
        around.state.y = y;
        return around.state.opened != null;
    }

    pub fn close(around: *ContextMenu, context: *Context) void {
        const opened = around.state.opened orelse return;
        around.state.opened = null;
        opened.close(context);
    }

    pub fn describe(
        around: *const ContextMenu,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        try builder.open(.{
            .key = key,
            .style = around.data.style,
            .keys = &.{
                .on_other_press = context.on(.press),
                .presses = .only(.right),
                .answers = context.answers(MenuAction, &.{.open}, .act),
            },
        });
        try builder.leaf(.{ .style = .{ .grow = 1 }, .view = around.data.content });
        if (around.state.opened) |opened| try builder.leaf(.{
            .view = opened.menu.view(),
            .floats = true,
            .on_click = context.on(.close),
            .style = .{
                .position = .absolute,
                .inset = .{
                    .left = .{ .points = around.state.x },
                    .top = .{ .points = around.state.y },
                },
            },
        });
        builder.close();
    }
};

/// Around a view: a short text under it when the pointer rests there. It is a float inside of what
/// it is about, so it goes where that goes, and it lets every press through.
pub const Tooltip = struct {
    pub const Context = core.Context(Tooltip);

    /// How long the pointer may take to go from what it is about to what it shows.
    const way_ns = 300 * std.time.ns_per_ms;

    state: struct {
        bubble: ?core.Entity(TooltipText) = null,
        is_shown: bool = false,
        timer: ?core.Timer = null,
    } = .{},
    data: struct {
        /// The view that it is about.
        content: stdx.Handle,
        text: []const u8 = "",
        /// Shown instead of the text. It belongs to the app.
        view: ?stdx.Handle = null,
        /// The pointer can go to what it shows, and that stays while it is there. For one with
        /// something to click.
        stays: bool = false,
        wait_ns: u64 = 500 * std.time.ns_per_ms,
        style: layout.Style = .{},
        theme: Theme = .{},
    },

    /// Nobody else knows of what it shows, nor of its timer.
    pub fn before_destroy(tooltip: *Tooltip, context: *Context) void {
        tooltip.hide(context);
    }

    /// The text belongs to the app, so there is nothing to free.
    pub fn deinit(tooltip: *Tooltip) void {
        tooltip.* = undefined;
    }

    pub fn point(tooltip: *Tooltip, context: *Context, hovered: core.Hovered) void {
        if (tooltip.data.stays and tooltip.state.is_shown) {
            if (tooltip.state.timer) |timer| _ = context.timers().cancel(timer);
            tooltip.state.timer = null;
            if (hovered.is_over) return;
            tooltip.state.timer = context.timers().after(context.on(.leave), way_ns) catch
                return tooltip.hide(context);
            return;
        }
        tooltip.hide(context);
        if (!hovered.is_over) return;
        // Without a timer free there is no text, which is only a help.
        const wait_ns = tooltip.data.wait_ns;
        tooltip.state.timer = context.timers().after(context.on(.show), wait_ns) catch null;
    }

    pub fn show(tooltip: *Tooltip, context: *Context) void {
        assert(tooltip.state.bubble == null);
        tooltip.state.timer = null;
        if (tooltip.data.view == null) {
            tooltip.state.bubble = context.create(TooltipText, .{ .data = .{
                .text = tooltip.data.text,
                .theme = tooltip.data.theme,
            } }) catch return;
        }
        tooltip.state.is_shown = true;
        context.notify();
    }

    pub fn leave(tooltip: *Tooltip, context: *Context) void {
        tooltip.state.timer = null;
        tooltip.hide(context);
    }

    fn hide(tooltip: *Tooltip, context: *Context) void {
        if (tooltip.state.timer) |timer| _ = context.timers().cancel(timer);
        tooltip.state.timer = null;
        if (!tooltip.state.is_shown) return;
        if (tooltip.state.bubble) |bubble| _ = context.destroy(bubble);
        tooltip.state.bubble = null;
        tooltip.state.is_shown = false;
        context.notify();
    }

    pub fn describe(
        tooltip: *const Tooltip,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        const on_hover = context.on_hover(.point, 0);
        // A press hushes the first one, and one inside of what stays is no reason to close it.
        const keys: core.Keys = if (tooltip.data.stays)
            .{ .on_inside = on_hover }
        else
            .{ .on_hover = on_hover };
        try builder.open(.{ .key = key, .style = tooltip.data.style, .keys = &keys });
        try builder.leaf(.{ .style = .{ .grow = 1 }, .view = tooltip.data.content });
        const view = if (tooltip.state.bubble) |bubble| bubble.view() else tooltip.data.view;
        if (tooltip.state.is_shown) try builder.leaf(.{
            .view = view,
            .floats = true,
            .style = .{
                .position = .absolute,
                .margin = .{ .top = 4 },
                .inset = .{ .left = .{ .points = 0 }, .top = .{ .percent = 100 } },
            },
        });
        builder.close();
    }
};

/// What a `Tooltip` shows. Only the tooltip makes one.
pub const TooltipText = struct {
    state: struct {} = .{},
    data: struct { text: []const u8, theme: Theme },

    /// The text belongs to the app, so there is nothing to free.
    pub fn deinit(bubble: *TooltipText) void {
        bubble.* = undefined;
    }

    pub fn describe(
        bubble: *const TooltipText,
        _: *const core.Context(TooltipText),
        builder: *core.Builder,
    ) !void {
        const theme = &bubble.data.theme;
        try builder.leaf(.{
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
            .text = .{ .bytes = bubble.data.text, .style = theme.text_of(true) },
        });
        try builder.say(.{ .role = .tooltip });
    }
};
