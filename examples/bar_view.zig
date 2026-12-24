//! What the bar shows, and its conversation with Hyprland: one channel brings what happens, and
//! the other one asks, a question at a time.

const std = @import("std");
const gpuzi = @import("gpuzi");
const hyprland = @import("hyprland.zig");

pub const height = 32;
/// The channels, and the longest thing that each one may say.
pub const events: gpuzi.ChannelIndex = .of(0);
pub const answers: gpuzi.ChannelIndex = .of(1);
pub const channel_sizes = [_]u32{ 16 << 10, 64 << 10 };
/// Reading an answer needs a copy of it and the list that comes out.
pub const scratch_size = 4 * channel_sizes[answers.index()];

/// After this, whoever has not answered will not do it, and whoever was not there may be back.
const patience_ns = 2 * std.time.ns_per_s;

pub const base: gpuzi.Color = .{ .red = 0x1e, .green = 0x1e, .blue = 0x2e };
pub const surface: gpuzi.Color = .{ .red = 0x31, .green = 0x32, .blue = 0x44 };
pub const paper: gpuzi.Color = .{ .red = 0xcd, .green = 0xd6, .blue = 0xf4 };
pub const accent: gpuzi.Color = .{ .red = 0x89, .green = 0xb4, .blue = 0xfa };

pub const Bar = struct {
    const Builder = gpuzi.Builder;
    const Context = gpuzi.Context(Bar);
    const Asked = enum { nothing, workspaces, title, focus, forgotten };

    state: struct {
        workspaces: hyprland.Workspaces = .{},
        title: hyprland.Title = .{},
        /// Null until the clock has told it.
        seconds: ?u64 = null,
        /// What may have changed since it was asked for the last time.
        wants_workspaces: bool = true,
        wants_title: bool = true,
        /// Where the user wants to go. It goes before any question.
        focus_wanted: ?u64 = null,
        asked: Asked = .nothing,
        is_answered: bool = false,
        answer_timer: gpuzi.Timer = .none,
        starts_later: bool = false,
    } = .{},
    data: Data,

    /// All of it belongs to whoever made the bar.
    pub const Data = struct {
        channels: *gpuzi.Channels,
        events_path: []const u8,
        answers_path: []const u8,
        scratch: []u8,
    };

    pub fn deinit(_: *Bar) void {}

    /// Also after Hyprland was gone, so it trusts nothing that it knew.
    pub fn start(bar: *Bar, context: *Context) void {
        bar.state.starts_later = false;
        const channels = bar.data.channels;
        if (!channels.is_open(events)) channels.open(events, bar.data.events_path, .lines);
        bar.state.wants_workspaces = true;
        bar.state.wants_title = true;
        bar.ask(context);
    }

    fn start_later(bar: *Bar, context: *Context) void {
        if (bar.state.starts_later) return;
        bar.state.starts_later = true;
        // It has two timers, and there is room for many more.
        _ = context.timers().after(context.on(.start), patience_ns) catch unreachable;
    }

    pub fn hear_event(bar: *Bar, context: *Context, what: gpuzi.ChannelNews) void {
        switch (what) {
            .line => switch (hyprland.Event.parse(context.told()) orelse return) {
                .workspaces => bar.state.wants_workspaces = true,
                .title => |title| {
                    // An answer that is on its way may be older than this.
                    if (bar.state.asked == .title) bar.state.asked = .forgotten;
                    bar.state.wants_title = false;
                    return bar.show_title(context, title);
                },
            },
            .lost => {
                bar.state.wants_workspaces = true;
                bar.state.wants_title = true;
            },
            .closed => return bar.start_later(context),
        }
        bar.ask(context);
    }

    fn ask(bar: *Bar, context: *Context) void {
        const state = &bar.state;
        const channels = bar.data.channels;
        if (channels.is_open(answers)) return;
        var buffer: [hyprland.focus_size_max]u8 = undefined;
        const question = question: {
            if (bar.take_focus(&buffer)) |focus| {
                state.asked = .focus;
                break :question focus;
            }
            if (state.wants_workspaces) {
                state.wants_workspaces = false;
                state.asked = .workspaces;
                break :question hyprland.ask_workspaces;
            }
            if (!state.wants_title) return;
            state.wants_title = false;
            state.asked = .title;
            break :question hyprland.ask_title;
        };
        state.is_answered = false;
        channels.open(answers, bar.data.answers_path, .whole);
        channels.send(answers, question);
        state.answer_timer = context.timers().after(context.on(.give_up), patience_ns) catch
            unreachable;
    }

    fn take_focus(bar: *Bar, buffer: *[hyprland.focus_size_max]u8) ?[]const u8 {
        const key = bar.state.focus_wanted orelse return null;
        bar.state.focus_wanted = null;
        // It may be gone since the click.
        const workspace = bar.state.workspaces.find(key) orelse return null;
        return hyprland.write_focus(workspace, buffer);
    }

    /// Nobody answers. The end of the channel goes on from here.
    pub fn give_up(bar: *Bar, _: *Context) void {
        bar.data.channels.close(answers);
    }

    pub fn hear_answer(bar: *Bar, context: *Context, what: gpuzi.ChannelNews) void {
        switch (what) {
            .line => bar.take_answer(context, context.told()),
            .lost => {},
            .closed => {
                _ = context.timers().cancel(bar.state.answer_timer);
                const asked = bar.state.asked;
                bar.state.asked = .nothing;
                const is_question = asked == .workspaces or asked == .title;
                // Asking at once would only fail again, as fast as it can.
                if (is_question and !bar.state.is_answered) return bar.start_later(context);
                bar.ask(context);
            },
        }
    }

    fn take_answer(bar: *Bar, context: *Context, answer: []const u8) void {
        switch (bar.state.asked) {
            .nothing, .focus, .forgotten => {},
            .workspaces => {
                const scratch = bar.data.scratch;
                bar.state.workspaces = hyprland.parse_workspaces(answer, scratch) orelse return;
                context.notify();
            },
            .title => {
                const title = hyprland.parse_title(answer, bar.data.scratch) orelse return;
                bar.show_title(context, title);
            },
        }
        bar.state.is_answered = true;
    }

    fn show_title(bar: *Bar, context: *Context, title: hyprland.Title) void {
        if (std.mem.eql(u8, bar.state.title.slice(), title.slice())) return;
        bar.state.title = title;
        context.notify();
    }

    pub fn tell_time(bar: *Bar, context: *Context, seconds: u64) void {
        bar.state.seconds = seconds;
        context.notify();
    }

    pub fn go(bar: *Bar, context: *Context, key: u64) void {
        bar.state.focus_wanted = key;
        bar.ask(context);
    }

    pub fn describe(bar: *const Bar, context: *const Context, builder: *Builder) !void {
        const state = &bar.state;
        try builder.open(.{ .style = .{
            .direction = .row,
            .align_items = .center,
            .padding = .{ .left = 8, .right = 8 },
            .gap = 16,
        } });
        // Both sides take the same, so the title stays in the middle.
        const side: gpuzi.Style = .{
            .direction = .row,
            .grow = 1,
            .basis = .{ .points = 0 },
            .gap = 6,
        };
        try builder.open(.{ .style = side });
        for (state.workspaces.list[0..state.workspaces.count]) |*workspace| {
            const is_active = state.workspaces.active == workspace.key;
            var label = capsule(workspace.name.slice(), if (is_active) base else paper);
            label.key = workspace.key;
            label.fill = if (is_active) accent else surface;
            label.on_click = context.on_with(.go, workspace.key);
            try builder.leaf(label);
        }
        builder.close();
        try builder.open(.{
            .style = .{ .max_width = .{ .percent = 50 }, .min_width = .{ .points = 0 } },
            .clips = true,
        });
        try builder.leaf(write(state.title.slice(), paper));
        builder.close();
        var end = side;
        end.justify_content = .end;
        try builder.open(.{ .style = end });
        if (state.seconds) |seconds| {
            var buffer: [32]u8 = undefined;
            var label = capsule(write_time(seconds, &buffer), paper);
            label.fill = surface;
            try builder.leaf(label);
        }
        builder.close();
        builder.close();
    }

    fn capsule(text: []const u8, color: gpuzi.Color) gpuzi.Element {
        var element = write(text, color);
        element.style.padding = .{ .left = 10, .top = 3, .right = 10, .bottom = 3 };
        element.style.min_width = .{ .points = 28 };
        element.radius = 12;
        return element;
    }

    fn write(text: []const u8, color: gpuzi.Color) gpuzi.Element {
        return .{ .text = .{ .bytes = text, .style = .{
            .size = 13,
            .color = color,
            .alignment = .center,
            .wraps = false,
        } } };
    }
};

