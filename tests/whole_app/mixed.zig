//! An app that has at once what is usually tried alone: windows that open and close, views that are
//! made and destroyed, menus, a dialog, tooltips, lists, things that are dragged, and what moves.
//! Only for `whole_app.zig`, which uses it at random.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const cards_max = 6;
const cards_at_start = 3;
const windows_max = 3;

pub const size: gpuzi.Size = .{ .width = 640, .height = 480 };
/// Of each window after the first one.
pub const side_size: gpuzi.Size = .{ .width = 240, .height = 300 };
pub const windows = windows_max;
pub const thumb = theme.border;

pub const options: gpuzi.Ui.Options = .{
    .entities = &.{
        .of(Desk, 1),
        .of(Card, cards_max),
        .of(Side, 1),
        .of(Where, 1),
        .of(Question, 1),
        .of(gpuzi.Button, 7),
        .of(gpuzi.Dialog, 1),
        .of(gpuzi.MenuButton, 1),
        .of(gpuzi.ContextMenu, 1),
        .of(gpuzi.Menu, 3),
        .of(gpuzi.Tooltip, 1),
        .of(gpuzi.TooltipText, 1),
        .of(gpuzi.Select, 1),
        .of(gpuzi.SelectList, 1),
        .of(gpuzi.Slider, 1),
        .of(gpuzi.TextField, 1),
    },
    .windows = windows_max,
    .limits = .{ .nodes = 1_024, .keys = 256 },
};

const Choice = enum(u32) { add, remove, ask, window, last_row, copy, paste };

/// How many times each thing happened, so that the check knows that the person got to all of them.
pub const Reached = enum {
    add,
    remove,
    ask,
    answered,
    window,
    last_row,
    pasted,
    dragged,
    dropped,
    slid,
    rows,
    focused,
};
pub var reached: std.EnumArray(Reached, u64) = .initFill(0);

fn reach(what: Reached) void {
    reached.getPtr(what).* += 1;
}

const entries = [_]gpuzi.MenuEntry{
    item("Add a card", .add),
    item("Ask now", .ask),
    item("Open a window", .window),
    item("Remove a card", .remove),
    .separator,
    .{ .submenu = .{ .label = "More", .entries = &.{
        item("Ask", .ask),
        item("Another window", .window),
        item("One more card", .add),
    } } },
    item("The last row", .last_row),
    item("Copy", .copy),
    item("Paste", .paste),
};

fn item(label: []const u8, choice: Choice) gpuzi.MenuEntry {
    return .{ .item = .{ .label = label, .choice = @backingInt(choice) } };
}

/// It may be destroyed while it is pressed, dragged, or has the focus.
const Card = struct {
    const Context = gpuzi.Context(Card);

    state: struct {
        desk: gpuzi.Entity(Desk),
        number: u32,
        clicks: u32 = 0,
        is_over: bool = false,
        lift: gpuzi.Spring(f32) = .at_rest(0),
    },

    pub fn click(card: *Card, context: *Context) void {
        card.state.clicks +|= 1;
        card.state.lift.go(if (card.state.clicks % 2 == 1) 6 else 0, context.now_ns(), .{});
        context.notify();
    }

    /// The view of the desk destroys this one while it still hears the click.
    pub fn close(card: *Card, context: *Context) void {
        context.tell(card.state.desk.on_with(.remove_card, card.state.number));
    }

    pub fn drag(_: *Card, context: *Context) void {
        if (context.start_drag(.{ .text = "a card" })) reach(.dragged);
    }

    pub fn drop(card: *Card, context: *Context) void {
        reach(.dropped);
        card.state.clicks +|= @intCast(context.told().len);
        context.notify();
    }

    pub fn over(card: *Card, context: *Context, hovered: gpuzi.Hovered) void {
        card.state.is_over = hovered.is_over;
        context.notify();
    }

    pub fn describe(card: *const Card, context: *const Context, builder: *gpuzi.Builder) !void {
        const state = &card.state;
        const now_ns = context.now_ns();
        if (state.lift.is_moving(now_ns)) context.next_frame();
        var room: [32]u8 = undefined;
        // Asking who has the focus is what makes a view hear when it moves.
        const has_focus = if (context.focus()) |id|
            id.key == 1 and std.meta.eql(id.view, context.entity.handle)
        else
            false;
        if (has_focus) reach(.focused);
        const said = std.fmt.bufPrint(&room, "card {d}: {d}{s}", .{
            state.number, state.clicks, if (has_focus) " here" else "",
        }) catch unreachable;
        try builder.open(.{
            .key = 1,
            .style = .{ .direction = .row, .gap = 8, .padding = .all(6) },
            .fill = if (state.is_over) theme.accent else theme.surface,
            .hovered_fill = theme.hovered,
            .on_click = context.on(.click),
            .keys = &.{
                .takes_focus = true,
                .on_drag_out = context.on(.drag),
                .on_drop = context.on(.drop),
                .on_drop_over = context.on_hover(.over, 0),
            },
            .paint = &.{ .pose = .{ .y = -state.lift.value(now_ns) } },
        });
        try builder.say(.{ .role = .button, .name = said });
        try builder.leaf(.{ .text = .{ .bytes = said, .style = theme.text } });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .padding = .{ .left = 8, .right = 8 } },
            .on_click = context.on(.close),
            .text = .{ .bytes = "x", .style = theme.text },
        });
        builder.close();
    }
};

