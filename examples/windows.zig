//! Two windows of one app (ADR 0041). The first one counts and opens the second, which shows the
//! same count, adds to it, and closes itself. Closing the first one ends the app.
//!
//! Each one has a title bar of its own, seen where the desktop draws none, such as GNOME. With
//! `--own-title-bar` the first one always shows it.
//!
//! windows [--validation] [--own-title-bar]

const std = @import("std");
const gpuzi = @import("gpuzi");

const background: gpuzi.Color = .{ .red = 17, .green = 17, .blue = 27 };
const ink: gpuzi.Color = .{ .red = 205, .green = 214, .blue = 244 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };

/// Shown in both windows, so a change in one is seen in the other.
const Count = struct {
    const Context = gpuzi.Context(Count);

    state: struct { value: u32 = 0 },

    pub fn describe(count: *const Count, _: *const Context, builder: *gpuzi.Builder) !void {
        var buffer: [32]u8 = undefined;
        const said = std.fmt.bufPrint(&buffer, "{d}", .{count.state.value}) catch unreachable;
        try builder.leaf(.{ .text = .{ .bytes = said, .style = .{ .size = 40, .color = ink } } });
    }
};

fn add(context: anytype, count: gpuzi.Entity(Count)) void {
    var lease = context.lease(count).?;
    defer lease.release();
    lease.value.state.value += 1;
    lease.context.notify();
}

const Main = struct {
    const Context = gpuzi.Context(Main);

    state: struct {
        count: gpuzi.Entity(Count),
        more: gpuzi.Entity(gpuzi.Button),
        open: gpuzi.Entity(gpuzi.Button),
        details: gpuzi.Entity(Details),
        bar: gpuzi.Entity(gpuzi.TitleBar),
        is_open: bool = false,
    },

    pub fn more(first: *Main, context: *Context) void {
        add(context, first.state.count);
    }

    pub fn toggle(first: *Main, context: *Context) void {
        if (first.state.is_open) {
            context.close_window(1);
        } else {
            context.open_window(1, first.state.details, .{
                .title = "gpuzi details",
                .width = 260,
                .height = 234,
            });
        }
        first.state.is_open = !first.state.is_open;
        context.notify();
    }

    /// The user closed it from the desktop.
    pub fn closed(first: *Main, context: *Context) void {
        first.state.is_open = false;
        context.notify();
    }

    pub fn describe(first: *const Main, _: *const Context, builder: *gpuzi.Builder) !void {
        const state = &first.state;
        try builder.open(.{});
        defer builder.close();
        try builder.leaf(.{ .view = state.bar.view() });
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 14, .align_items = .start } });
        try builder.leaf(label("Main window"));
        try builder.leaf(.{ .view = state.count.view() });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 10 } });
        try builder.leaf(.{ .view = state.more.view() });
        try builder.leaf(.{ .view = state.open.view() });
        builder.close();
        const said = if (state.is_open) "The other window is open" else "The other one is closed";
        try builder.leaf(label(said));
        builder.close();
    }
};

fn label(bytes: []const u8) gpuzi.Element {
    return .{ .text = .{ .bytes = bytes, .style = .{ .size = 13, .color = quiet } } };
}

const Details = struct {
    const Context = gpuzi.Context(Details);

    state: struct {
        count: gpuzi.Entity(Count),
        more: gpuzi.Entity(gpuzi.Button),
        close: gpuzi.Entity(gpuzi.Button),
        bar: gpuzi.Entity(gpuzi.TitleBar),
        /// Which hears that it closed.
        main: ?gpuzi.Entity(Main) = null,
    },

    pub fn more(details: *Details, context: *Context) void {
        add(context, details.state.count);
    }

    pub fn shut(details: *Details, context: *Context) void {
        context.close_window(1);
        var first = context.lease(details.state.main.?).?;
        defer first.release();
        first.value.state.is_open = false;
        first.context.notify();
    }

    pub fn describe(details: *const Details, _: *const Context, builder: *gpuzi.Builder) !void {
        const state = &details.state;
        try builder.open(.{});
        defer builder.close();
        try builder.leaf(.{ .view = state.bar.view() });
        try builder.open(.{ .style = .{ .padding = .all(20), .gap = 12, .align_items = .start } });
        try builder.leaf(label("Second window"));
        try builder.leaf(.{ .view = state.count.view() });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 10 } });
        try builder.leaf(.{ .view = state.more.view() });
        try builder.leaf(.{ .view = state.close.view() });
        builder.close();
        builder.close();
    }
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var validation = false;
    var title_bar: gpuzi.TitleBarBy = .desktop;
    for (words[1..]) |word| {
        if (std.mem.eql(u8, word, "--validation")) {
            validation = true;
        } else if (std.mem.eql(u8, word, "--own-title-bar")) {
            title_bar = .app;
        } else return error.UnknownFlag;
    }
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = &.{
            .of(Main, 1),
            .of(Details, 1),
            .of(Count, 1),
            .of(gpuzi.Button, 4),
            .of(gpuzi.TitleBar, 2),
        },
        .windows = 2,
    });
    defer ui.deinit(init.gpa);
    const store = &ui.store;
    const count = try store.create(Count, .{ .state = .{} });
    const details = try store.create(Details, .{ .state = .{
        .count = count,
        .more = try store.create(gpuzi.Button, .{ .data = .{ .label = "Add one" } }),
        .close = try store.create(gpuzi.Button, .{ .data = .{ .label = "Close" } }),
        .bar = try store.create(gpuzi.TitleBar, .{ .data = .{ .title = "gpuzi details" } }),
    } });
    const main_view = try store.create(Main, .{ .state = .{
        .count = count,
        .more = try store.create(gpuzi.Button, .{ .data = .{ .label = "Add one" } }),
        .open = try store.create(gpuzi.Button, .{ .data = .{ .label = "Other window" } }),
        .details = details,
        .bar = try store.create(gpuzi.TitleBar, .{ .data = .{ .title = "gpuzi windows" } }),
    } });
    tie(store, main_view, details);
    ui.show(main_view);
    ui.tell_closed(1, main_view, .closed);
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi windows",
        .app_id = "dev.gpuzi.windows",
        .size = .{ .width = 320, .height = 254 },
        .title_bar = title_bar,
        .size_min = .{ .width = 260, .height = 200 },
        .background = background,
        .validation = validation,
        .complaints = &complaints,
        .windows = 2,
    });
    const result = app.run(ui.view());
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}

fn tie(store: anytype, main_view: gpuzi.Entity(Main), details: gpuzi.Entity(Details)) void {
    const main_state = store.read(main_view).?.state;
    const detail_state = store.read(details).?.state;
    const handlers = [_]struct { gpuzi.Entity(gpuzi.Button), gpuzi.Handler }{
        .{ main_state.more, main_view.on(.more) },
        .{ main_state.open, main_view.on(.toggle) },
        .{ detail_state.more, details.on(.more) },
        .{ detail_state.close, details.on(.shut) },
    };
    for (handlers) |pair| {
        var button = store.lease(pair[0]).?;
        button.value.state.on_press = pair[1];
        button.release();
    }
    var second = store.lease(details).?;
    second.value.state.main = main_view;
    second.release();
}
