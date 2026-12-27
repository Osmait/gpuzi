//! Lists of rows, and the options of a select, of which only a few are seen.

const std = @import("std");
const gpuzi = @import("gpuzi");
const files = @import("test_fonts");
const growth = @import("growth.zig");
const Person = gpuzi.testing.Person;
const Report = growth.Report;

pub const name = "growth.lists";

const Kind = enum { rows, measured, select };
const list_key = 1;
const row_height = 20;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        kind: Kind,
        count: u32,
        chosen: ?u32 = null,
        select: gpuzi.Entity(gpuzi.Select),
    },

    pub fn choose(page: *Page, context: *Context, row: u32) void {
        page.state.chosen = row;
        context.notify();
    }

    pub fn reveal(page: *Page, context: *Context, row: u32) void {
        context.reveal_row(list_key, row);
        page.state.chosen = row;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const state = &page.state;
        const element: gpuzi.Element = .{
            .key = list_key,
            .style = .{ .height = .{ .points = 200 }, .width = .{ .points = 300 } },
            .scroll = &.{},
        };
        const rows = switch (state.kind) {
            .select => return builder.leaf(.{ .view = state.select.view() }),
            .rows => try builder.open_rows(element, .{
                .count = state.count,
                .row_height = row_height,
            }),
            .measured => try builder.open_measured_rows(element, .{
                .count = state.count,
                .least_height = row_height,
            }),
        };
        for (rows.first..rows.end) |index| {
            const row: u32 = @intCast(index);
            const lower: f32 = if (state.kind == .measured) @floatFromInt(row % 3 * 4) else 0;
            try builder.leaf(.{
                .key = 2 + index,
                .style = .{ .height = .{ .points = row_height + lower } },
                .fill = if (row == state.chosen) (gpuzi.Theme{}).border else .transparent,
                .hovered_fill = (gpuzi.Theme{}).hovered,
                .on_click = context.on_with(.choose, row),
                .text = .{ .bytes = "a row" },
            });
        }
        builder.close();
    }
};

const Act = enum { hover, click, wheel, reveal_the_last, reveal_the_next, key };
const acts = std.enums.values(Act);

pub fn check(gpa: std.mem.Allocator, report: *Report) !void {
    for (std.enums.values(Kind)) |kind| {
        if (!report.wants(@tagName(kind))) continue;
        const small: u32 = if (kind == .select) 200 else 5_000;
        const large = small * growth.times;
        var costs: [2][acts.len]u64 = undefined;
        for (&costs, [_]u32{ small, large }) |*each, count| {
            try measure(gpa, report, kind, count, each);
        }
        for (acts, 0..) |act, index| {
            const both = [2]u64{ costs[0][index], costs[1][index] };
            report.compare("{t} in {t}", .{ act, kind }, .not, both, large - small);
        }
    }
}

fn measure(
    gpa: std.mem.Allocator,
    report: *const Report,
    kind: Kind,
    count: u32,
    costs: *[acts.len]u64,
) !void {
    const names = try gpa.alloc([]const u8, if (kind == .select) count else 1);
    defer gpa.free(names);
    @memset(names, "an option");
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = &.{ .of(Page, 1), .of(gpuzi.Select, 1), .of(gpuzi.SelectList, 1) },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(gpa);
    const select = try ui.create(gpuzi.Select, .{ .data = .{ .options = names } });
    const page = try ui.create(Page, .{ .state = .{
        .kind = kind,
        .count = count,
        .select = select,
    } });
    ui.show(page);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    if (kind == .select) try person.clicks_at(20, 10);
    for (acts, costs) |act, *cost| {
        // What is new the first time is not what grows.
        for (0..2) |time| {
            if (act == .reveal_the_last or act == .reveal_the_next) {
                _ = ui.inner.store.dispatch(page.on_with(.reveal, 0));
                try person.does(&.{});
            }
            const before = report.read();
            const y: f32 = @floatFromInt(70 + time * 40);
            switch (act) {
                .hover => try person.does(&.{.{ .pointer_entered = .{ .x = 50, .y = y } }}),
                .click => if (kind != .select) try person.clicks_at(50, y),
                .wheel => try person.does(&.{.{ .scrolled = .{ .x = 0, .y = 30 } }}),
                .reveal_the_last => _ = ui.inner.store.dispatch(page.on_with(.reveal, count - 1)),
                .reveal_the_next => _ = ui.inner.store.dispatch(page.on_with(.reveal, count - 2)),
                .key => try person.presses("down"),
            }
            try person.does(&.{});
            cost.* = report.read() - before;
        }
    }
}
