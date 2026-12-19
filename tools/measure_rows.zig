//! How long the retained core takes with the load of docs/budgets/phase-2.md: a list of 3,000 rows,
//! each with a box, an icon and a label. Nothing is drawn, so no window is needed.
//!
//! It only prints. What it says about one computer goes to the budget by hand.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const platform = @import("platform");
const scene = @import("scene");

const rows_many = 3_000;
const rows_few = 100;
const samples_count = 2_000;
/// Each of these describes every row, so it takes a thousand times longer.
const samples_count_all = 300;

const gray: scene.Color = .{ .red = 69, .green = 71, .blue = 90 };
const blue: scene.Color = .{ .red = 137, .green = 180, .blue = 250 };

const Row = struct {
    const Context = core.Context(Row);

    state: struct { is_on: bool = false, label_width: f32 = 100 } = .{},

    pub fn toggle(row: *Row, context: *Context) void {
        row.state.is_on = !row.state.is_on;
        context.notify();
    }

    pub fn describe(row: *const Row, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{
            .style = .{ .direction = .row, .height = .{ .points = 24 }, .gap = 8 },
            .fill = gray,
            .on_click = context.on(.toggle),
        });
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 16 } },
            .fill = if (row.state.is_on) blue else gray,
        });
        const content: layout.Size = .{ .width = row.state.label_width, .height = 14 };
        try builder.leaf(.{ .style = .{ .content = content }, .fill = blue });
        builder.close();
    }
};

const List = struct {
    const Context = core.Context(List);

    state: struct {} = .{},
    data: struct { rows: []const core.Entity(Row) },

    pub fn deinit(_: *List) void {}

    pub fn describe(list: *const List, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .clips = true });
        for (list.data.rows) |row| {
            try builder.leaf(.{
                .key = row.handle.index + 1,
                .style = .{ .shrink = 0 },
                .view = row.view(),
            });
        }
        builder.close();
    }
};

const Change = enum { icon, label, everything, nothing };

const Bench = struct {
    store: core.Store,
    frame: core.Frame,
    rows: []core.Entity(Row),

    fn init(gpa: std.mem.Allocator, rows_count: u32) !Bench {
        var store: core.Store = try .init(gpa, &.{ .of(Row, rows_count), .of(List, 1) });
        const size: layout.Size = .{ .width = 900, .height = 600 };
        var frame: core.Frame = try .init(gpa, .{}, size);
        const rows = try gpa.alloc(core.Entity(Row), rows_count);
        for (rows) |*row| row.* = try store.create(Row, .{});
        const list = try store.create(List, .{ .data = .{ .rows = rows } });
        frame.set_root(list.view());
        var bench: Bench = .{ .store = store, .frame = frame, .rows = rows };
        try bench.show();
        return bench;
    }

    fn deinit(bench: *Bench, gpa: std.mem.Allocator) void {
        bench.frame.deinit(gpa);
        bench.store.deinit(gpa);
        gpa.free(bench.rows);
    }

    fn show(bench: *Bench) !void {
        var views = bench.store.dirty_views();
        while (views.next()) |view| {
            bench.frame.mark(view);
            _ = bench.store.take_dirty(view);
        }
        switch (bench.frame.build(bench.store.source())) {
            .prepared => |number| {
                bench.frame.submit(number);
                if (!bench.frame.present(number)) return error.FrameLost;
            },
            .nothing => {},
            .refused => return error.Refused,
        }
    }

    fn apply(bench: *Bench, change: Change, index: u32) void {
        // One that can be seen, as after a click.
        const visible_max = 20;
        switch (change) {
            .icon => _ = bench.store.dispatch(bench.rows[index % visible_max].on(.toggle)),
            .label => bench.grow_label(index % visible_max, index),
            .everything => for (bench.rows) |row| {
                _ = bench.store.dispatch(row.on(.toggle));
            },
            .nothing => {},
        }
    }

    fn grow_label(bench: *Bench, row: u32, index: u32) void {
        var lease = bench.store.lease(bench.rows[row]).?;
        defer lease.release();
        lease.value.state.label_width = @floatFromInt(60 + index % 50);
        lease.context.notify();
    }

    fn measure(bench: *Bench, change: Change, samples: []u64) !void {
        for (samples, 0..) |*sample, index| {
            const begin_ns = platform.now_ns();
            bench.apply(change, @intCast(index));
            try bench.show();
            sample.* = platform.now_ns() - begin_ns;
        }
        std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    }
};

pub fn main(init: std.process.Init) !void {
    var storage: [samples_count]u64 = undefined;
    for ([_]u32{ rows_few, rows_many }) |rows_count| {
        var bench: Bench = try .init(init.gpa, rows_count);
        defer bench.deinit(init.gpa);
        for (std.enums.values(Change)) |change| {
            const count: u32 = if (change == .everything) samples_count_all else samples_count;
            const samples = storage[0..count];
            try bench.measure(change, samples);
            std.debug.print("{d} rows, {t}: p50 {d} p99 {d} max {d} ns\n", .{
                rows_count,
                change,
                samples[count / 2],
                samples[count * 99 / 100],
                samples[count - 1],
            });
        }
    }
}
