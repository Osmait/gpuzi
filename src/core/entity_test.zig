//! The smallest app that clicks: a counter, and a list of rows that can be marked, removed and
//! added. They are written as an app would write them, to see whether that is comfortable.

const std = @import("std");
const core = @import("core.zig");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const hash = @import("handler.zig").hash;
const Builder = core.Builder;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const Counter = struct {
    const Context = core.Context(Counter);

    state: struct { count: u32 = 0 } = .{},

    pub fn increment(counter: *Counter, context: *Context) void {
        counter.state.count += 1;
        context.notify();
    }

    pub fn add(counter: *Counter, context: *Context, amount: u32) void {
        counter.state.count += amount;
        context.notify();
    }

    pub fn describe(counter: *const Counter, context: *const Context, builder: *Builder) !void {
        try builder.open(.{ .style = .{ .direction = .row, .gap = 4 } });
        // There is no text yet, so the number is a bar.
        const width: f32 = @floatFromInt(counter.state.count);
        try builder.leaf(.{ .style = .{ .width = .{ .points = width } } });
        try builder.leaf(.{ .on_click = context.on(.increment) });
        try builder.leaf(.{ .on_click = context.on_with(.add, 10) });
        builder.close();
    }
};

const green: scene.Color = .{ .red = 64, .green = 160, .blue = 43 };

const Row = struct {
    const Context = core.Context(Row);

    state: struct { list: core.Entity(List), is_done: bool = false },

    pub fn toggle(row: *Row, context: *Context) void {
        row.state.is_done = !row.state.is_done;
        context.notify();
    }

    pub fn describe(row: *const Row, context: *const Context, builder: *Builder) !void {
        try builder.open(.{
            .fill = if (row.state.is_done) green else .transparent,
            .on_click = context.on(.toggle),
        });
        try builder.leaf(.{ .on_click = row.state.list.on_with(.remove, context.entity) });
        builder.close();
    }
};

/// The rows belong to the list, so their handles are data: there may be any number of them.
const List = struct {
    const Context = core.Context(List);

    state: struct { refused_count: u32 = 0 } = .{},
    data: struct { allocator: std.mem.Allocator, rows: std.ArrayList(core.Entity(Row)) = .empty },

    pub fn deinit(list: *List) void {
        list.data.rows.deinit(list.data.allocator);
    }

    pub fn append(list: *List, context: *Context) void {
        list.try_append(context) catch {
            // The user sees a list that did not grow and a counter that did.
            list.state.refused_count += 1;
        };
        context.notify();
    }

    fn try_append(list: *List, context: *Context) !void {
        try list.data.rows.ensureUnusedCapacity(list.data.allocator, 1);
        const row = try context.create(Row, .{ .state = .{ .list = context.entity } });
        list.data.rows.appendAssumeCapacity(row);
    }

    pub fn finish_all(list: *List, context: *Context) void {
        for (list.data.rows.items) |row| {
            var lease = context.lease(row) orelse continue;
            defer lease.release();
            lease.value.state.is_done = true;
            lease.context.notify();
        }
    }

    pub fn remove(list: *List, context: *Context, row: core.Entity(Row)) void {
        for (list.data.rows.items, 0..) |other, index| {
            if (!std.meta.eql(other, row)) continue;
            _ = list.data.rows.orderedRemove(index);
            break;
        }
        _ = context.destroy(row);
        context.notify();
    }

    pub fn describe(list: *const List, context: *const Context, builder: *Builder) !void {
        try builder.open(.{});
        try builder.leaf(.{ .on_click = context.on(.append) });
        try builder.leaf(.{ .on_click = context.on(.finish_all) });
        for (list.data.rows.items) |row| {
            try builder.leaf(.{ .key = row.handle.index, .view = row.view() });
        }
        builder.close();
    }
};

