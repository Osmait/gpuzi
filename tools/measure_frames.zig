//! How much CPU a frame takes in a real window of the whole screen, with a list of 3,000 rows and a
//! text field over it (G5.1, docs/budgets/phase-5.md). Each frame has one step of work: the time
//! goes from the key or the wheel to the frame in the hands of the compositor.
//!
//! measure-frames cursor|row|scroll [--whole] [--warmup N] [--seconds N] [--samples FILE]
//!
//! `cursor` moves the one of the field, `row` the row that is chosen, and `scroll` the list. With
//! `--whole` every row is in the tree, and not only those that are seen. The file gets one integer
//! of nanoseconds per line.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");

const rows_count = 3_000;
const row_height = 24;
const samples_max = 1 << 15;
const list_key = 1;

const Work = enum { cursor, row, scroll };

const white: scene.Color = .{ .red = 205, .green = 214, .blue = 244 };
const blue: scene.Color = .{ .red = 69, .green = 90, .blue = 140 };
const gray: scene.Color = .{ .red = 49, .green = 50, .blue = 68 };

const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        field: core.Entity(elements.TextField),
        is_whole: bool,
        chosen: u32 = 0,
    },

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 } });
        try builder.leaf(.{ .view = page.state.field.view(), .style = .{ .shrink = 0 } });
        const list: core.Element = .{
            .key = list_key,
            .style = .{ .grow = 1, .basis = .{ .points = 0 }, .min_height = .{ .points = 0 } },
            .scroll = &.{},
        };
        if (page.state.is_whole) {
            try builder.open(list);
            try page.describe_rows(builder, 0, rows_count);
        } else {
            const rows = try builder.open_rows(list, .{
                .count = rows_count,
                .row_height = row_height,
            });
            try page.describe_rows(builder, rows.first, rows.end);
        }
        builder.close();
        builder.close();
    }

    fn describe_rows(page: *const Page, builder: *core.Builder, first: u32, end: u32) !void {
        var buffer: [64]u8 = undefined;
        for (first..end) |index| {
            const row: u32 = @intCast(index);
            const label = std.fmt.bufPrint(&buffer, "{d}. The label of a row of the list", .{row});
            const is_chosen = row == page.state.chosen;
            try builder.leaf(.{
                .key = row + 1,
                .style = .{ .height = .{ .points = row_height }, .padding = .all(4) },
                .fill = if (is_chosen) blue else if (row % 2 == 0) gray else .transparent,
                .text = .{
                    .bytes = label catch unreachable,
                    .style = .{ .size = 13, .line_height = 1.2, .color = white },
                },
            });
        }
    }
};

