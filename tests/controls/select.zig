//! A select is a list of options, which one is chosen, and which one is lit while it is open.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Input = gpuzi.testing.Input;
const Person = gpuzi.testing.Person;

pub const name = "select";

const actions = 120;
/// How many are seen of a long list, and how far a page goes in it.
const page_rows = 11;

/// Lists that share some of their options, in other places.
const lists = [_][]const []const u8{
    &.{},
    &.{"a"},
    &.{ "a", "b", "c" },
    &.{ "c", "a", "d", "b", "e" },
    &numbered(40, 0),
    &numbered(13, 5),
};

fn numbered(comptime count: u32, comptime first: u32) [count][]const u8 {
    var all: [count][]const u8 = undefined;
    for (&all, first..) |*each, index| each.* = std.fmt.comptimePrint("option {d}", .{index});
    return all;
}

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        select: gpuzi.Entity(gpuzi.Select),
        shows: bool = true,
        told: u32 = 0,
        last: u32 = 0,
    },

    pub fn hear(page: *Page, _: *Context, chosen: u32) void {
        page.state.told += 1;
        page.state.last = chosen;
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        if (page.state.shows) try builder.leaf(.{ .view = page.state.select.view() });
        builder.close();
    }
};

const Model = struct {
    options: []const []const u8,
    chosen: u32 = 0,
    lit: u32 = 0,
    is_open: bool = false,
    told: u32 = 0,
    last: u32 = 0,

    fn choose(model: *Model, index: u32) void {
        model.is_open = false;
        if (model.options.len == 0) return;
        const chosen = @min(index, model.options.len - 1);
        if (chosen == model.chosen) return;
        model.chosen = @intCast(chosen);
        model.told += 1;
        model.last = model.chosen;
    }

    fn first_lit(model: *const Model) u32 {
        return if (model.chosen < model.options.len) model.chosen else 0;
    }

    /// Enter, space or a click on it.
    fn toggle(model: *Model) void {
        if (model.options.len == 0) return;
        if (model.is_open) return model.choose(model.lit);
        model.is_open = true;
        model.lit = model.first_lit();
    }

    fn move(model: *Model, by: i64) void {
        if (model.options.len == 0) return;
        const last: i64 = @intCast(model.options.len - 1);
        const from: i64 = if (model.is_open) model.lit else model.chosen;
        // From none, down goes to the first one and up to the last one.
        const target: i64 = if (from <= last) from + by else switch (by) {
            1 => 0,
            -1 => last,
            else => if (by > 0) @min(by, last) else 0,
        };
        const to: u32 = @intCast(std.math.clamp(target, 0, last));
        if (model.is_open) model.lit = to else model.choose(to);
    }

    fn set(model: *Model, options: []const []const u8, chosen: u32) void {
        const was = if (model.lit < model.options.len) model.options[model.lit] else "";
        model.options = options;
        model.chosen = chosen;
        if (options.len == 0) model.is_open = false;
        if (!model.is_open) return;
        // The same option goes on lit, wherever it is now.
        if (model.lit < options.len and std.mem.eql(u8, options[model.lit], was)) return;
        model.lit = for (options, 0..) |option, index| {
            if (std.mem.eql(u8, option, was)) break @intCast(index);
        } else model.first_lit();
    }
};

const Case = struct {
    ui: *gpuzi.Ui,
    select: gpuzi.Entity(gpuzi.Select),
    page: gpuzi.Entity(Page),
    person: Person,
    model: Model,
    is_enabled: bool = true,
};

pub fn run(gpa: std.mem.Allocator, prng: std.Random) !void {
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = &.{ .of(Page, 1), .of(gpuzi.Select, 1), .of(gpuzi.SelectList, 1) },
    });
    defer ui.deinit(gpa);
    const options = lists[prng.uintLessThan(usize, lists.len)];
    const select = try ui.create(gpuzi.Select, .{ .data = .{ .options = options } });
    const page = try ui.create(Page, .{ .state = .{ .select = select } });
    {
        var lease = ui.lease(select).?;
        defer lease.release();
        lease.value.state.on_change = page.on(.hear);
    }
    ui.show(page);
    var case: Case = .{
        .ui = &ui,
        .select = select,
        .page = page,
        .person = try .init(gpa, &ui),
        .model = .{ .options = options },
    };
    defer case.person.deinit();
    for (0..actions) |_| {
        // One that cannot be used loses it.
        ui.ask_focus(select, gpuzi.controls_key);
        switch (prng.uintLessThan(u32, 20)) {
            0...10 => try strike(&case, prng),
            11...13 => try click_option(&case, prng),
            14...15 => try click(&case),
            16 => try click_outside(&case),
            17 => try change(&case, prng),
            18 => try leave(&case),
            else => try enable(&case),
        }
        if (prng.uintLessThan(u32, 4) == 0) try case.person.does(&.{.pointer_left});
        try check(&case);
    }
}