/// Stands in for the tree and the window.
const Screen = struct {
    store: core.Store,
    builder: core.Builder,

    fn init(rows_max: u32) !Screen {
        const allocator = std.testing.allocator;
        var store: core.Store = try .init(allocator, &.{
            .of(Counter, 1),
            .of(List, 1),
            .of(Row, rows_max),
        });
        errdefer store.deinit(allocator);
        const builder: Builder = try .init(allocator, .{ .elements = 16, .text_size = 64 });
        return .{ .store = store, .builder = builder };
    }

    fn deinit(screen: *Screen) void {
        screen.store.deinit(std.testing.allocator);
        screen.builder.deinit(std.testing.allocator);
    }

    fn describe(screen: *Screen, view: stdx.Handle) ![]const core.Described {
        screen.builder.clear();
        const source = screen.store.source();
        try source.describe(source.context, view, &screen.builder);
        return screen.builder.described[0..screen.builder.count];
    }

    /// Clicks on the `index`-th element of the view.
    fn click(screen: *Screen, view: stdx.Handle, index: u32) !void {
        const handler = (try screen.describe(view))[index].element.on_click.?;
        try expect_equal(.ran, screen.store.dispatch(handler));
    }

    /// What a frame does with the marks. Returns how many there were.
    fn frame(screen: *Screen) !u32 {
        var count: u32 = 0;
        var views = screen.store.dirty_views();
        while (views.next()) |view| {
            _ = try screen.describe(view);
            try expect(screen.store.take_dirty(view));
            count += 1;
        }
        try expect_equal(0, screen.store.dirty_count);
        return count;
    }
};

test "entity: a counter counts its clicks and is described once for all of them" {
    var screen: Screen = try .init(1);
    defer screen.deinit();
    const counter = try screen.store.create(Counter, .{});
    try expect_equal(1, try screen.frame());
    try expect_equal(0, try screen.frame());

    try screen.click(counter.view(), 2);
    try screen.click(counter.view(), 2);
    try screen.click(counter.view(), 3);
    try expect_equal(12, screen.store.read(counter).?.state.count);
    const bar = (try screen.describe(counter.view()))[1].element;
    try expect_equal(12, bar.style.unpack().width.points);
    try expect_equal(1, try screen.frame());
}

/// Says things to itself, and writes down the order in which it hears them.
const Teller = struct {
    const Context = core.Context(Teller);

    state: struct { heard: [8]u8 = undefined, count: u32 = 0 } = .{},

    pub fn begin(teller: *Teller, context: *Context) void {
        context.tell(context.on_with(.hear, @as(u8, 'a')));
        context.tell(context.on_with(.pass_on, @as(u8, 'b')));
        context.tell(context.on_with(.hear, @as(u8, 'c')));
        teller.note('0');
    }

    pub fn hear(teller: *Teller, _: *Context, letter: u8) void {
        teller.note(letter);
    }

    pub fn pass_on(teller: *Teller, context: *Context, letter: u8) void {
        context.tell(context.on_with(.hear, letter + 2));
        teller.note(letter);
    }

    fn note(teller: *Teller, letter: u8) void {
        teller.state.heard[teller.state.count] = letter;
        teller.state.count += 1;
    }

    pub fn describe(_: *const Teller, _: *const Context, _: *Builder) !void {}
};

test "entity: everything that is told runs once, in order and after who told it" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Teller, 1)});
    defer store.deinit(std.testing.allocator);
    const teller = try store.create(Teller, .{});
    try expect_equal(.ran, store.dispatch(teller.on(.begin)));
    const state = &store.read(teller).?.state;
    try std.testing.expectEqualStrings("0abcd", state.heard[0..state.count]);
}

/// Tells all the others what it hears.
const Speaker = struct {
    const Context = core.Context(Speaker);

    state: struct { heard: u32 = 0 } = .{},
    data: struct { others: []const core.Entity(Speaker) = &.{} } = .{},

    pub fn deinit(_: *Speaker) void {}

    pub fn say(speaker: *Speaker, context: *Context) void {
        for (speaker.data.others) |other| context.tell(other.on(.hear));
    }

    pub fn hear(speaker: *Speaker, _: *Context) void {
        speaker.state.heard += 1;
    }
};

test "entity: a handler tells something to every entity that there may be" {
    const many = 2_000;
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Speaker, many)});
    defer store.deinit(std.testing.allocator);
    var others: [many - 1]core.Entity(Speaker) = undefined;
    for (&others) |*other| other.* = try store.create(Speaker, .{});
    const speaker = try store.create(Speaker, .{ .data = .{ .others = &others } });
    for (1..3) |times| {
        try expect_equal(.ran, store.dispatch(speaker.on(.say)));
        for (others) |other| try expect_equal(times, store.read(other).?.state.heard);
    }
}

