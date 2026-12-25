//! What a person does in the app of gui-bench, step by step (`bench/README.md`), for the tools that
//! tell its time and for the one that counts what it costs.

const platform = @import("platform");
const Desk = @import("desk.zig").Desk;

pub const Step = enum {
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

pub fn take(desk: *Desk, step: Step, index: usize) !u64 {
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

/// The mouse comes to the window, before any step.
pub fn enter(desk: *Desk) !void {
    _ = try desk.measure(.focus_gained);
    _ = try desk.measure(.{ .pointer_entered = .{ .x = 500, .y = 32 } });
}

/// Goes where the step happens.
pub fn prepare(desk: *Desk, step: Step) !void {
    switch (step) {
        .key_search => _ = try click(desk, places.search),
        .key_type => {
            _ = try click(desk, places.messages);
            _ = try click(desk, places.search);
        },
        .scroll => _ = try move(desk, .{ .x = 760, .y = 720 }),
        else => {},
    }
}

/// Comes back from there.
pub fn leave(desk: *Desk, step: Step) !void {
    if (step == .page_messages or step == .key_type) _ = try click(desk, places.overview);
}
