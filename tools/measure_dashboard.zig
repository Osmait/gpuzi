//! How long the app of gui-bench takes to answer, without a screen: from the event to what the
//! graphics card would draw. The steps are the ones of the bench (`bench/README.md`).
//!
//! measure_dashboard [ROWS] [STEP]

const std = @import("std");
const dashboard = @import("dashboard");
const steps = @import("dashboard_steps.zig");
const Desk = @import("desk.zig").Desk;
const Step = steps.Step;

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
    try steps.enter(&desk);
    for (std.enums.values(Step)) |step| {
        if (only) |wanted| if (step != wanted) continue;
        try steps.prepare(&desk, step);
        // The pages take long enough to be told apart from the noise with fewer.
        const count: usize = if (step == .page_messages or step == .page_overview) 50 else 200;
        for (desk.samples[0..count], 0..) |*sample, index| {
            sample.* = try steps.take(&desk, step, index);
        }
        desk.report(@tagName(step), count);
        try steps.leave(&desk, step);
    }
}