test "entity: the rows of a list are added, marked and removed by clicking" {
    var screen: Screen = try .init(2);
    defer screen.deinit();
    const list = try screen.store.create(List, .{
        .data = .{ .allocator = std.testing.allocator },
    });
    for (0..3) |_| try screen.click(list.view(), 1);
    const rows = screen.store.read(list).?.data.rows.items;
    try expect_equal(2, rows.len);
    try expect_equal(1, screen.store.read(list).?.state.refused_count);

    const first = rows[0];
    const second = rows[1];
    try screen.click(second.view(), 0);
    try expect(screen.store.read(second).?.state.is_done);
    try expect_equal(3, try screen.frame());

    try screen.click(list.view(), 2);
    try expect(screen.store.read(first).?.state.is_done);
    // The list itself did not change, only its rows.
    try expect_equal(2, try screen.frame());

    // Clicking in the row changes the list, which destroys the row.
    const stale = (try screen.describe(first.view()))[0].element.on_click.?;
    try screen.click(first.view(), 1);
    try expect_equal(null, screen.store.read(first));
    try expect_equal(second, screen.store.read(list).?.data.rows.items[0]);
    try expect_equal(.entity_destroyed, screen.store.dispatch(stale));
    try expect_equal(1, screen.store.dropped_destroyed_count);
    try expect_equal(1, try screen.frame());
}

test "entity: a caret that is after its text goes up or down from the end of it" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Counter, 1)});
    defer store.deinit(std.testing.allocator);
    const counter = try store.create(Counter, .{});
    for ([_]u32{ 1, 3, 9 }, [_]u32{ 1, 3, 3 }) |from, expected| {
        const move: core.RowsAsked = .{ .rows = 1, .extends = false, .from = from, .bytes = "abc" };
        store.move_rows(counter, 1, move);
        try std.testing.expectEqual(expected, store.take_row_move().?.from);
    }
}

test "entity: a view that is gone is described as an empty box" {
    var screen: Screen = try .init(1);
    defer screen.deinit();
    const counter = try screen.store.create(Counter, .{});
    try expect(screen.store.destroy(counter));
    try expect(!screen.store.destroy(counter));
    const described = try screen.describe(counter.view());
    try expect_equal(1, described.len);
    const empty = &described[0].element;
    try expect_equal(layout.Style{}, empty.style.unpack());
    try expect_equal(0, empty.fill.alpha);
    try expect_equal(null, empty.view);
}

test "entity: a function that the code does not have is dropped and counted" {
    var screen: Screen = try .init(1);
    defer screen.deinit();
    const counter = try screen.store.create(Counter, .{});
    const list = try screen.store.create(List, .{
        .data = .{ .allocator = std.testing.allocator },
    });
    var handler = list.on(.append);
    handler.entity = counter.handle;
    try expect_equal(.function_unknown, screen.store.dispatch(handler));
    // The right function with an amount that does not fit in its argument.
    handler = counter.on_with(.add, 1);
    handler.argument = 1 << 32;
    try expect_equal(.function_unknown, screen.store.dispatch(handler));
    try expect_equal(2, screen.store.dropped_unknown_count);
    try expect_equal(0, screen.store.read(counter).?.state.count);
}

test "entity: a function that was given its argument has it, whatever a control says" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Counter, 1)});
    defer store.deinit(std.testing.allocator);
    const counter = try store.create(Counter, .{});
    const add = counter.on_with(.add, 42);
    try expect_equal(add, add.ignoring(bool).with(true));
    try expect_equal(add, add.ignoring(enum(u8) { one = 1 }).by_number().with(1));
    const hovered: core.Hovered = .{ .tag = 3, .is_over = true };
    try expect_equal(add, add.ignoring(core.Hovered).with(hovered));
    const pointed: core.Pointed = .{ .offset = 5, .what = .press, .extends = false };
    try expect_equal(add, pointed.told_to(add.ignoring(core.Pointed)));
    try expect_equal(.ran, store.dispatch(add.ignoring(bool).with(true)));
    try expect_equal(42, store.read(counter).?.state.count);

    // One that takes nothing is told nothing.
    const increment = counter.on(.increment);
    try expect_equal(increment, increment.ignoring(f32).with(2));
    // And one that takes what is given has it.
    try expect_equal(7, counter.on(.add).with(7).argument);
}

test "entity: a function is named by its type, its name and the type of its argument" {
    // Spelled out: with another way to write the name, recordings would lose their handlers.
    const increment = core.Function.of(Counter, "increment");
    const add = core.Function.of(Counter, "add");
    try expect_equal(hash("entity_test.Counter.increment(void)"), @backingInt(increment));
    try expect_equal(hash("entity_test.Counter.add(u32)"), @backingInt(add));
    const row: core.Entity(Row) = .{ .handle = .{ .index = 1, .generation = 1 } };
    const other: core.Entity(Row) = .{ .handle = .{ .index = 2, .generation = 1 } };
    try expect_equal(row.on(.toggle).function, other.on(.toggle).function);
    try expect(!std.meta.eql(row.on(.toggle), other.on(.toggle)));
    try expect_equal(24, @sizeOf(core.Handler));
}

