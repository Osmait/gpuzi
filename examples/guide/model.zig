//! Two counters and their sum: entities that show, change and tell each other.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Counter = struct {
    const Context = gpuzi.Context(Counter);
    const Step = enum { less, more };

    state: struct {
        count: u32 = 0,
        /// Who wants to know that it changed.
        on_change: ?gpuzi.Handler = null,
    } = .{},

    pub fn move(counter: *Counter, context: *Context, step: Step) void {
        switch (step) {
            .less => counter.state.count -|= 1,
            .more => counter.state.count += 1,
        }
        context.notify();
        if (counter.state.on_change) |handler| context.tell(handler);
    }

    pub fn describe(
        counter: *const Counter,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{
            .style = .{ .direction = .row, .align_items = .center, .gap = 12 },
        });
        try add_button(builder, 1, "Less", context.on_with(.move, .less));
        var room: [16]u8 = undefined;
        const text = std.fmt.bufPrint(&room, "{d}", .{counter.state.count}) catch unreachable;
        try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        try add_button(builder, 2, "More", context.on_with(.move, .more));
        builder.close();
    }
};

fn add_button(
    builder: *gpuzi.Builder,
    key: u64,
    label: []const u8,
    on_click: gpuzi.Handler,
) !void {
    try builder.leaf(.{
        .key = key,
        .style = .{ .padding = theme.padding },
        .fill = theme.surface,
        .hovered_fill = theme.hovered,
        .radius = theme.radius,
        .on_click = on_click,
        .text = .{ .bytes = label, .style = theme.text },
    });
}

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        apples: gpuzi.Entity(Counter),
        pears: gpuzi.Entity(Counter),
    },

    /// One of the counters says that it changed.
    pub fn changed(_: *Page, context: *Context) void {
        context.notify();
    }

    pub fn clear(page: *Page, context: *Context) void {
        for ([_]gpuzi.Entity(Counter){ page.state.apples, page.state.pears }) |counter| {
            var lease = context.lease(counter) orelse continue;
            defer lease.release();
            lease.value.state.count = 0;
            lease.context.notify();
        }
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const apples = context.read(page.state.apples).?.state.count;
        const pears = context.read(page.state.pears).?.state.count;
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 16, .align_items = .start } });
        try builder.leaf(.{ .view = page.state.apples.view() });
        try builder.leaf(.{ .view = page.state.pears.view() });
        var room: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&room, "{d} in all", .{apples + pears}) catch unreachable;
        try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        try add_button(builder, 1, "Clear", context.on(.clear));
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{ .entities = &.{ .of(Page, 1), .of(Counter, 2) } };

fn show_page(ui: *gpuzi.Ui) !void {
    const apples = try ui.store.create(Counter, .{});
    const pears = try ui.store.create(Counter, .{});
    const page = try ui.store.create(Page, .{ .state = .{ .apples = apples, .pears = pears } });
    // The counters exist before the page, so they hear of it now.
    for ([_]gpuzi.Entity(Counter){ apples, pears }) |counter| {
        var lease = ui.store.lease(counter).?;
        defer lease.release();
        lease.value.state.on_change = page.on(.changed);
    }
    ui.show(page);
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_page(&ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Model", .app_id = "org.example.model" });
    defer app.deinit();
    try app.run(ui.view());
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "model: the page hears of its counters, and changes them" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try expect(person.sees("0 in all"));
    try person.clicks("More");
    try person.clicks("More");
    try expect(person.sees("2 in all"));
    try person.clicks("Clear");
    try expect(person.sees("0 in all"));
}

/// Counts how many times it was described, which a real view must not do.
const Watched = struct {
    state: struct { inside: ?gpuzi.Entity(Watched) = null, number: u8 },

    var counts: [2]u32 = @splat(0);

    pub fn touch(_: *Watched, context: *gpuzi.Context(Watched)) void {
        context.notify();
    }

    pub fn describe(
        watched: *const Watched,
        _: *const gpuzi.Context(Watched),
        builder: *gpuzi.Builder,
    ) !void {
        counts[watched.state.number] += 1;
        try builder.open(.{});
        if (watched.state.inside) |inside| try builder.leaf(.{ .view = inside.view() });
        builder.close();
    }
};

test "model: only the view that says so is described again" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{ .entities = &.{.of(Watched, 2)}, .inspector = null });
    defer ui.deinit(gpa);
    const inside = try ui.store.create(Watched, .{ .state = .{ .number = 1 } });
    const outside = try ui.store.create(Watched, .{
        .state = .{ .inside = inside, .number = 0 },
    });
    ui.show(outside);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try std.testing.expectEqual([2]u32{ 1, 1 }, Watched.counts);

    for ([_]gpuzi.Entity(Watched){ outside, inside, inside }) |touched| {
        _ = ui.store.dispatch(touched.on(.touch));
        try person.does(&.{});
    }
    try std.testing.expectEqual([2]u32{ 2, 3 }, Watched.counts);
}
