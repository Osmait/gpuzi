//! How long the app of gui-bench takes to answer, without a screen: from the event to what the
//! graphics card would draw. The steps are the ones of the bench (`bench/README.md`).
//!
//! measure_dashboard [ROWS] [STEP]

const std = @import("std");
const dashboard = @import("dashboard");
const platform = @import("platform");
const Desk = @import("desk.zig").Desk;

const Step = enum {
    hover_row,
    hover_nav,
    click_sort,
    click_filter,
    click_compare,
    click_menu,
    key_search,
    page_messages,
    page_overview,
    /// Beside the messages, which do not change.
    key_type,
    scroll,
    resize,
};

const Point = struct { x: f32, y: f32 };

const places = struct {
    const overview: Point = .{ .x = 120, .y = 100 };
    const messages: Point = .{ .x = 120, .y = 364 };
    const search: Point = .{ .x = 816, .y = 32 };
};

fn move(desk: *Desk, to: Point) !u64 {
    return desk.measure(.{ .pointer_moved = .{ .x = to.x, .y = to.y } });
}

/// What the mouse does before it presses is not counted.
fn click(desk: *Desk, at: Point) !u64 {
    _ = try move(desk, at);
    const press_ns = try desk.measure(.{ .button_pressed = .left });
    return press_ns + try desk.measure(.{ .button_released = .left });
}

fn take(desk: *Desk, step: Step, index: usize) !u64 {
    const is_even = index % 2 == 0;
    return switch (step) {
        .hover_row => move(desk, .{ .x = 760, .y = if (is_even) 674 else 778 }),
        .hover_nav => move(desk, .{ .x = 120, .y = if (is_even) 232 else 320 }),
        .click_sort => click(desk, .{ .x = 1_202, .y = 574 }),
        .click_filter => click(desk, .{ .x = 949, .y = 384 }),
        .click_compare => click(desk, .{ .x = 1_216, .y = 426 }),
        .click_menu => click(desk, .{ .x = 1_148, .y = 32 }),
        // No customer has it, so it hides every order.
        .key_search => if (is_even) desk.letter("z") else desk.stroke("backspace"),
        .key_type => if (is_even) desk.letter("a") else desk.stroke("backspace"),
        .page_messages => time_ns: {
            _ = try click(desk, places.overview);
            break :time_ns click(desk, places.messages);
        },
        .page_overview => time_ns: {
            _ = try click(desk, places.messages);
            break :time_ns click(desk, places.overview);
        },
        .scroll => desk.measure(.{ .scrolled = .{ .x = 0, .y = if (is_even) 40 else -40 } }),
        .resize => desk.resize(.{
            .width = if (is_even) 1_272 else 1_280,
            .height = if (is_even) 792 else 800,
        }),
    };
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    const rows = if (words.len > 1) try std.fmt.parseInt(u32, words[1], 10) else 3_000;
    const only = if (words.len > 2) std.meta.stringToEnum(Step, words[2]) orelse
        return error.UnknownStep else null;
    const ui = try dashboard.create_ui(arena, init.gpa, .{ .rows = rows });
    defer ui.deinit(init.gpa);
    var desk: Desk = try .init(init.gpa, ui, .{ .width = 1_280, .height = 800 });
    defer desk.app.deinit(init.gpa);
    _ = try desk.measure(.focus_gained);
    _ = try desk.measure(.{ .pointer_entered = .{ .x = 500, .y = 32 } });
    for (std.enums.values(Step)) |step| {
        if (only) |wanted| if (step != wanted) continue;
        if (step == .key_search) _ = try click(&desk, places.search);
        if (step == .key_type) {
            _ = try click(&desk, places.messages);
            _ = try click(&desk, places.search);
        }
        if (step == .scroll) _ = try move(&desk, .{ .x = 760, .y = 720 });
        // The pages take long enough to be told apart from the noise with fewer.
        const count: usize = if (step == .page_messages or step == .page_overview) 50 else 200;
        for (desk.samples[0..count], 0..) |*sample, index| {
            sample.* = try take(&desk, step, index);
        }
        desk.report(@tagName(step), count);
        if (step == .page_messages or step == .key_type) _ = try click(&desk, places.overview);
    }
}
