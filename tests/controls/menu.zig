//! A menu is a tree of entries, and what is open is a path in it. Whoever moves in it goes over the
//! entries that can be used and round at the ends.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Person = gpuzi.testing.Person;
const MenuEntry = gpuzi.MenuEntry;

pub const name = "menu";

const actions = 120;
const entries_max = 6;
/// One more than there is room for in a window, so that the last one never opens.
const depth_max = 5;
/// How many menus the popups of a window let open inside of each other.
const open_max = 4;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        button: gpuzi.Entity(gpuzi.MenuButton),
        shows: bool = true,
        told: u32 = 0,
        last: u32 = 0,
    },

    pub fn hear(page: *Page, _: *Context, choice: u32) void {
        page.state.told += 1;
        page.state.last = choice;
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        if (page.state.shows) try builder.leaf(.{ .view = page.state.button.view() });
        builder.close();
    }
};

const Model = struct {
    entries: []const MenuEntry,
    path: [open_max]Level = undefined,
    /// None is open when it is zero.
    depth: u32 = 0,
    /// For how many there is room among the entities of the app.
    room: u32,
    told: u32 = 0,
    last: u32 = 0,

    const Level = struct { entries: []const MenuEntry, lit: ?u32 };

    fn top(model: *Model) *Level {
        return &model.path[model.depth - 1];
    }

    fn open(model: *Model, entries: []const MenuEntry) void {
        if (model.depth == @min(open_max, model.room)) return;
        const lit = for (entries, 0..) |entry, index| {
            if (is_enabled(entry)) break @as(u32, @intCast(index));
        } else null;
        model.path[model.depth] = .{ .entries = entries, .lit = lit };
        model.depth += 1;
    }

    /// Enter, or a click on what is lit.
    fn choose(model: *Model) void {
        if (model.depth == 0) return model.open(model.entries);
        const level = model.top();
        switch (level.entries[level.lit orelse return]) {
            .submenu => |submenu| model.open(submenu.entries),
            .item => |item| {
                model.told += 1;
                model.last = item.choice;
                model.depth = 0;
            },
            .separator => unreachable,
        }
    }

    fn enter(model: *Model) void {
        if (model.depth == 0) return;
        const level = model.top();
        const lit = level.lit orelse return;
        if (level.entries[lit] == .submenu) model.choose();
    }

    fn move(model: *Model, by: i32, from: ?u32) void {
        if (model.depth == 0) return;
        const level = model.top();
        const count: i32 = @intCast(level.entries.len);
        var at: i32 = if (from) |known| @intCast(known) else if (by > 0) -1 else count;
        for (0..level.entries.len) |_| {
            at = @mod(at + by, count);
            if (!is_enabled(level.entries[@intCast(at)])) continue;
            level.lit = @intCast(at);
            return;
        }
    }
};

fn is_enabled(entry: MenuEntry) bool {
    return switch (entry) {
        .item => |item| item.is_enabled,
        .submenu => |submenu| submenu.is_enabled,
        .separator => false,
    };
}

/// Every entry has a number of its own, which is its name and what it chooses.
const Maker = struct {
    arena: std.mem.Allocator,
    prng: std.Random,
    count: u32 = 0,
    /// The ones that have no entries yet.
    empty: std.ArrayList(Empty) = .empty,

    const Empty = struct { entries: []MenuEntry, depth: u32 };

    fn make(maker: *Maker) ![]const MenuEntry {
        const first = try maker.reserve(1);
        while (maker.empty.pop()) |menu| try maker.fill(menu.entries, menu.depth);
        return first;
    }

    fn reserve(maker: *Maker, depth: u32) ![]const MenuEntry {
        const count = 1 + maker.prng.uintLessThan(usize, entries_max);
        const entries = try maker.arena.alloc(MenuEntry, count);
        try maker.empty.append(maker.arena, .{ .entries = entries, .depth = depth });
        return entries;
    }

    fn fill(maker: *Maker, entries: []MenuEntry, depth: u32) !void {
        const prng = maker.prng;
        for (entries) |*entry| {
            maker.count += 1;
            const number = maker.count;
            const label = try std.fmt.allocPrint(maker.arena, "entry {d}", .{number});
            const enabled = prng.uintLessThan(u32, 4) > 0;
            const roll = prng.uintLessThan(u32, 10);
            entry.* = if (roll == 0) .separator else if (roll < 5 and depth < depth_max) .{
                .submenu = .{
                    .label = label,
                    .entries = try maker.reserve(depth + 1),
                    .is_enabled = enabled,
                },
            } else .{ .item = .{
                .label = label,
                .choice = number,
                .is_enabled = enabled,
                .is_checked = prng.uintLessThan(u32, 8) == 0,
            } };
        }
    }
};

const Case = struct {
    ui: *gpuzi.Ui,
    button: gpuzi.Entity(gpuzi.MenuButton),
    page: gpuzi.Entity(Page),
    person: Person,
    model: Model,
};