/// The app with a step of work before each frame. That is the only difference with any other app.
const Bench = struct {
    app: *runtime.App,
    ui: *runtime.Ui,
    page: core.Entity(Page),
    work: Work,
    warmup_ns: u64,
    seconds_ns: u64,
    start_ns: ?u64 = null,
    state: platform.InputState = .{},
    step_count: u32 = 0,
    size: ?platform.Size = null,
    is_resized: bool = false,
    scale_120: u32 = 0,

    fn view(bench: *Bench) runtime.View {
        // Without `input`: the mouse of whoever measures would be work that nobody asked for.
        return .{
            .context = bench,
            .draw = &draw,
            .outcome = &hear,
            .start = &start,
            .primitives_max = bench.ui.view().primitives_max,
        };
    }

    fn draw(
        context: *anyopaque,
        frame: runtime.Frame,
        target: *scene.Scene,
    ) error{SceneFull}!runtime.Wish {
        const bench: *Bench = @ptrCast(@alignCast(context));
        bench.follow_clock(frame);
        const begin_ns = platform.now_ns();
        bench.step(frame.time_ns);
        const inner = bench.ui.view();
        _ = try inner.draw(inner.context, frame, target);
        update_ns = platform.now_ns() - begin_ns;
        return .animate;
    }

    fn start(context: *anyopaque, clipboard: platform.Clipboard) void {
        const bench: *Bench = @ptrCast(@alignCast(context));
        const inner = bench.ui.view();
        inner.start.?(inner.context, clipboard);
        bench.state.apply(.{ .pointer_entered = .{ .x = 300, .y = 500 } });
        bench.state.apply(.focus_gained);
    }

    fn hear(
        context: *anyopaque,
        window: @import("stdx").WindowIndex,
        outcome: runtime.Outcome,
    ) runtime.Reaction {
        const bench: *Bench = @ptrCast(@alignCast(context));
        const inner = bench.ui.view();
        return inner.outcome.?(inner.context, window, outcome);
    }

    /// Only frames after the warm-up count, and they must all have the same size.
    fn follow_clock(bench: *Bench, frame: runtime.Frame) void {
        const start_ns = bench.start_ns orelse frame.time_ns;
        bench.start_ns = start_ns;
        const elapsed_ns = frame.time_ns - start_ns;
        is_warm = elapsed_ns >= bench.warmup_ns;
        if (is_warm) {
            const size = bench.size orelse frame.geometry.size;
            bench.size = size;
            bench.scale_120 = frame.geometry.scale_120;
            if (!std.meta.eql(size, frame.geometry.size)) bench.is_resized = true;
        }
        if (elapsed_ns >= bench.warmup_ns + bench.seconds_ns) bench.app.close();
    }

    fn step(bench: *Bench, time_ns: u64) void {
        const count = bench.step_count;
        bench.step_count += 1;
        switch (bench.work) {
            // Back and forth, so that the text is always as long.
            .cursor => bench.say(time_ns, .{ .key_pressed = .{
                .key = @fromBackingInt(30),
                .stroke = if (count / 40 % 2 == 0) core.stroke("left") else core.stroke("right"),
            } }),
            .row => {
                {
                    var lease = bench.ui.lease(bench.page).?;
                    defer lease.release();
                    lease.value.state.chosen = triangle(count, rows_count - 1);
                    if (!lease.value.state.is_whole) {
                        lease.context.reveal_row(list_key, lease.value.state.chosen);
                    }
                    lease.context.notify();
                }
                // A key that nobody hears, after which the list scrolls to the row.
                bench.say(time_ns, .{ .key_released = @fromBackingInt(30) });
            },
            .scroll => {
                const is_down = triangle(count + 1, 1_000) > triangle(count, 1_000);
                const distance: f32 = if (is_down) 45 else -45;
                bench.say(time_ns, .{ .scrolled = .{ .x = 0, .y = distance } });
            },
        }
    }

    fn say(bench: *Bench, time_ns: u64, input: platform.Input) void {
        const inner = bench.ui.view();
        _ = inner.input.?(inner.context, .{
            .time_ns = time_ns,
            .input = input,
            .state = &bench.state,
        });
    }
};

/// Goes up to `most` and down again, for ever.
fn triangle(count: u32, most: u32) u32 {
    const place = count % (2 * most);
    return if (place <= most) place else 2 * most - place;
}

const Samples = struct {
    values: [samples_max]u64 = undefined,
    count: u32 = 0,

    fn add(samples: *Samples, value: u64) void {
        if (samples.count == samples_max) return;
        samples.values[samples.count] = value;
        samples.count += 1;
    }

    fn write(samples: *const Samples, io: std.Io, path: []const u8) !void {
        const file = try std.Io.Dir.cwd().createFile(io, path, .{});
        defer file.close(io);
        var buffer: [4096]u8 = undefined;
        var writer = file.writer(io, &buffer);
        for (samples.values[0..samples.count]) |value| {
            try writer.interface.print("{d}\n", .{value});
        }
        try writer.interface.flush();
    }

    fn report(samples: *Samples, name: []const u8) void {
        const values = samples.values[0..samples.count];
        if (values.len == 0) return;
        std.mem.sort(u64, values, {}, std.sort.asc(u64));
        std.debug.print("  {s}: p50 {d} p99 {d} max {d} us\n", .{
            name,
            values[values.len / 2] / 1_000,
            values[values.len * 99 / 100] / 1_000,
            values[values.len - 1] / 1_000,
        });
    }
};

