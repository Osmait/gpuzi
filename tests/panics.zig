//! One program per way to break a rule of ours. The build checks that each one ends in a panic, in
//! every mode where that matters.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");

const Case = enum {
    assert,
    allocation_after_init,
    double_lease,
    double_release,
    repeated_kind,
    unlisted_kind,
    unfinished_view,
    drag_without_key,
    reversed_list,
    change_while_describing,
    endless_telling,
    telling_from_outside,
    window_without_size,
    wrong_limit,
    wrong_atlas,
    too_deep,
    too_many_columns,
    too_many_channels,
    short_channel,
    too_many_global_shortcuts,
    wrong_tray,
    window_opened,
    window_closed,
    window_hidden,
    window_raised,
    window_asked,
    too_many_buttons,
};

pub fn main(init: std.process.Init) !void {
    // Nothing is freed after a panic. Without it, a report of leaks would hide that it is missing.
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    const case = std.meta.stringToEnum(Case, arguments[1]).?;
    switch (case) {
        .assert => stdx.assert(arguments.len == 0),
        .allocation_after_init => {
            var phased: stdx.PhasedAllocator = .{ .parent = init.gpa };
            phased.start_running();
            _ = try phased.allocator().alloc(u8, 1);
        },
        .double_lease => {
            var store: core.Store = try .init(arena, &.{.of(Counter, 1)});
            const counter = try store.create(Counter, .{});
            _ = store.dispatch(counter.on(.increment_twice));
        },
        .double_release => {
            var store: core.Store = try .init(arena, &.{.of(Counter, 1)});
            const lease = store.lease(try store.create(Counter, .{})).?;
            lease.release();
            lease.release();
        },
        .repeated_kind => {
            _ = try core.Store.init(arena, &.{ .of(Counter, 1), .of(Counter, 2) });
        },
        .unlisted_kind => {
            var store: core.Store = try .init(arena, &.{.of(Counter, 1)});
            _ = try store.create(Unfinished, .{});
        },
        .unfinished_view => try describe(arena, Unfinished),
        .endless_telling => try tell(arena, true),
        .telling_from_outside => try tell(arena, false),
        .window_without_size => try open_a_window_without_size(arena),
        .change_while_describing => try describe(arena, Meddler),
        .reversed_list => try open_reversed_list(arena),
        .wrong_limit => try start(arena, .{ .glyphs = 1_000 }),
        .wrong_atlas => _ = try runtime.HeadlessApp.init(arena, .{
            .glyphs = .{ .pictures_side = 8_192 },
        }),
        .too_deep => try nest(arena, 65),
        .too_many_columns => try open_columns(arena, 17),
        .drag_without_key => {
            var store: core.Store = try .init(arena, &.{.of(Dragged, 1)});
            const window: @FieldType(core.Frame, "window") = .{ .width = 10, .height = 10 };
            var frame: core.Frame = try .init(arena, .{ .nodes = 4, .keys = 2 }, window);
            frame.set_root((try store.create(Dragged, .{})).view());
            _ = frame.build(store.source());
        },
        else => try misuse_app(arena, case),
    }
}

/// What an app has too much of, or asks of what is not there.
fn misuse_app(arena: std.mem.Allocator, case: Case) !void {
    switch (case) {
        .too_many_channels => try hear(arena, .{ .channels = &.{ 16, 16, 16, 16, 16 } }),
        .short_channel => try hear(arena, .{ .channels = &.{ 16, 15 } }),
        .too_many_global_shortcuts => try hear(arena, .{
            .desktop = .{ .name = "x", .global_shortcuts = 65 },
        }),
        .wrong_tray => try hear(arena, .{
            .desktop = .{ .name = "x", .tray = .{ .side_max = 1_024 } },
        }),
        .window_opened => try ask(arena, .open),
        .window_closed => try ask(arena, .close),
        .window_hidden => try ask(arena, .hide),
        .window_raised => try ask(arena, .raise),
        .window_asked => try ask(arena, .maximize),
        .too_many_buttons => try ask(arena, .show_notice),
        else => unreachable,
    }
}

fn describe(arena: std.mem.Allocator, comptime Kind: type) !void {
    var store: core.Store = try .init(arena, &.{.of(Kind, 1)});
    var builder: core.Builder = try .init(arena, .{ .elements = 4 });
    const view = (try store.create(Kind, .{})).view();
    const source = store.source();
    try source.describe(source.context, view, &builder);
}

fn draw_nothing(_: *anyopaque, _: runtime.Frame, _: *scene.Scene) error{SceneFull}!runtime.Wish {
    return .rest;
}

fn open_a_window_without_size(arena: std.mem.Allocator) !void {
    var app: runtime.HeadlessApp = try .init(arena, .{ .windows = 2, .open_at_start = 0 });
    const view: runtime.View = .{
        .context = &app,
        .draw = &draw_nothing,
        .windows = &open_without_size,
    };
    try app.run(view, &.{});
}

/// The tests of an app have to see what would end it on the desktop. A panel may have such a side.
fn open_without_size(_: *anyopaque, opener: runtime.Opener) void {
    const size: stdx.Size = .{ .width = 0, .height = 32 };
    opener.open(opener.context, .of(1), .{
        .title = "bar",
        .size = size,
        .layer = .{ .size = size },
    }) catch unreachable;
    opener.close(opener.context, .of(1));
    opener.open(opener.context, .of(1), .{ .title = "window", .size = size }) catch unreachable;
}

