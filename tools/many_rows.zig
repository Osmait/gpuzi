//! A list of rows that are a view each, with a box, an icon and a label, and nobody who draws it.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");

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

pub const Change = enum { icon, label, everything, nothing };

pub const ManyRows = struct {
    store: core.Store,
    frame: core.Frame,
    rows: []core.Entity(Row),

    pub fn init(gpa: std.mem.Allocator, rows_count: u32) !ManyRows {
        var store: core.Store = try .init(gpa, &.{ .of(Row, rows_count), .of(List, 1) });
        const size: layout.Size = .{ .width = 900, .height = 600 };
        var frame: core.Frame = try .init(gpa, .{}, size);
        const rows = try gpa.alloc(core.Entity(Row), rows_count);
        for (rows) |*row| row.* = try store.create(Row, .{});
        const list = try store.create(List, .{ .data = .{ .rows = rows } });
        frame.set_root(list.view());
        var bench: ManyRows = .{ .store = store, .frame = frame, .rows = rows };
        try bench.show();
        return bench;
    }

    pub fn deinit(bench: *ManyRows, gpa: std.mem.Allocator) void {
        bench.frame.deinit(gpa);
        bench.store.deinit(gpa);
        gpa.free(bench.rows);
    }

    pub fn show(bench: *ManyRows) !void {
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

    pub fn apply(bench: *ManyRows, change: Change, index: u32) void {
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

    fn grow_label(bench: *ManyRows, row: u32, index: u32) void {
        var lease = bench.store.lease(bench.rows[row]).?;
        defer lease.release();
        lease.value.state.label_width = @floatFromInt(60 + index % 50);
        lease.context.notify();
    }
};