var is_warm = false;
/// The step of work and what it changes in the tree, up to the instances.
var update_ns: u64 = 0;
var updates: Samples = .{};
/// From there to the compositor, which is mostly the driver.
var deliveries: Samples = .{};
var frames: Samples = .{};

fn on_frame(times: runtime.Times) void {
    if (!is_warm) return;
    frames.add(times.cpu_ns);
    updates.add(update_ns);
    deliveries.add(times.cpu_ns - update_ns);
}

const Arguments = struct {
    work: Work,
    is_whole: bool = false,
    warmup: u64 = 5,
    seconds: u64 = 30,
    samples: ?[]const u8 = null,
};

fn parse(words: []const [:0]const u8) !Arguments {
    if (words.len < 2) return error.SayWhatToMeasure;
    const work = std.meta.stringToEnum(Work, words[1]) orelse return error.UnknownWork;
    var arguments: Arguments = .{ .work = work };
    var index: u32 = 2;
    while (index < words.len) : (index += 1) {
        const word = words[index];
        if (std.mem.eql(u8, word, "--whole")) {
            arguments.is_whole = true;
            continue;
        }
        index += 1;
        if (index == words.len) return error.MissingValue;
        const value = words[index];
        if (std.mem.eql(u8, word, "--warmup")) {
            arguments.warmup = try std.fmt.parseInt(u64, value, 10);
        } else if (std.mem.eql(u8, word, "--seconds")) {
            arguments.seconds = try std.fmt.parseInt(u64, value, 10);
        } else if (std.mem.eql(u8, word, "--samples")) {
            arguments.samples = value;
        } else return error.UnknownFlag;
    }
    return arguments;
}

pub fn main(init: std.process.Init) !void {
    const arguments = try parse(try init.minimal.args.toSlice(init.arena.allocator()));
    const Field = elements.TextField;
    var ui: runtime.Ui = try .init(init.gpa, .{
        .entities = &.{ .of(Page, 1), .of(Field, 1) },
        // With every row in the tree there are more letters than in any normal window.
        .limits = .{ .glyphs = 256 << 10 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(init.gpa);
    const field = try ui.create(Field, try .init(init.gpa, .{
        .text = .{ .size = 16, .color = white },
        .caret_color = white,
    }));
    {
        var lease = ui.lease(field).?;
        defer lease.release();
        const text = "what somebody looks for in a list of three thousand rows";
        try lease.value.set_text(&lease.context, text);
    }
    const page = try ui.create(Page, .{
        .state = .{ .field = field, .is_whole = arguments.is_whole },
    });
    ui.show(page);
    ui.ask_focus(field, Field.key);
    var app: runtime.App = undefined;
    var bench: Bench = .{
        .app = &app,
        .ui = &ui,
        .page = page,
        .work = arguments.work,
        .warmup_ns = arguments.warmup * std.time.ns_per_s,
        .seconds_ns = arguments.seconds * std.time.ns_per_s,
    };
    try app.init(init.gpa, .{
        .title = "gpuzi frames",
        .app_id = "dev.gpuzi.frames",
        .on_frame = &on_frame,
        // From edge to edge, over everything else.
        .linux = .{ .layer = .{
            .size = .{ .width = 0, .height = 0 },
            .depth = .overlay,
            .reserved = null,
        } },
    }, bench.view());
    const result = app.run();
    app.deinit();
    try result;
    if (bench.is_resized) return error.SizeChangedWhileMeasuring;
    if (arguments.samples) |path| try frames.write(init.io, path);
    const size = bench.size orelse return error.NothingWasMeasured;
    std.debug.print("{t}, {d} x {d} pixels at {d}/120, {d} frames\n", .{
        bench.work,
        size.width,
        size.height,
        bench.scale_120,
        frames.count,
    });
    updates.report("to update the interface");
    deliveries.report("to hand it over");
    frames.report("all");
}