/// Who has the focus, for somebody else: the view that gets it is always described again, and this
/// one only when it hears of it.
const Where = struct {
    const Context = gpuzi.Context(Where);

    state: struct {} = .{},

    pub fn describe(_: *const Where, context: *const Context, builder: *gpuzi.Builder) !void {
        var room: [48]u8 = undefined;
        const said = if (context.focus()) |id|
            std.fmt.bufPrint(&room, "at {d}: {d}", .{ id.view.index, id.key }) catch unreachable
        else
            "nowhere";
        try builder.leaf(.{ .text = .{ .bytes = said, .style = theme.text } });
    }
};

/// What the other windows show. Both show the same one.
const Side = struct {
    const Context = gpuzi.Context(Side);

    state: struct {
        desk: gpuzi.Entity(Desk),
        close: gpuzi.Entity(gpuzi.Button),
        chosen: ?u32 = null,
    },

    /// It reads the desk, which does not make it listen to it.
    pub fn changed(_: *Side, context: *Context) void {
        context.notify();
    }

    pub fn choose(side: *Side, context: *Context, row: u32) void {
        reach(.rows);
        side.state.chosen = row;
        context.notify();
    }

    pub fn shut(_: *Side, context: *Context) void {
        for (1..windows_max) |index| context.close_window(.of(index));
    }

    pub fn describe(side: *const Side, context: *const Context, builder: *gpuzi.Builder) !void {
        const count = context.read(side.state.desk).?.state.rows;
        try builder.open(.{ .style = .{ .padding = .all(8), .gap = 8, .grow = 1 } });
        try builder.leaf(.{ .view = side.state.close.view() });
        const rows = try builder.open_measured_rows(.{
            .key = 1,
            .style = .{ .grow = 1, .basis = .{ .points = 0 }, .min_height = .{ .points = 0 } },
            .scroll = &.{ .thumb = theme.border },
        }, .{ .count = count, .least_height = 20, .stays = .at_its_end });
        for (rows.first..rows.end) |index| {
            const row: u32 = @intCast(index);
            var room: [32]u8 = undefined;
            const said = std.fmt.bufPrint(&room, "row {d}", .{row}) catch unreachable;
            try builder.leaf(.{
                .key = 2 + index,
                .style = .{ .padding = .all(@floatFromInt(2 + row % 5 * 3)) },
                .fill = if (side.state.chosen == row) theme.accent else .transparent,
                .on_click = context.on_with(.choose, row),
                .text = .{ .bytes = said, .style = theme.text },
            });
        }
        builder.close();
        builder.close();
    }
};

const Question = struct {
    const Context = gpuzi.Context(Question);

    state: struct { yes: gpuzi.Entity(gpuzi.Button), no: gpuzi.Entity(gpuzi.Button) },

    pub fn describe(
        question: *const Question,
        _: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .direction = .row, .gap = 8 } });
        try builder.leaf(.{ .view = question.state.yes.view() });
        try builder.leaf(.{ .view = question.state.no.view() });
        builder.close();
    }
};