pub fn run(gpa: std.mem.Allocator, prng: std.Random) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var maker: Maker = .{ .arena = arena.allocator(), .prng = prng };
    const entries = try maker.make();
    // Sometimes the app has room for less menus than a window.
    const room = 1 + prng.uintLessThan(u32, open_max + 1);
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = &.{ .of(Page, 1), .of(gpuzi.MenuButton, 1), .of(gpuzi.Menu, room) },
    });
    defer ui.deinit(gpa);
    const button = try ui.create(gpuzi.MenuButton, .{
        .data = .{ .label = "open", .menu = .{ .entries = entries, .width_min = 100 } },
    });
    const page = try ui.create(Page, .{ .state = .{ .button = button } });
    {
        var lease = ui.lease(button).?;
        defer lease.release();
        lease.value.state.on_choose = page.on(.hear);
    }
    ui.show(page);
    var case: Case = .{
        .ui = &ui,
        .button = button,
        .page = page,
        .person = try .init(gpa, &ui),
        .model = .{ .entries = entries, .room = room },
    };
    defer case.person.deinit();
    ui.ask_focus(button, gpuzi.controls_key);
    for (0..actions) |_| {
        switch (prng.uintLessThan(u32, 24)) {
            0...17 => try strike(&case, prng),
            18...21 => try click(&case, prng),
            22 => try leave(&case),
            else => {
                try case.person.does(&.{
                    .{ .pointer_entered = .{ .x = 880, .y = 590 } },
                    .{ .button_pressed = .left },
                    .{ .button_released = .left },
                    .pointer_left,
                });
                case.model.depth = 0;
                // Nothing is there to press, and it may have lost it.
                ui.ask_focus(button, gpuzi.controls_key);
            },
        }
        try check(&case);
    }
}

fn strike(case: *Case, prng: std.Random) !void {
    const model = &case.model;
    const lit = if (model.depth > 0) model.top().lit else null;
    switch (prng.uintLessThan(u32, 16)) {
        0...2 => {
            try case.person.presses("down");
            model.move(1, lit);
        },
        3, 4 => {
            try case.person.presses("up");
            model.move(-1, lit);
        },
        5 => if (model.depth > 0) {
            try case.person.presses("tab");
            model.move(1, lit);
        },
        6 => {
            try case.person.presses("home");
            model.move(1, null);
        },
        7 => {
            try case.person.presses("end");
            model.move(-1, null);
        },
        8, 9 => {
            try case.person.presses("right");
            model.enter();
        },
        10 => {
            try case.person.presses("left");
            if (model.depth > 1) model.depth -= 1;
        },
        11...13 => {
            try case.person.presses("enter");
            model.choose();
        },
        14 => {
            try case.person.presses("menu");
            if (model.depth == 0) model.choose();
        },
        else => {
            try case.person.presses("escape");
            model.depth -|= 1;
        },
    }
}

/// The page shows something else and comes back, and then nothing of it is open.
fn leave(case: *Case) !void {
    for ([_]bool{ false, true }) |shows| {
        {
            var lease = case.ui.lease(case.page).?;
            defer lease.release();
            lease.value.state.shows = shows;
            lease.context.notify();
        }
        try case.person.does(&.{});
        case.model.depth = 0;
        try check(case);
    }
    case.ui.ask_focus(case.button, gpuzi.controls_key);
}

/// On an entry of any menu that is open, and the pointer goes away.
fn click(case: *Case, prng: std.Random) !void {
    const model = &case.model;
    if (model.depth == 0) return;
    const depth = prng.uintLessThan(u32, model.depth);
    const level = &model.path[depth];
    const index = prng.uintLessThan(u32, @intCast(level.entries.len));
    const entry = level.entries[index];
    if (!is_enabled(entry)) return;
    const label = switch (entry) {
        .item => |item| item.label,
        .submenu => |submenu| submenu.label,
        .separator => unreachable,
    };
    const reading = case.ui.reading(.main).?;
    const at = point_of(reading, label) orelse return;
    try case.person.does(&.{
        .{ .pointer_entered = .{ .x = at[0], .y = at[1] } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
        .pointer_left,
    });
    // A menu that was open already stays, and it starts again at its first one.
    model.depth = depth + 1;
    level.lit = index;
    model.choose();
}

/// Null when another menu covers it.
fn point_of(reading: gpuzi.Reading, label: []const u8) ?[2]f32 {
    var things = reading.things();
    while (things.next()) |thing| {
        const role = reading.access(thing).role;
        if (role != .menu_item and role != .menu_item_check) continue;
        var room: [64]u8 = undefined;
        if (std.mem.eql(u8, reading.name(thing, &room), label)) return reading.click_point(thing);
    }
    return null;
}

fn check(case: *Case) !void {
    const model = &case.model;
    const page = &case.ui.read(case.page).?.state;
    const reading = case.ui.reading(.main).?;
    var open: u32 = 0;
    var lit: ?[]const u8 = null;
    var room: [64]u8 = undefined;
    var things = reading.things();
    while (things.next()) |thing| {
        const access = reading.access(thing);
        if (access.role == .menu) open += 1;
        if (access.role != .menu_item and access.role != .menu_item_check) continue;
        if (access.states.has_focus) lit = reading.name(thing, &room);
    }
    const wanted: ?[]const u8 = wanted: {
        if (model.depth == 0) break :wanted null;
        const level = model.top();
        break :wanted switch (level.entries[level.lit orelse break :wanted null]) {
            .item => |item| item.label,
            .submenu => |submenu| submenu.label,
            .separator => unreachable,
        };
    };
    errdefer std.debug.print("controls: {d} menus open and {s} lit, told {d}, and there are " ++
        "{d}, {s}, told {d}, with room for {d}\n", .{
        model.depth, wanted orelse "nothing", model.told,
        open,        lit orelse "nothing",    page.told,
        model.room,
    });
    if (open != model.depth) return error.OpenDiffers;
    if (page.told != model.told or page.last != model.last) return error.ToldDiffers;
    if ((lit == null) != (wanted == null)) return error.LitDiffers;
    if (wanted) |label| if (!std.mem.eql(u8, lit.?, label)) return error.LitDiffers;
}