fn strike(case: *Case, prng: std.Random) !void {
    var ignored = case.model;
    const model = if (case.is_enabled) &case.model else &ignored;
    switch (prng.uintLessThan(u32, 12)) {
        0, 1 => {
            try case.person.presses("up");
            model.move(-1);
        },
        2, 3, 4 => {
            try case.person.presses("down");
            model.move(1);
        },
        5 => {
            try case.person.presses("page_up");
            model.move(-page_rows);
        },
        6 => {
            try case.person.presses("page_down");
            model.move(page_rows);
        },
        7 => {
            try case.person.presses("home");
            model.move(-1_000);
        },
        8 => {
            try case.person.presses("end");
            model.move(1_000);
        },
        9 => {
            try case.person.presses("enter");
            model.toggle();
        },
        10 => {
            try case.person.presses("space");
            model.toggle();
        },
        else => {
            try case.person.presses("escape");
            model.is_open = false;
        },
    }
}

/// On the select itself. It opens it, and a press beside an open list only closes it.
fn click(case: *Case) !void {
    try case.person.clicks_at(20, 10);
    if (case.model.is_open) {
        case.model.is_open = false;
    } else if (case.is_enabled) case.model.toggle();
}

fn click_outside(case: *Case) !void {
    try case.person.clicks_at(600, 550);
    case.model.is_open = false;
}

/// On any of the rows that are seen of the open list.
fn click_option(case: *Case, prng: std.Random) !void {
    const reading = case.ui.reading(.main).?;
    var points: [64]struct { row: u32, at: [2]f32 } = undefined;
    var count: u32 = 0;
    var things = reading.things();
    while (things.next()) |thing| {
        const access = reading.access(thing);
        if (access.role != .list_item) continue;
        const at = reading.click_point(thing) orelse continue;
        points[count] = .{ .row = access.row.?.index, .at = at };
        count += 1;
    }
    if (case.model.is_open and count == 0) return error.NoOptionIsSeen;
    if (count == 0) return;
    const chosen = points[prng.uintLessThan(u32, count)];
    try case.person.clicks_at(chosen.at[0], chosen.at[1]);
    case.model.choose(chosen.row);
}

/// The app has other options now, and sometimes says that none of them is chosen.
fn change(case: *Case, prng: std.Random) !void {
    const options = lists[prng.uintLessThan(usize, lists.len)];
    const is_none = options.len == 0 or prng.uintLessThan(u32, 4) == 0;
    const chosen = if (is_none)
        gpuzi.Select.none
    else
        prng.uintLessThan(u32, @intCast(options.len));
    {
        var lease = case.ui.lease(case.select).?;
        defer lease.release();
        lease.value.set_options(&lease.context, options, chosen);
    }
    try case.person.does(&.{});
    case.model.set(options, chosen);
}

/// The page shows something else and comes back, and then the list is not open.
fn leave(case: *Case) !void {
    for ([_]bool{ false, true }) |shows| {
        {
            var lease = case.ui.lease(case.page).?;
            defer lease.release();
            lease.value.state.shows = shows;
            lease.context.notify();
        }
        try case.person.does(&.{});
        case.model.is_open = false;
        try check(case);
    }
    case.ui.ask_focus(case.select, gpuzi.controls_key);
}

fn enable(case: *Case) !void {
    case.is_enabled = !case.is_enabled;
    {
        var lease = case.ui.lease(case.select).?;
        defer lease.release();
        lease.value.state.is_enabled = case.is_enabled;
        lease.context.notify();
    }
    try case.person.does(&.{});
    if (!case.is_enabled) case.model.is_open = false;
}

fn check(case: *Case) !void {
    const model = &case.model;
    const state = &case.ui.read(case.select).?.state;
    const page = &case.ui.read(case.page).?.state;
    errdefer {
        std.debug.print("controls: of {d} options, {d} is chosen, {d} lit, open {}, told {d}\n", .{
            model.options.len, model.chosen, model.lit, model.is_open, model.told,
        });
        std.debug.print("  and in the select {d}, {d}, {}, told {d}\n", .{
            state.chosen, state.highlighted, state.list != null, page.told,
        });
    }
    if (state.chosen != model.chosen) return error.ChosenDiffers;
    if (page.told != model.told or page.last != model.last) return error.ToldDiffers;
    if ((state.list != null) != model.is_open) return error.OpenDiffers;
    if (model.is_open and state.highlighted != model.lit) return error.LitDiffers;
    const reading = case.ui.reading(.main).?;
    var lit: u32 = 0;
    var things = reading.things();
    while (things.next()) |thing| {
        const access = reading.access(thing);
        if (access.role != .list_item) continue;
        if (!model.is_open) return error.ClosedListIsSeen;
        const row = access.row orelse return error.RowWithoutPlace;
        if (row.count != model.options.len) return error.RowsOfAnotherList;
        var room: [64]u8 = undefined;
        const said = reading.name(thing, &room);
        if (!std.mem.eql(u8, said, model.options[row.index])) return error.RowSaysAnother;
        if (!access.states.is_chosen) continue;
        if (row.index != model.lit) return error.AnotherIsLit;
        if (reading.click_point(thing) == null) return error.LitIsNotSeen;
        lit += 1;
    }
    if (lit != @intFromBool(model.is_open)) return error.LitIsNotSeen;
}