/// Others change it with its functions, and none of them could be told with a number.
const Named = struct {
    const Context = core.Context(Named);
    const Size = struct { width: f32, height: f32 };

    state: struct { letters: u32 = 0, width: f32 = 0 } = .{},

    pub fn rename(named: *Named, _: *Context, name: []const u8) void {
        named.state.letters = @intCast(name.len);
    }

    pub fn resize(named: *Named, _: *Context, size: Size) void {
        named.state.width = size.width;
    }

    pub fn clear(named: *Named, context: *Context) void {
        named.rename(context, "");
    }
};

test "entity: its public functions may take what no handler can" {
    const kind: core.Kind = .of(Named, 1);
    // Only the one that may be told is in the table.
    try expect_equal(1, kind.methods.len);
    try expect(kind.find(.of(Named, "clear")) != null);
    var store: core.Store = try .init(std.testing.allocator, &.{kind});
    defer store.deinit(std.testing.allocator);
    const named = try store.create(Named, .{});
    {
        var lease = store.lease(named).?;
        defer lease.release();
        lease.value.rename(&lease.context, "four");
        lease.value.resize(&lease.context, .{ .width = 3, .height = 1 });
    }
    try expect_equal(4, store.read(named).?.state.letters);
    try expect_equal(3, store.read(named).?.state.width);
    _ = store.dispatch(named.on(.clear));
    try expect_equal(0, store.read(named).?.state.letters);
}

/// Closes itself, which is what the button of a dialog does.
const Dialog = struct {
    const Context = core.Context(Dialog);

    state: struct { closed_count: u32 = 0 } = .{},
    data: struct { freed_count: *u32 },

    pub fn deinit(dialog: *Dialog) void {
        dialog.data.freed_count.* += 1;
    }

    pub fn close(dialog: *Dialog, context: *Context) void {
        const destroyed = context.destroy(context.entity);
        stdx.assert(destroyed);
        stdx.assert(context.read(context.entity) == null);
        stdx.assert(dialog.data.freed_count.* == 0);
        dialog.state.closed_count += 1;
        const refused = context.create(Dialog, dialog.*);
        stdx.assert(refused == error.EntitiesFull);
    }
};

test "entity: one that destroys itself keeps its memory until its function ends" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Dialog, 1)});
    defer store.deinit(std.testing.allocator);
    var freed_count: u32 = 0;
    const dialog = try store.create(Dialog, .{ .data = .{ .freed_count = &freed_count } });
    try expect_equal(.ran, store.dispatch(dialog.on(.close)));
    try expect_equal(1, freed_count);
    const next = try store.create(Dialog, .{ .data = .{ .freed_count = &freed_count } });
    try expect_equal(null, store.lease(dialog));
    try expect(store.destroy(next));
    try expect_equal(2, freed_count);
}

test "entity: closing the store frees the data of everything that is left, once" {
    var store: core.Store = try .init(std.testing.allocator, &.{ .of(Counter, 1), .of(Dialog, 4) });
    var freed_count: u32 = 0;
    var dialogs: [4]core.Entity(Dialog) = undefined;
    for (&dialogs) |*dialog| {
        dialog.* = try store.create(Dialog, .{ .data = .{ .freed_count = &freed_count } });
    }
    try expect(store.destroy(dialogs[1]));
    try expect_equal(1, freed_count);
    store.deinit(std.testing.allocator);
    try expect_equal(4, freed_count);
}

test "entity: every failed allocation of init is reported and leaks nothing" {
    const attempt = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var store: core.Store = try .init(allocator, &.{ .of(Counter, 3), .of(Row, 70) });
            store.deinit(allocator);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, attempt.run, .{});
}

/// Told things by others and by the time.
const Listener = struct {
    const Context = core.Context(Listener);

    state: struct { sum: u64 = 0, size_last: u32 = 0, timer: core.Timer = .none } = .{},

    pub fn hear(listener: *Listener, context: *Context, number: u64) void {
        listener.state.sum += number;
        listener.state.size_last = @intCast(context.told().len);
    }

    pub fn stop(listener: *Listener, context: *Context) void {
        stdx.assert(context.timers().cancel(listener.state.timer));
    }

    pub fn leave(_: *Listener, context: *Context) void {
        stdx.assert(context.destroy(context.entity));
    }
};