pub const Desk = struct {
    const Context = gpuzi.Context(Desk);
    const row_height = 22;

    state: struct {
        cards: [cards_max]?gpuzi.Entity(Card) = @splat(null),
        made: u32 = 0,
        rows: u32 = 40,
        ticks: u32 = 0,
        dialog: ?gpuzi.Entity(gpuzi.Dialog) = null,
        parts: ?Parts = null,
    } = .{},

    const Parts = struct {
        menu: gpuzi.Entity(gpuzi.MenuButton),
        around: gpuzi.Entity(gpuzi.ContextMenu),
        select: gpuzi.Entity(gpuzi.Select),
        slider: gpuzi.Entity(gpuzi.Slider),
        field: gpuzi.Entity(gpuzi.TextField),
        question: gpuzi.Entity(Question),
        side: gpuzi.Entity(Side),
        where: gpuzi.Entity(Where),
    };

    pub fn choose(desk: *Desk, context: *Context, choice: Choice) void {
        switch (choice) {
            .add => desk.add_card(context),
            .remove => for (desk.state.cards) |some| {
                const card = some orelse continue;
                break desk.remove_card(context, context.read(card).?.state.number);
            },
            .ask => desk.ask(context),
            .window => desk.open_side(context),
            .last_row => {
                reach(.last_row);
                context.reveal_row(1, desk.state.rows - 1);
            },
            .copy => context.copy("copied from the desk"),
            .paste => context.ask_paste(context.on(.pasted)),
        }
        context.notify();
    }

    pub fn pasted(desk: *Desk, context: *Context, _: gpuzi.PasteAnswer) void {
        reach(.pasted);
        desk.state.rows += @intCast(@min(context.told().len, 3));
        desk.changed(context);
    }

    fn changed(desk: *Desk, context: *Context) void {
        context.notify();
        context.tell(desk.state.parts.?.side.on(.changed));
    }

    fn add_card(desk: *Desk, context: *Context) void {
        const place = for (&desk.state.cards) |*card| {
            if (card.* == null) break card;
        } else return;
        place.* = context.create(Card, .{ .state = .{
            .desk = context.entity,
            .number = desk.state.made,
        } }) catch return;
        desk.state.made += 1;
        reach(.add);
        // One without room only changes the rows later.
        _ = context.timers().after(context.on(.tick), 300 * std.time.ns_per_ms) catch return;
    }

    pub fn tick(desk: *Desk, context: *Context) void {
        desk.state.ticks +|= 1;
        desk.state.rows = 1 + (desk.state.rows * 7 + desk.state.ticks) % 200;
        desk.changed(context);
    }

    pub fn remove_card(desk: *Desk, context: *Context, number: u32) void {
        for (&desk.state.cards) |*place| {
            const card = place.* orelse continue;
            if (context.read(card).?.state.number != number) continue;
            reach(.remove);
            _ = context.destroy(card);
            place.* = null;
        }
        context.notify();
    }

    fn open_side(desk: *Desk, context: *Context) void {
        reach(.window);
        const which = 1 + desk.state.made % (windows_max - 1);
        context.open_window(.of(which), desk.state.parts.?.side, .{
            .title = "Side",
            .size = side_size,
        });
    }

    fn ask(desk: *Desk, context: *Context) void {
        if (desk.state.dialog != null) return;
        reach(.ask);
        desk.state.dialog = context.create(gpuzi.Dialog, .{
            .state = .{ .on_close = context.on(.answered), .closes_outside = true },
            .data = .{ .title = "Sure?", .content = desk.state.parts.?.question.view() },
        }) catch return;
    }

    pub fn answered(desk: *Desk, context: *Context) void {
        const dialog = desk.state.dialog orelse return;
        reach(.answered);
        desk.state.dialog = null;
        _ = context.destroy(dialog);
        context.notify();
    }

    pub fn slide(desk: *Desk, context: *Context, value: f32) void {
        reach(.slid);
        desk.state.rows = 1 + @as(u32, @intFromFloat(value));
        desk.changed(context);
    }

    pub fn describe(desk: *const Desk, context: *const Context, builder: *gpuzi.Builder) !void {
        const parts = desk.state.parts.?;
        try builder.open(.{ .style = .{ .direction = .row, .gap = 12, .padding = .all(12) } });
        try builder.open(.{ .style = .{ .gap = 8, .width = .{ .points = 300 } } });
        try builder.leaf(.{ .view = parts.where.view() });
        try builder.leaf(.{ .view = parts.menu.view() });
        try builder.leaf(.{ .view = parts.select.view() });
        try builder.leaf(.{ .view = parts.slider.view() });
        try builder.leaf(.{ .view = parts.field.view() });
        try builder.leaf(.{ .view = parts.around.view() });
        for (desk.state.cards) |some| if (some) |card| {
            try builder.leaf(.{ .key = 100 + card.view().index, .view = card.view() });
        };
        builder.close();
        try desk.describe_rows(context, builder);
        if (desk.state.dialog) |dialog| try builder.leaf(.{
            .view = dialog.view(),
            .style = gpuzi.Dialog.over,
        });
        builder.close();
    }

    fn describe_rows(desk: *const Desk, _: *const Context, builder: *gpuzi.Builder) !void {
        const rows = try builder.open_rows(.{
            .key = 1,
            .style = .{ .grow = 1, .min_height = .{ .points = 0 } },
            .scroll = &.{ .thumb = theme.border },
        }, .{ .count = desk.state.rows, .row_height = row_height });
        for (rows.first..rows.end) |index| {
            var room: [32]u8 = undefined;
            const said = std.fmt.bufPrint(&room, "line {d}", .{index}) catch unreachable;
            try builder.leaf(.{
                .key = 1_000 + index,
                .style = .{ .height = .{ .points = row_height } },
                .hovered_fill = theme.hovered,
                .text = .{ .bytes = said, .style = theme.text },
            });
        }
        builder.close();
    }
};

