//! How long texts take with the load of docs/budgets/phase-3.md, from a change in the app to the
//! instances that the graphics card would draw. Only the drawing itself is missing.
//!
//! It only prints. What it says about one computer goes to the budget by hand.

const std = @import("std");
const core = @import("core");
const files = @import("test_fonts");
const gpu = @import("gpu");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");

const samples_count = 1_000;
const samples_count_all = 200;
const lines_count = 60;
const line_length = 240;
const rows_count = 3_000;

const words = [_][]const u8{
    "window",
    "tiếng",
    "Việt",
    "file",
    "settings",
    "affix",
    "naïve",
    "Archive",
    "reply",
    "to",
    "AVATAR",
    "today",
    "draft",
    "Österreich",
    "invoice",
    "number",
    "in",
    "project",
    "folder",
    "the",
    "shared",
    "copy",
    "Ngôn",
    "ngữ",
};

/// One text, different for each `seed`.
const Line = struct {
    const Context = core.Context(Line);

    state: struct { seed: u32, length: u32, height: f32 },

    pub fn describe(line: *const Line, _: *const Context, builder: *core.Builder) !void {
        var buffer: [1_024]u8 = undefined;
        try builder.leaf(.{
            .style = .{ .height = .{ .points = line.state.height }, .shrink = 0 },
            .text = .{
                .bytes = write(&buffer, line.state.seed, line.state.length),
                .style = .{ .size = 14, .wraps = false },
            },
        });
    }

    fn write(buffer: []u8, seed: u32, length: u32) []const u8 {
        var prng: std.Random.DefaultPrng = .init(seed);
        var used: usize = 0;
        var count: usize = 0;
        while (count < length) {
            const word = words[prng.random().uintLessThan(usize, words.len)];
            @memcpy(buffer[used..][0..word.len], word);
            buffer[used + word.len] = ' ';
            used += word.len + 1;
            count += (std.unicode.utf8CountCodepoints(word) catch unreachable) + 1;
        }
        return buffer[0 .. used - 1];
    }
};

const Page = struct {
    const Context = core.Context(Page);

    state: struct {} = .{},
    data: struct { lines: []const core.Entity(Line) },

    pub fn deinit(_: *Page) void {}

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .clips = true });
        for (page.data.lines) |line| try builder.leaf(.{
            .key = line.handle.index + 1,
            .style = .{ .shrink = 0 },
            .view = line.view(),
        });
        builder.close();
    }
};

const Bench = struct {
    ui: runtime.Ui,
    app: runtime.HeadlessApp,
    lines: []core.Entity(Line),
    glyphs_count: u32 = 0,
    /// What the last frame took, without the checks that only tests make.
    time_ns: u64 = 0,

    fn init(gpa: std.mem.Allocator, count: u32, length: u32, height: f32) !Bench {
        var ui: runtime.Ui = try .init(gpa, .{
            .entities = &.{ .of(Line, count), .of(Page, 1) },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        const lines = try gpa.alloc(core.Entity(Line), count);
        for (lines, 0..) |*line, seed| line.* = try ui.create(Line, .{ .state = .{
            .seed = @intCast(seed),
            .length = length,
            .height = height,
        } });
        ui.show(try ui.create(Page, .{ .data = .{ .lines = lines } }));
        const size: platform.Size = .{ .width = 1_920, .height = 1_080 };
        return .{ .ui = ui, .app = try .init(gpa, .{ .size = size }), .lines = lines };
    }

    fn deinit(bench: *Bench, gpa: std.mem.Allocator) void {
        bench.app.deinit(gpa);
        bench.ui.deinit(gpa);
        gpa.free(bench.lines);
    }

    /// One frame, as the loop makes it, without the loop. Returns whether it wants another one.
    fn show(bench: *Bench) !bool {
        const target = &bench.app.target;
        target.resize(.{ .width = 1_920, .height = 1_080 });
        const started = try target.start() orelse return error.NotReady;
        const begin_ns = platform.now_ns();
        bench.app.content.start();
        const view = bench.ui.view();
        const wish = try view.draw(view.context, .{
            .time_ns = 0,
            .geometry = bench.app.geometry,
            .glyphs = &target.glyphs,
        }, bench.app.content.now());
        bench.time_ns = platform.now_ns() - begin_ns;
        const shapes = bench.app.content.items();
        bench.glyphs_count = @intCast(shapes.len);
        const is_shown = try target.finish(started, .transparent, shapes, .everything);
        if (!is_shown) return error.FrameLost;
        _ = view.outcome.?(view.context, .main, .taken);
        target.taken();
        return wish != .rest;
    }

    fn change(bench: *Bench, index: usize, seed: u32) void {
        var lease = bench.ui.lease(bench.lines[index]).?;
        defer lease.release();
        lease.value.state.seed = seed;
        lease.context.notify();
    }
};

fn report(name: []const u8, samples: []u64, glyphs_count: u32) void {
    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    const p99 = samples[samples.len * 99 / 100];
    std.debug.print("{s}: p50 {d:.4} p99 {d:.4} max {d:.4} ms, {d} glyphs seen\n", .{
        name,
        in_ms(samples[samples.len / 2]),
        in_ms(p99),
        in_ms(samples[samples.len - 1]),
        glyphs_count,
    });
}

fn in_ms(time_ns: u64) f64 {
    return @as(f64, @floatFromInt(time_ns)) / std.time.ns_per_ms;
}

pub fn main(init: std.process.Init) !void {
    var samples: [samples_count]u64 = undefined;
    {
        var bench: Bench = try .init(init.gpa, lines_count, line_length, 18);
        defer bench.deinit(init.gpa);
        var frames: u32 = 1;
        samples[0] = 0;
        while (true) : (frames += 1) {
            const is_late = try bench.show();
            samples[0] += bench.time_ns;
            if (!is_late) break;
        }
        std.debug.print("the first window needed {d} frames\n", .{frames});
        report("a window of text, nothing in the atlas", samples[0..1], bench.glyphs_count);
        for (samples[0..samples_count_all], 1..) |*sample, round| {
            for (0..lines_count) |index| {
                bench.change(index, @intCast(round * lines_count + index));
            }
            _ = try bench.show();
            sample.* = bench.time_ns;
        }
        report("a window of other text", samples[0..samples_count_all], bench.glyphs_count);
        for (&samples) |*sample| {
            bench.ui.inner.frame_of(.main).is_owed = true;
            _ = try bench.show();
            sample.* = bench.time_ns;
        }
        report("the same window again", &samples, bench.glyphs_count);
    }
    var bench: Bench = try .init(init.gpa, rows_count, 30, 24);
    defer bench.deinit(init.gpa);
    while (try bench.show()) {}
    for (&samples, 0..) |*sample, index| {
        bench.change(index % 20, @intCast(100_000 + index));
        _ = try bench.show();
        sample.* = bench.time_ns;
    }
    report("one label of 3,000", &samples, bench.glyphs_count);
}