test "entity: what a handler is told is there while it runs, and not after" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Listener, 1)});
    defer store.deinit(std.testing.allocator);
    const listener = try store.create(Listener, .{});
    try expect_equal(.ran, store.dispatch_told(listener.on_with(.hear, 1), "abc"));
    try expect_equal(3, store.read(listener).?.state.size_last);
    try expect_equal(.ran, store.dispatch(listener.on_with(.hear, 1)));
    try expect_equal(0, store.read(listener).?.state.size_last);
}

test "entity: the timer of an entity that is gone is dropped once and counted" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Listener, 2)});
    defer store.deinit(std.testing.allocator);
    const stays = try store.create(Listener, .{});
    const leaves = try store.create(Listener, .{});
    _ = store.pass_time(0);
    _ = try store.timers.every(leaves.on_with(.hear, 1), 10);
    _ = try store.timers.every(stays.on_with(.hear, 1), 10);
    _ = try store.timers.after(leaves.on(.leave), 15);
    for ([_]u64{ 5, 10, 20, 30, 40 }) |time_ns| _ = store.pass_time(time_ns);
    try expect_equal(null, store.read(leaves));
    try expect_equal(4, store.read(stays).?.state.sum);
    try expect_equal(1, store.dropped_destroyed_count);
    try expect_equal(1, store.timers.count);
}

/// Starts itself again without delay, and asks something of its window each time.
const Restless = struct {
    const Context = core.Context(Restless);

    state: struct { count: u32 = 0 } = .{},

    pub fn go(restless: *Restless, context: *Context) void {
        restless.state.count += 1;
        context.ask_window(.{ .title = "again" });
        if (restless.state.count < 100) {
            _ = context.timers().after(context.on(.go), 0) catch unreachable;
        }
    }
};

test "entity: what a timer starts waits for the next event, also after asking for something" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Restless, 1)});
    defer store.deinit(std.testing.allocator);
    const restless = try store.create(Restless, .{});
    _ = try store.timers.after(restless.on(.go), 0);
    for (1..5) |count| {
        store.timers.advance(count);
        while (store.run_due_until_asked() == .asked) store.window_wish_count = 0;
        try expect_equal(count, store.read(restless).?.state.count);
    }
}

test "entity: a timer may be cancelled by another one that is due at the same time" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Listener, 1)});
    defer store.deinit(std.testing.allocator);
    const listener = try store.create(Listener, .{});
    _ = store.pass_time(0);
    _ = try store.timers.after(listener.on(.stop), 10);
    const timer = try store.timers.after(listener.on_with(.hear, 1), 10);
    var lease = store.lease(listener).?;
    lease.value.state.timer = timer;
    lease.release();
    try expect(store.pass_time(10));
    try expect_equal(0, store.read(listener).?.state.sum);
    try expect(!store.pass_time(20));
}

/// Two that destroy each other, as a list and its menu may do.
const Owner = struct {
    const Context = core.Context(Owner);

    state: struct { other: ?core.Entity(Owner) = null },
    data: struct { log: *Log },

    const Log = struct { leaving_count: u32 = 0, leased_count: u32 = 0, read_count: u32 = 0 };

    pub fn deinit(_: *Owner) void {}

    pub fn close(_: *Owner, context: *Context) void {
        stdx.assert(context.destroy(context.entity));
    }

    pub fn before_destroy(owner: *Owner, context: *Context) void {
        const log = owner.data.log;
        log.leaving_count += 1;
        const other = owner.state.other orelse return;
        if (context.read(other) != null) log.read_count += 1;
        if (context.lease(other)) |lease| {
            lease.release();
            log.leased_count += 1;
        }
        _ = context.destroy(other);
    }
};

test "entity: nobody else changes one that is being destroyed" {
    for ([_]bool{ false, true }) |closes_itself| {
        var store: core.Store = try .init(std.testing.allocator, &.{.of(Owner, 2)});
        defer store.deinit(std.testing.allocator);
        var log: Owner.Log = .{};
        const list = try store.create(Owner, .{ .state = .{}, .data = .{ .log = &log } });
        const menu = try store.create(Owner, .{
            .state = .{ .other = list },
            .data = .{ .log = &log },
        });
        {
            const lease = store.lease(list).?;
            defer lease.release();
            lease.value.state.other = menu;
        }
        if (closes_itself) {
            try expect_equal(.ran, store.dispatch(list.on(.close)));
        } else try expect(store.destroy(list));
        // The list could change its menu, and the menu could only read the list.
        try expect_equal(Owner.Log{ .leaving_count = 2, .leased_count = 1, .read_count = 2 }, log);
        try expect_equal(null, store.read(list));
        try expect_equal(null, store.read(menu));
    }
}
