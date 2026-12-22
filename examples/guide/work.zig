//! Time and threads: a clock that counts seconds, and work that another thread does and tells of.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// The first channel of `options`.
const channel = 0;

/// What the other thread does. It touches nothing of the interface.
const Job = struct {
    thread: ?std.Thread = null,
    is_stopped: std.atomic.Value(bool) = .init(false),

    fn start(job: *Job, socket: std.c.fd_t) !void {
        job.is_stopped.store(false, .monotonic);
        job.thread = try std.Thread.spawn(.{}, work, .{ job, socket });
    }

    /// Adds many numbers, and writes a line with each hundredth part that is done.
    fn work(job: *Job, socket: std.c.fd_t) void {
        // The app then hears that the channel closed.
        defer _ = std.c.close(socket);
        var sum: u64 = 0;
        for (1..101) |percent| {
            if (job.is_stopped.load(.monotonic)) return;
            for (0..1_000_000) |number| sum +%= number *% percent;
            std.mem.doNotOptimizeAway(sum);
            var room: [8]u8 = undefined;
            const line = std.fmt.bufPrint(&room, "{d}\n", .{percent}) catch unreachable;
            // Without anybody at the other end there is nothing more to do.
            const sent = std.c.send(socket, line.ptr, line.len, std.c.MSG.NOSIGNAL);
            if (sent != line.len) return;
        }
    }

    /// Before the memory that it uses goes away.
    fn finish(job: *Job) void {
        job.is_stopped.store(true, .monotonic);
        if (job.thread) |thread| thread.join();
        job.thread = null;
    }
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        seconds: u32 = 0,
        percent: u32 = 0,
        is_working: bool = false,
        timer: gpuzi.Timer = .none,
    } = .{},
    /// Pointers go here: the state has none.
    data: struct { channels: *gpuzi.Channels, job: *Job },

    /// Both belong to `main`.
    pub fn deinit(page: *Page) void {
        page.* = undefined;
    }

    pub fn start(page: *Page, context: *Context) void {
        if (page.state.is_working) return;
        page.state.is_working = true;
        page.state.percent = 0;
        page.state.seconds = 0;
        // Without a timer free the seconds do not move, and the rest works.
        page.state.timer = context.timers().every(context.on(.tick), std.time.ns_per_s) catch .none;
        context.notify();
        // Without one, the app hears that the channel closed.
        const socket = page.data.channels.open_pair(channel, .lines) orelse return;
        page.data.job.start(socket) catch {
            _ = std.c.close(socket);
        };
    }

    pub fn tick(page: *Page, context: *Context) void {
        page.state.seconds += 1;
        context.notify();
    }

    /// `main` says that what comes through the channel is for this one.
    pub fn hear(page: *Page, context: *Context, what: gpuzi.Arrival) void {
        switch (what) {
            // Gone when this returns, so what matters is kept now.
            .line => page.state.percent = std.fmt.parseInt(u32, context.told(), 10) catch return,
            // The next line says how far it is.
            .lost => {},
            .closed => {
                page.data.job.finish();
                _ = context.timers().cancel(page.state.timer);
                page.state.is_working = false;
            },
        }
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const state = &page.state;
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 12, .align_items = .start } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .hovered_fill = theme.hovered,
            .radius = theme.radius,
            .on_click = context.on(.start),
            .text = .{ .bytes = "Start", .style = theme.text },
        });
        const done: f32 = @floatFromInt(state.percent);
        try (gpuzi.ProgressBar{ .done = done / 100, .name = "The work" }).add(builder);
        var room: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&room, "{d} %, {d} s, {s}", .{
            state.percent, state.seconds, if (state.is_working) "working" else "resting",
        }) catch unreachable;
        try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    // One channel, with lines of 32 bytes at most.
    .sources = .{ .channels = &.{32} },
};

fn show_page(ui: *gpuzi.Ui, job: *Job) !gpuzi.Entity(Page) {
    const page = try ui.store.create(Page, .{
        .data = .{ .channels = &ui.sources.channels, .job = job },
    });
    ui.listen(channel, page, .hear);
    ui.show(page);
    return page;
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    var job: Job = .{};
    defer job.finish();
    _ = try show_page(&ui, &job);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Work", .app_id = "org.example.work" });
    defer app.deinit();
    try app.run(ui.view());
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "work: the page shows what the thread says, which here is a script" {
    const gpa = std.testing.allocator;
    var scripted = options;
    // Nothing is opened: the test says what arrives.
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    var job: Job = .{};
    _ = try show_page(&ui, &job);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("Start");
    try expect(person.sees("0 %, 0 s, working"));
    try person.waits(1_500);
    try person.hears(.{ .message = .{ .channel = channel, .what = .line, .bytes = "40" } });
    try expect(person.sees("40 %, 1 s, working"));
    try person.hears(.{ .message = .{ .channel = channel, .what = .closed } });
    try person.waits(3_000);
    try expect(person.sees("40 %, 1 s, resting"));
}

test "work: the thread says each part, and closes" {
    var ends: [2]std.c.fd_t = undefined;
    const kind = std.c.SOCK.STREAM | std.c.SOCK.CLOEXEC;
    try std.testing.expectEqual(0, std.c.socketpair(std.c.AF.UNIX, kind, 0, &ends));
    defer _ = std.c.close(ends[0]);
    var job: Job = .{};
    try job.start(ends[1]);
    defer job.finish();
    var room: [1_024]u8 = undefined;
    var size: usize = 0;
    while (true) {
        const read = std.c.recv(ends[0], room[size..].ptr, room.len - size, 0);
        if (read <= 0) break;
        size += @intCast(read);
    }
    try expect(std.mem.startsWith(u8, room[0..size], "1\n2\n"));
    try expect(std.mem.endsWith(u8, room[0..size], "\n100\n"));
}