pub fn open(ui: *gpuzi.Ui, gpa: std.mem.Allocator) !void {
    const desk = try ui.create(Desk, .{});
    const label = try button(ui, "Under a menu and a tooltip");
    const tooltip = try ui.create(gpuzi.Tooltip, .{
        .data = .{ .content = label.view(), .text = "It says more" },
    });
    const yes = try button(ui, "Yes");
    const no = try button(ui, "No");
    const shut = try button(ui, "Close them");
    var made: gpuzi.TextField = try .init(gpa, .{
        .bytes_max = 64,
        .placeholder = "Something",
        .text = theme.text,
    });
    const field = ui.create(gpuzi.TextField, made) catch |failure| {
        made.deinit();
        return failure;
    };
    const side = try ui.create(Side, .{ .state = .{ .desk = desk, .close = shut } });
    const parts: Desk.Parts = .{
        .menu = try ui.create(gpuzi.MenuButton, .{
            .data = .{ .label = "Do", .menu = .{ .entries = &entries } },
        }),
        .around = try ui.create(gpuzi.ContextMenu, .{
            .data = .{ .content = tooltip.view(), .menu = .{ .entries = &entries } },
        }),
        .select = try ui.create(gpuzi.Select, .{
            .data = .{ .options = &.{ "one", "two", "three", "four" }, .name = "Which" },
        }),
        .slider = try ui.create(gpuzi.Slider, .{
            .state = .{ .value = 20, .min = 0, .max = 300, .step = 5 },
            .data = .{ .name = "Rows", .width = 200 },
        }),
        .field = field,
        .question = try ui.create(Question, .{ .state = .{ .yes = yes, .no = no } }),
        .side = side,
        .where = try ui.create(Where, .{}),
    };
    tie(ui, desk, parts, .{ yes, no }, shut);
    // Few people make one before they do something else, and most of what can happen needs them.
    for (0..cards_at_start) |index| {
        const card = try ui.create(Card, .{
            .state = .{ .desk = desk, .number = @intCast(index) },
        });
        var lease = ui.lease(desk).?;
        defer lease.release();
        lease.value.state.cards[index] = card;
        lease.value.state.made += 1;
    }
    ui.show(desk);
}

fn button(ui: *gpuzi.Ui, label: []const u8) !gpuzi.Entity(gpuzi.Button) {
    return ui.create(gpuzi.Button, .{ .data = .{ .label = label } });
}

fn tie(
    ui: *gpuzi.Ui,
    desk: gpuzi.Entity(Desk),
    parts: Desk.Parts,
    answers: [2]gpuzi.Entity(gpuzi.Button),
    shut: gpuzi.Entity(gpuzi.Button),
) void {
    var root = ui.lease(desk).?;
    root.value.state.parts = parts;
    root.release();
    for (answers) |each| set_press(ui, each, desk.on(.answered));
    set_press(ui, shut, parts.side.on(.shut));
    // The menus keep a choice as a number, and the function takes the enum.
    const chosen = desk.on(.choose).by_number();
    var menu = ui.lease(parts.menu).?;
    menu.value.state.on_choose = chosen;
    menu.release();
    var around = ui.lease(parts.around).?;
    around.value.state.on_choose = chosen;
    around.release();
    var slider = ui.lease(parts.slider).?;
    slider.value.state.on_change = desk.on(.slide);
    slider.release();
}

fn set_press(ui: *gpuzi.Ui, which: gpuzi.Entity(gpuzi.Button), handler: gpuzi.Handler) void {
    var lease = ui.lease(which).?;
    defer lease.release();
    lease.value.state.on_press = handler;
}
