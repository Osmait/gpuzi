//! One program per way to break a rule of ours. The build checks that each one ends in a panic, in
//! every mode where that matters.

const std = @import("std");
const core = @import("core");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");

pub fn main(init: std.process.Init) !void {
    // Nothing is freed after a panic. Without it, a report of leaks would hide that it is missing.
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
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
    };
    switch (std.meta.stringToEnum(Case, arguments[1]).?) {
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
        .unfinished_view => {
            var store: core.Store = try .init(arena, &.{.of(Unfinished, 1)});
            var builder: core.Builder = try .init(arena, .{ .elements = 4 });
            const view = (try store.create(Unfinished, .{})).view();
            const source = store.source();
            try source.describe(source.context, view, &builder);
        },
        .endless_telling => try tell(arena, true),
        .telling_from_outside => try tell(arena, false),
        .window_without_size => try open_a_window_without_size(arena),
        .change_while_describing => {
            var store: core.Store = try .init(arena, &.{.of(Meddler, 1)});
            var builder: core.Builder = try .init(arena, .{ .elements = 4 });
            const view = (try store.create(Meddler, .{})).view();
            const source = store.source();
            try source.describe(source.context, view, &builder);
        },
        .reversed_list => try open_reversed_list(arena),
        .drag_without_key => {
            var store: core.Store = try .init(arena, &.{.of(Dragged, 1)});
            const window: @FieldType(core.Frame, "window") = .{ .width = 10, .height = 10 };
            var frame: core.Frame = try .init(arena, .{ .nodes = 4, .keys = 2 }, window);
            frame.set_root((try store.create(Dragged, .{})).view());
            _ = frame.build(store.source());
        },
    }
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
