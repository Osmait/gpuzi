//! A game, with what phase 2 can do: put out all the lights. Clicking one changes it and its
//! neighbours. Each light is a view of its own, so a click describes five views and not the board.
//!
//! lights [--validation]

const std = @import("std");
const gpuzi = @import("gpuzi");

const side = 5;
const lights_count = side * side;
const no_desktop =
    "No Wayland desktop answers. Is WAYLAND_DISPLAY set in this terminal? " ++
    "`systemctl --user show-environment` may list its value.";

const yellow: gpuzi.Color = .{ .red = 249, .green = 226, .blue = 175 };
const dark: gpuzi.Color = .{ .red = 49, .green = 50, .blue = 68 };
const edge: gpuzi.Color = .{ .red = 88, .green = 91, .blue = 112 };
const green: gpuzi.Color = .{ .red = 166, .green = 227, .blue = 161 };

/// Which lights are clicked, starting with all of them out, to prepare each board. Clicking the
/// same ones again solves it, so every board has a solution.
const boards = [_][]const u32{
    &.{12},
    &.{ 6, 18 },
    &.{ 0, 4, 20, 24 },
    &.{ 2, 10, 12, 14, 22 },
    &.{ 1, 5, 8, 13, 16, 19, 23 },
};

const Light = struct {
    state: struct { is_lit: bool = false } = .{},

    pub fn describe(
        light: *const Light,
        _: *const gpuzi.Context(Light),
        builder: *gpuzi.Builder,
    ) !void {
        const is_lit = light.state.is_lit;
        try builder.leaf(.{
            .style = .{ .grow = 1 },
            .fill = if (is_lit) yellow else dark,
            .radius = 12,
            .border_width = 1,
            .border_color = if (is_lit) yellow else edge,
            .shadow = if (is_lit) .{ .blur = 16, .color = yellow } else .none,
        });
    }
};

const Board = struct {
    const Context = gpuzi.Context(Board);

    state: struct {
        lights: [lights_count]gpuzi.Entity(Light),
        number: u32 = 0,
        is_solved: bool = false,
    },

    /// The only thing that a person can do here.
    pub fn press(board: *Board, context: *Context, place: u32) void {
        if (board.state.is_solved) {
            board.state.number += 1;
            if (board.state.number == boards.len) board.state.number = 0;
            board.state.is_solved = false;
            board.prepare(context);
            return context.notify();
        }
        board.toggle_around(context, place);
        if (board.lit_count(context) > 0) return;
        board.state.is_solved = true;
        context.notify();
    }

    fn prepare(board: *const Board, context: *Context) void {
        for (boards[board.state.number]) |place| board.toggle_around(context, place);
    }

    fn toggle_around(board: *const Board, context: *Context, place: u32) void {
        const row = place / side;
        const column = place % side;
        board.toggle(context, place);
        if (row > 0) board.toggle(context, place - side);
        if (row < side - 1) board.toggle(context, place + side);
        if (column > 0) board.toggle(context, place - 1);
        if (column < side - 1) board.toggle(context, place + 1);
    }

    fn toggle(board: *const Board, context: *Context, place: u32) void {
        var light = context.lease(board.state.lights[place]) orelse return;
        defer light.release();
        light.value.state.is_lit = !light.value.state.is_lit;
        light.context.notify();
    }

    fn lit_count(board: *const Board, context: *const Context) u32 {
        var count: u32 = 0;
        for (board.state.lights) |each| {
            const light = context.read(each) orelse continue;
            count += @intFromBool(light.state.is_lit);
        }
        return count;
    }

    pub fn describe(board: *const Board, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .style = .{ .padding = .all(24), .gap = 12 },
            .border_width = 4,
            .border_color = if (board.state.is_solved) green else .transparent,
        });
        for (0..side) |row| {
            try builder.open(.{ .style = .{ .direction = .row, .grow = 1, .gap = 12 } });
            for (0..side) |column| {
                const place: u32 = @intCast(row * side + column);
                try builder.open(.{
                    .style = .{ .grow = 1 },
                    .on_click = context.on_with(.press, place),
                });
                try builder.leaf(.{
                    .style = .{ .grow = 1 },
                    .view = board.state.lights[place].view(),
                });
                builder.close();
            }
            builder.close();
        }
        builder.close();
    }
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const validation = words.len > 1 and std.mem.eql(u8, words[1], "--validation");
    if (words.len > 1 and !validation) return error.UnknownFlag;

    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = &.{ .of(Light, lights_count), .of(Board, 1) },
        .fonts = null,
    });
    defer ui.deinit(init.gpa);
    var lights: [lights_count]gpuzi.Entity(Light) = undefined;
    for (&lights) |*light| light.* = try ui.store.create(Light, .{});
    const board = try ui.store.create(Board, .{ .state = .{ .lights = lights } });
    var lease = ui.store.lease(board).?;
    lease.value.prepare(&lease.context);
    lease.release();
    ui.show(board);

    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    app.init(init.gpa, .{
        .title = "gpuzi lights",
        .app_id = "dev.gpuzi.lights",
        .size = .{ .width = 480, .height = 480 },
        .validation = validation,
        .complaints = &complaints,
    }) catch |failure| {
        if (failure == error.ConnectFailed) std.debug.print("{s}\n", .{no_desktop});
        return failure;
    };
    const result = app.run(ui.view());
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