/// A bar needs little, whatever the others say.
pub const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Bar, 1)},
    .limits = .{
        .nodes = 64,
        .descriptions = 64,
        .text_size = 4_096,
        .texts = 32,
        .glyphs = 4_096,
        .blocks = 64,
        .primitives = primitives_max,
        .hit_areas = 64,
    },
    .sources = .{ .time_of_day = true, .channels = &channel_sizes },
};
pub const primitives_max = 2_048;

/// The same for the screen and for the check.
pub fn prepare(ui: *gpuzi.Ui, data: Bar.Data) !gpuzi.Entity(Bar) {
    const bar = try ui.create(Bar, .{ .data = data });
    ui.show(bar);
    ui.listen(events, bar.on(.hear_event));
    ui.listen(answers, bar.on(.hear_answer));
    ui.hear_time(bar.on(.tell_time));
    _ = ui.inner.store.dispatch(bar.on(.start));
    return bar;
}

/// As in "Sat 19 Dec  14:05".
pub fn write_time(seconds: u64, buffer: *[32]u8) []const u8 {
    // The last second of the year 9999. Whoever says more is not a clock.
    const bounded = @min(seconds, 253_402_300_799);
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = bounded };
    const day = epoch.getEpochDay();
    const month_day = day.calculateYearDay().calculateMonthDay();
    const day_seconds = epoch.getDaySeconds();
    // 1970 started on a Thursday.
    const week = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" };
    const months = [_][]const u8{
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    };
    return std.fmt.bufPrint(buffer, "{s} {d} {s}  {d:0>2}:{d:0>2}", .{
        week[day.day % 7],
        month_day.day_index + 1,
        months[month_day.month.numeric() - 1],
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
    }) catch unreachable;
}

test "bar: the time is written as people read it" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("Thu 1 Jan  00:00", write_time(0, &buffer));
    try std.testing.expectEqualStrings("Tue 29 Feb  23:59", write_time(951_868_799, &buffer));
    try std.testing.expectEqualStrings("Sat 19 Dec  14:05", write_time(1_797_689_100, &buffer));
    const most = std.math.maxInt(u64);
    try std.testing.expectEqualStrings("Fri 31 Dec  23:59", write_time(most, &buffer));
}

test {
    _ = hyprland;
}