const Counter = struct {
    state: struct { count: u32 = 0 } = .{},

    /// The mistake that is easiest to make: asking for itself while already changing itself.
    pub fn increment_twice(counter: *Counter, context: *core.Context(Counter)) void {
        const lease = context.lease(context.entity).?;
        defer lease.release();
        lease.value.state.count += 1;
        counter.state.count += 1;
    }
};

fn start(arena: std.mem.Allocator, limits: core.FrameLimits) !void {
    _ = try runtime.Ui.init(arena, .{ .entities = &.{.of(Counter, 1)}, .limits = limits });
}

fn hear(arena: std.mem.Allocator, sources: @FieldType(runtime.Ui.Options, "sources")) !void {
    var scripted = sources;
    scripted.is_scripted = true;
    _ = try runtime.Ui.init(arena, .{ .entities = &.{.of(Counter, 1)}, .sources = scripted });
}

/// Of an app with one window, what it may do with one that it did not count.
fn ask(arena: std.mem.Allocator, wish: Asker.Wish) !void {
    var ui: runtime.InnerUi = try .init(arena, .{
        .entities = &.{.of(Asker, 1)},
        .sources = .{ .is_scripted = true, .desktop = .{ .name = "x" } },
        .inspector = null,
    });
    const asker = try ui.store.create(Asker, .{ .state = .{ .wish = wish } });
    ui.show(asker);
    // The app has to be there already.
    _ = try ui.store.timers.after(asker.on(.go), 5);
    var app: runtime.HeadlessApp = try .init(arena, .{});
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 100 } });
}

const Asker = struct {
    state: struct { wish: Wish },

    const Wish = enum(u8) { open, close, hide, raise, maximize, show_notice };

    pub fn go(asker: *Asker, context: *core.Context(Asker)) void {
        switch (asker.state.wish) {
            .open => context.open_window(.of(1), context.entity, .{
                .title = "two",
                .size = .{ .width = 9, .height = 9 },
            }),
            .close => context.close_window(.of(1)),
            .hide => context.hide_window(.of(1)),
            .raise => context.raise_window(.of(1)),
            .maximize => context.ask_window_in(.of(1), .{ .maximize = true }),
            .show_notice => {
                const buttons: [9][]const u8 = @splat("yes");
                _ = context.show_notice(.{ .title = "x", .buttons = &buttons }, context.on(.heard));
            },
        }
    }

    pub fn heard(_: *Asker, _: *core.Context(Asker), _: stdx.NoticeNews) void {}

    pub fn describe(
        _: *const Asker,
        _: *const core.Context(Asker),
        builder: *core.Builder,
    ) !void {
        try builder.leaf(.{});
    }
};

fn nest(arena: std.mem.Allocator, count: u32) !void {
    var builder: core.Builder = try .init(arena, .{ .elements = count });
    for (0..count) |_| try builder.open(.{});
}

fn open_columns(arena: std.mem.Allocator, comptime count: u32) !void {
    var builder: core.Builder = try .init(arena, .{ .elements = 1, .grids = 1 });
    const columns: [count]layout.Track = @splat(.auto);
    try builder.open_grid(.{}, .{ .columns = &columns });
}

fn open_reversed_list(arena: std.mem.Allocator) !void {
    var builder: core.Builder = try .init(arena, .{ .elements = 4 });
    const style: @FieldType(core.Element, "style") = .{ .reverse = true };
    _ = try builder.open_rows(.{ .style = style }, .{ .count = 1, .row_height = 1 });
}

fn tell(arena: std.mem.Allocator, from_a_handler: bool) !void {
    var store: core.Store = try .init(arena, &.{.of(Echo, 1)});
    const echo = (try store.create(Echo, .{})).on(.hear);
    if (from_a_handler) _ = store.dispatch(echo) else store.tell(echo);
}

/// Each time that it hears something, it tells itself the same.
const Echo = struct {
    state: struct {} = .{},

    pub fn hear(_: *Echo, context: *core.Context(Echo)) void {
        context.tell(context.on(.hear));
    }
};

/// Another element like this one would get what is dragged over it.
const Dragged = struct {
    state: struct {} = .{},

    pub fn drag(_: *Dragged, _: *core.Context(Dragged), _: core.Dragged) void {}

    pub fn describe(
        _: *const Dragged,
        context: *const core.Context(Dragged),
        builder: *core.Builder,
    ) !void {
        try builder.leaf(.{ .keys = &.{ .on_drag = context.on(.drag) } });
    }
};

const Unfinished = struct {
    state: struct {} = .{},

    pub fn describe(
        _: *const Unfinished,
        _: *const core.Context(Unfinished),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{});
    }
};

/// Destroys itself while it is read. Its context is constant, and what it points at is not.
const Meddler = struct {
    state: struct {} = .{},

    pub fn describe(
        _: *const Meddler,
        context: *const core.Context(Meddler),
        builder: *core.Builder,
    ) !void {
        _ = context.inner.destroy(context.entity);
        try builder.leaf(.{});
    }
};
