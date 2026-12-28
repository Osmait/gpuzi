//! A whole app with timers, channels and the time of day, against a model of what it has to hear.
//! The bytes of the other programs go through the real buffers, queue, loop and store. Only the
//! sockets and the clock are made up.
//!
//! The model keeps the timers as a plain list, and for each channel what its bytes mean. It finds
//! both on its own, and shares no code with what it checks.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");

/// Written here again on purpose.
const timers_max = 64;
const channels_count = 2;
const entities_max = 4;

/// What a timer does besides being written down. It travels in the argument of its handler.
const Deed = enum(u8) {
    nothing,
    /// Starts another one, which does nothing.
    starts,
    starts_at_once,
    /// Destroys its own entity.
    leaves,
    /// Cancels the one that was started last.
    cancels,
};

/// One thing that the app heard, and what time it was.
const Heard = struct {
    time_ns: u64,
    what: union(enum) {
        /// `started` is the name of the one that it started.
        timer: struct { entity: u32, deed: Deed, tag: u32, started: core.Timer },
        line: struct { channel: u8, size: u32, byte: u8 },
        lost: u8,
        closed: u8,
        time_of_day: u64,
    },
};

const Journal = struct {
    heard: std.ArrayList(Heard) = .empty,
    arena: std.mem.Allocator,
    /// What time the loop says it is. The app could be told another one.
    now_ns: *const u64,
    /// The newest timer, for who cancels it.
    timer_last: core.Timer = .none,

    fn add(journal: *Journal, heard: Heard) void {
        journal.heard.append(journal.arena, heard) catch @panic("OOM");
    }
};

const deed_delay_ns = 7;

const Person = struct {
    const Context = core.Context(Person);

    state: struct { number: u32 },
    data: struct { journal: *Journal },

    pub fn deinit(_: *Person) void {}

    pub fn tick(person: *Person, context: *Context, number: u64) void {
        const journal = person.data.journal;
        const timers = context.timers();
        const deed: Deed = @fromBackingInt(@as(u8, @truncate(number)));
        var started: core.Timer = .none;
        const next = context.on_with(.tick, @backingInt(Deed.nothing));
        switch (deed) {
            .nothing => {},
            // When it is full the model knows it too.
            .starts => started = timers.after(next, deed_delay_ns) catch .none,
            .starts_at_once => started = timers.after(next, 0) catch .none,
            .leaves => _ = context.destroy(context.entity),
            .cancels => _ = timers.cancel(journal.timer_last),
        }
        if (started != .none) journal.timer_last = started;
        journal.add(.{ .time_ns = journal.now_ns.*, .what = .{ .timer = .{
            .entity = person.state.number,
            .deed = deed,
            .tag = @intCast(number >> 8),
            .started = started,
        } } });
    }
};

/// Hears the channels and the clock. It is never destroyed.
const Ear = struct {
    const Context = core.Context(Ear);

    state: struct {} = .{},
    data: struct { journal: *Journal },

    pub fn deinit(_: *Ear) void {}

    pub fn hear_first(ear: *Ear, context: *Context, what: platform.ChannelNews) void {
        ear.hear(context, .of(0), what);
    }

    pub fn hear_second(ear: *Ear, context: *Context, what: platform.ChannelNews) void {
        ear.hear(context, .of(1), what);
    }

    fn hear(
        ear: *Ear,
        context: *Context,
        which: platform.ChannelIndex,
        what: platform.ChannelNews,
    ) void {
        const channel = which.index();
        const bytes = context.told();
        const journal = ear.data.journal;
        journal.add(.{ .time_ns = journal.now_ns.*, .what = switch (what) {
            .line => .{ .line = .{
                .channel = channel,
                .size = @intCast(bytes.len),
                .byte = same_byte(bytes),
            } },
            .lost => .{ .lost = channel },
            .closed => .{ .closed = channel },
        } });
    }

    pub fn tell_time(ear: *Ear, _: *Context, seconds: u64) void {
        ear.data.journal.add(.{
            .time_ns = ear.data.journal.now_ns.*,
            .what = .{ .time_of_day = seconds },
        });
    }

    pub fn describe(_: *const Ear, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

/// Every line of the model is one byte repeated. Zero for an empty one, and for one that is mixed.
fn same_byte(bytes: []const u8) u8 {
    if (bytes.len == 0) return 0;
    for (bytes) |byte| if (byte != bytes[0]) return 0;
    return bytes[0];
}

/// What another program has written and nobody has read yet.
const Pipe = struct {
    bytes: std.ArrayList(u8) = .empty,
    read_size: u32 = 0,
    has_ended: bool = false,
};

const SimulatedWindow = struct {
    queue: *platform.EventQueue,
    pipes: [channels_count]Pipe = @splat(.{}),
    now_ns: u64 = 0,
    /// The most that one read brings.
    piece: u32 = 1,
    frame_pending: bool = false,
    /// A real window would have stayed asleep here.
    slept: bool = false,

    pub fn wait(window: *SimulatedWindow, patience: platform.Patience) !void {
        const queue = window.queue;
        const channels = &patience.sources.?.channels;
        const is_behind = patience.sources.?.is_behind();
        var has_read = false;
        for (&window.pipes, 0..) |*pipe, index| {
            // With a script there are no sockets, so this does what reading from one would do.
            const buffer = &channels.links[index].buffer;
            const room = buffer.room(queue.lines_waiting[index]);
            if (room.len == 0) continue;
            const rest = pipe.bytes.items[pipe.read_size..];
            const size = @min(room.len, rest.len, window.piece);
            if (size == 0 and !pipe.has_ended) continue;
            has_read = true;
            @memcpy(room[0..size], rest[0..size]);
            if (size > 0) buffer.fill(size) else buffer.end(.finished);
            pipe.read_size += @intCast(size);
        }
        channels.tell(window.now_ns, queue);
        const is_late = if (patience.deadline_ns) |at| at <= window.now_ns else false;
        if (is_late) queue.push(window.now_ns, .time_passed);
        if (window.frame_pending) queue.push(window.now_ns, .frame_taken);
        const had_reason = has_read or is_behind or is_late or window.frame_pending;
        window.slept = !had_reason and patience.timeout_ms == null;
        window.frame_pending = false;
    }

    /// It is always seen.
    pub fn takes_frames(_: *const SimulatedWindow, _: stdx.WindowIndex) bool {
        return true;
    }

    pub fn prepare_commit(window: *SimulatedWindow, _: stdx.WindowIndex, _: platform.Size) !void {
        window.frame_pending = true;
    }

    pub fn commit(_: *SimulatedWindow, _: stdx.WindowIndex) void {}

    pub fn tell_writing(_: *SimulatedWindow, _: ?platform.Writing) void {}

    pub fn tell_pointer(_: *SimulatedWindow, _: stdx.PointerShape) void {}
};

/// The parts point to each other, so they stay in one place.
const App = struct {
    journal: Journal,
    ui: runtime.InnerUi,
    queue: platform.EventQueue,
    window: SimulatedWindow,
    target: gpu.Recorder,
    content: gpu.ShownScene,
    loop: runtime.Loop(SimulatedWindow, gpu.Recorder),
    people: [entities_max]?core.Entity(Person),
};

const geometry: platform.Geometry = .{
    .size = .{ .width = 4, .height = 4 },
    .scale_120 = 120,
};

const ModelTimer = struct {
    due_ns: u64,
    period_ns: u64,
    /// When it was started. At that same time it does not run yet.
    started_ns: u64,
    entity: u32,
    /// Of the entity that had this place when it started.
    life: u32,
    deed: Deed,
    tag: u32,
    name: core.Timer,
};

const ModelChannel = struct {
    is_open: bool = false,
    framing: platform.Framing = .lines,
    buffer_size: u32,
    /// The bytes since the last line, all of them equal or `is_mixed`.
    partial_size: u32 = 0,
    partial_byte: u8 = 0,
    written_size: u32 = 0,
    expected: std.ArrayList(Expected) = .empty,

    /// `offset` is how much had to be read to know it.
    const Expected = struct {
        offset: u32,
        what: union(enum) { line: struct { size: u32, byte: u8 }, lost, closed },
    };
};

pub const OutsideSystem = struct {
    pub const name = "outside";
    pub const checks = [_][]const u8{
        "timers_in_order",
        "late_timers_run_once",
        "lines_arrive_whole",
        "ends_close_the_line",
    };
    /// Each one goes through an app with its own loop.
    pub const events_divisor = 2;

    pub const Event = union(enum) {
        start: struct { entity: u32, delay_ns: u32, period_ns: u32, deed: Deed },
        start_many: u32,
        /// The timer in this place of the model.
        cancel: u32,
        destroy: u32,
        create: u32,
        pass: u32,
        write: struct { channel: u8, byte: u8, size: u32, ends_line: bool },
        hang_up: u8,
        open: struct { channel: u8, framing: platform.Framing },
        close: u8,
        time_of_day: u32,
        /// Keys that go down, to leave no room.
        keys: u32,
        turn: u32,
        settle,
    };
    pub const Options = struct {
        events_max: u32,
        events_per_turn: u32,
        buffer_sizes: [channels_count]u32,
    };
    pub const Situation = enum {
        timer_ran,
        timer_was_late,
        timers_at_the_same_time,
        timer_of_the_gone,
        timer_cancelled,
        timers_full,
        timer_started_by_a_timer,
        timer_cancelled_by_a_timer,
        left_in_its_own_timer,
        line_exactly_fits,
        line_too_long,
        half_line_dropped,
        whole_answer,
        closed_by_the_app,
        closed_with_lines_unread,
        opened_again,
        end_after_a_loss,
        queue_was_full,
        time_replaced,
    };

    app: *App,
    options: Options,
    timers: std.ArrayList(ModelTimer) = .empty,
    channels: [channels_count]ModelChannel,
    lives: [entities_max]u32 = @splat(0),
    is_alive: [entities_max]bool = @splat(true),
    dropped_count: u64 = 0,
    tag_last: u32 = 0,
    /// The newest one, as the app remembers it.
    timer_last: core.Timer = .none,
    time_expected: ?u64 = null,
    heard_hash: u64 = 0,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        var options: Options = .{
            .events_max = prng.between(platform.EventQueue.events_min + channels_count + 1, 40),
            .events_per_turn = prng.between(1, 12),
            .buffer_sizes = undefined,
        };
        for (&options.buffer_sizes) |*size| size.* = prng.between(16, 40);
        return options;
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !OutsideSystem {
        const app = try arena.create(App);
        app.* = .{
            .journal = .{ .arena = arena, .now_ns = &app.loop.now_ns },
            .ui = try .init(arena, .{
                .entities = &.{ .of(Person, entities_max), .of(Ear, 1) },
                .limits = small,
                .fonts = null,
                .sources = .{
                    .time_of_day = true,
                    .channels = &options.buffer_sizes,
                    .is_scripted = true,
                },
            }),
            .queue = try .init(arena, options.events_max),
            .window = .{ .queue = &app.queue },
            .target = try .init(arena, .{ .width = 4, .height = 4 }, 1, .smallest),
            .content = try .init(arena, 1),
            .loop = .init(.{
                .window = &app.window,
                .queue = &app.queue,
                .target = &app.target,
                .content = &app.content,
                .background = .transparent,
                .geometry = geometry,
                .events_per_turn = options.events_per_turn,
                .pace = .{},
            }),
            .people = undefined,
        };
        for (&app.people, 0..) |*person, number| person.* = try create_person(app, number);
        const ear = try app.ui.store.create(Ear, .{ .data = .{ .journal = &app.journal } });
        app.ui.show(ear);
        app.ui.listen(.of(0), ear.on(.hear_first));
        app.ui.listen(.of(1), ear.on(.hear_second));
        app.ui.hear_time(ear.on(.tell_time));
        app.queue.want(app.ui.sources.wanted());
        app.queue.push(0, .{ .geometry = geometry });
        app.queue.push(0, .{ .input = .focus_gained });
        var system: OutsideSystem = .{
            .app = app,
            .options = options,
            .channels = undefined,
            .situations = situations,
        };
        for (&system.channels, options.buffer_sizes) |*channel, size| {
            channel.* = .{ .buffer_size = size };
        }
        // From here on the app knows what time it is.
        try system.turn(1);
        return system;
    }

    const small: core.FrameLimits = .{
        .nodes = 2,
        .descriptions = 2,
        .text_size = 0,
        .texts = 1,
        .glyphs = 16,
        .blocks = 2,
        .primitives = 1,
        .hit_areas = 1,
    };

    fn create_person(app: *App, number: usize) !core.Entity(Person) {
        return app.ui.store.create(Person, .{
            .state = .{ .number = @intCast(number) },
            .data = .{ .journal = &app.journal },
        });
    }

    pub fn random_event(system: *const OutsideSystem, prng: *stdx.Prng) Event {
        const channel: u8 = @intCast(prng.below(channels_count));
        return switch (prng.below(100)) {
            0...15 => .{ .start = .{
                .entity = prng.below(entities_max),
                .delay_ns = prng.below(30),
                .period_ns = if (prng.chance(40)) prng.between(1, 30) else 0,
                .deed = random_deed(prng),
            } },
            16 => .{ .start_many = prng.between(1, timers_max + 2) },
            17...21 => .{ .cancel = prng.below(@intCast(system.timers.items.len + 1)) },
            22 => .{ .destroy = prng.below(entities_max) },
            23...24 => .{ .create = prng.below(entities_max) },
            25...34 => .{ .pass = if (prng.chance(90)) prng.below(20) else prng.below(1_000) },
            35...54 => .{ .write = .{
                .channel = channel,
                .byte = @intCast(prng.between('a', 'z')),
                .size = random_size(system.channels[channel].buffer_size, prng),
                .ends_line = prng.chance(70),
            } },
            55...56 => .{ .hang_up = channel },
            57...61 => .{ .open = .{
                .channel = channel,
                .framing = if (prng.chance(70)) .lines else .whole,
            } },
            62 => .{ .close = channel },
            63...65 => .{ .time_of_day = prng.below(100) },
            66...68 => .{ .keys = prng.between(1, 40) },
            69...96 => .{ .turn = prng.between(1, 50) },
            else => .settle,
        };
    }

    fn random_deed(prng: *stdx.Prng) Deed {
        if (prng.chance(60)) return .nothing;
        const deeds = std.enums.values(Deed);
        return deeds[prng.below(deeds.len)];
    }

    fn random_size(buffer_size: u32, prng: *stdx.Prng) u32 {
        return switch (prng.below(10)) {
            0 => 0,
            1...3 => buffer_size + prng.below(4) - 2,
            4 => prng.below(4 * buffer_size),
            else => prng.below(8),
        };
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .start_many => |count| if (count == 0) null else .{ .start_many = count - 1 },
            .keys => |count| if (count == 0) null else .{ .keys = count - 1 },
            .write => |write| if (write.size == 0) null else .{ .write = .{
                .channel = write.channel,
                .byte = write.byte,
                .size = write.size - 1,
                .ends_line = write.ends_line,
            } },
            else => null,
        };
    }

    pub fn apply(system: *OutsideSystem, arena: std.mem.Allocator, event: Event) !u64 {
        const app = system.app;
        switch (event) {
            .start => |start| try system.start_timer(arena, start.entity, .{
                .delay_ns = start.delay_ns,
                .period_ns = start.period_ns,
                .deed = start.deed,
            }),
            .start_many => |count| for (0..count) |_| {
                const simple: Start = .{ .delay_ns = 1, .period_ns = 0, .deed = .nothing };
                try system.start_timer(arena, 0, simple);
            },
            .cancel => |index| try system.cancel_timer(index),
            .destroy => |number| if (app.people[number]) |person| {
                if (app.ui.store.destroy(person) != system.is_alive[number]) {
                    return error.DestroyAnsweredWrong;
                }
                system.is_alive[number] = false;
                app.people[number] = null;
            },
            .create => |number| if (!system.is_alive[number]) {
                app.people[number] = try create_person(app, number);
                system.is_alive[number] = true;
                system.lives[number] += 1;
            },
            .pass => |duration_ns| app.window.now_ns += duration_ns,
            .write => |write| try system.write_bytes(arena, write.channel, write.byte, .{
                .size = write.size,
                .ends_line = write.ends_line,
            }),
            .hang_up => |channel| try system.hang_up(arena, channel),
            .open => |open| system.open_channel(open.channel, open.framing),
            .close => |channel| try system.close_channel(arena, channel),
            .time_of_day => |seconds| {
                if (system.time_expected != null) system.note(.time_replaced);
                system.time_expected = seconds;
                app.queue.push(app.window.now_ns, .{ .time_of_day = seconds });
            },
            .keys => |count| for (1..count + 1) |code| {
                const key: platform.Key = @fromBackingInt(@as(u32, @intCast(code)));
                const input: platform.Input = .{ .key_pressed = .{ .key = key } };
                app.queue.push(app.window.now_ns, .{ .input = input });
                // Each kind of event that keeps a place has one, so the keys fill only the rest.
                const kept = platform.EventQueue.events_min;
                if (app.queue.count + kept > app.queue.entries.len) system.note(.queue_was_full);
            },
            .turn => |piece| try system.turn(piece),
            .settle => try system.settle(),
        }
        return system.heard_hash;
    }

    fn note(system: *OutsideSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    const Start = struct { delay_ns: u64, period_ns: u64, deed: Deed };

    fn start_timer(
        system: *OutsideSystem,
        arena: std.mem.Allocator,
        number: u32,
        wanted: Start,
    ) !void {
        const person = system.app.people[number] orelse return;
        const timers = &system.app.ui.store.timers;
        system.tag_last += 1;
        const argument = @as(u64, system.tag_last) << 8 | @backingInt(wanted.deed);
        const handler = person.on_with(.tick, argument);
        const result = if (wanted.period_ns == 0)
            timers.after(handler, wanted.delay_ns)
        else
            timers.every(handler, wanted.period_ns);
        const is_full = system.timers.items.len == timers_max;
        if (is_full) system.note(.timers_full);
        const timer = result catch return if (is_full) {} else error.RefusedWithRoom;
        if (is_full) return error.AcceptedWithoutRoom;
        system.app.journal.timer_last = timer;
        try system.add_timer(arena, number, wanted, .{
            .tag = system.tag_last,
            .name = timer,
            .now_ns = system.app.loop.now_ns,
        });
    }

    /// Counts from the last event that the app heard.
    fn add_timer(
        system: *OutsideSystem,
        arena: std.mem.Allocator,
        number: u32,
        wanted: Start,
        label: struct { tag: u32, name: core.Timer, now_ns: u64 },
    ) !void {
        const now_ns = label.now_ns;
        const wait_ns = if (wanted.period_ns > 0) wanted.period_ns else wanted.delay_ns;
        try system.timers.append(arena, .{
            .due_ns = now_ns + wait_ns,
            .period_ns = wanted.period_ns,
            .started_ns = now_ns,
            .entity = number,
            .life = system.lives[number],
            .deed = wanted.deed,
            .tag = label.tag,
            .name = label.name,
        });
        system.timer_last = label.name;
    }

    fn cancel_timer(system: *OutsideSystem, index: u32) !void {
        const timers = &system.app.ui.store.timers;
        if (index >= system.timers.items.len) {
            if (timers.cancel(.none)) return error.CancelledNothing;
            return;
        }
        const name_wanted = system.timers.items[index].name;
        if (!timers.cancel(name_wanted)) return error.NotCancelled;
        if (timers.cancel(name_wanted)) return error.CancelledTwice;
        _ = system.timers.orderedRemove(index);
        system.note(.timer_cancelled);
    }

    fn write_bytes(
        system: *OutsideSystem,
        arena: std.mem.Allocator,
        number: u8,
        byte: u8,
        text: struct { size: u32, ends_line: bool },
    ) !void {
        const channel = &system.channels[number];
        const pipe = &system.app.window.pipes[number];
        if (!channel.is_open or pipe.has_ended) return;
        // One more byte of the same line would mix two letters.
        const real = if (channel.partial_size > 0) channel.partial_byte else byte;
        try pipe.bytes.appendNTimes(arena, real, text.size);
        for (0..text.size) |_| {
            channel.written_size += 1;
            channel.partial_byte = real;
            channel.partial_size += 1;
            // The end of the line has to fit too.
            if (channel.partial_size != channel.buffer_size) continue;
            try channel.expected.append(arena, .{ .offset = channel.written_size, .what = .lost });
            system.note(.line_too_long);
        }
        if (!text.ends_line or channel.framing == .whole) return;
        try pipe.bytes.append(arena, '\n');
        channel.written_size += 1;
        if (channel.partial_size + 1 == channel.buffer_size) system.note(.line_exactly_fits);
        if (channel.partial_size < channel.buffer_size) try channel.expected.append(arena, .{
            .offset = channel.written_size,
            .what = .{ .line = .{
                .size = channel.partial_size,
                .byte = if (channel.partial_size > 0) real else 0,
            } },
        });
        channel.partial_size = 0;
    }

    fn hang_up(system: *OutsideSystem, arena: std.mem.Allocator, number: u8) !void {
        const channel = &system.channels[number];
        const pipe = &system.app.window.pipes[number];
        if (!channel.is_open or pipe.has_ended) return;
        pipe.has_ended = true;
        const read_size = channel.written_size;
        // What is left without an end is an answer or half a line.
        const left = channel.partial_size;
        const fits = left > 0 and left < channel.buffer_size;
        if (fits and channel.framing == .lines) system.note(.half_line_dropped);
        if (fits and channel.framing == .whole) {
            system.note(.whole_answer);
            try channel.expected.append(arena, .{
                .offset = read_size,
                .what = .{ .line = .{ .size = left, .byte = channel.partial_byte } },
            });
        }
        try channel.expected.append(arena, .{ .offset = read_size, .what = .closed });
    }

    fn open_channel(system: *OutsideSystem, number: u8, framing: platform.Framing) void {
        const channel = &system.channels[number];
        if (system.app.ui.sources.channels.is_open(.of(number))) return;
        system.app.ui.sources.channels.open(.of(number), "", framing);
        system.app.window.pipes[number] = .{};
        if (channel.written_size > 0) system.note(.opened_again);
        stdx.assert(channel.expected.items.len == 0);
        channel.* = .{
            .buffer_size = channel.buffer_size,
            .is_open = true,
            .framing = framing,
            .expected = channel.expected,
        };
    }

    /// The app closes it: what nobody has read yet will never come.
    fn close_channel(system: *OutsideSystem, arena: std.mem.Allocator, number: u8) !void {
        const channel = &system.channels[number];
        const pipe = &system.app.window.pipes[number];
        const real = &system.app.ui.sources.channels;
        const has_ended = real.links[number].buffer.stage != .open;
        real.close(.of(number));
        if (!channel.is_open or has_ended) return;
        system.note(.closed_by_the_app);
        while (channel.expected.getLastOrNull()) |last| {
            // Its end, and the answer that the end makes, are worked out again below.
            const is_known = last.offset <= pipe.read_size and last.what != .closed;
            if (is_known and (channel.framing == .lines or last.what == .lost)) break;
            if (last.what == .line) system.note(.closed_with_lines_unread);
            _ = channel.expected.pop();
        }
        pipe.has_ended = true;
        // Half of a line or of an answer is dropped with the rest.
        try channel.expected.append(arena, .{ .offset = pipe.read_size, .what = .closed });
    }

    fn turn(system: *OutsideSystem, piece: u32) !void {
        const app = system.app;
        app.window.piece = piece;
        app.journal.heard.clearRetainingCapacity();
        try app.loop.step(app.ui.view());
        for (app.journal.heard.items) |heard| {
            try system.hear(app.journal.arena, heard);
            var hasher: std.hash.Wyhash = .init(system.heard_hash);
            std.hash.autoHash(&hasher, heard);
            system.heard_hash = hasher.final();
        }
        try system.check_timers(app.loop.now_ns);
        system.drop_the_unseen(app.loop.now_ns);
        if (app.ui.store.timers.count != system.timers.items.len) return error.TimerCountDiffers;
        if (app.ui.store.dropped_destroyed_count != system.dropped_count) {
            return error.DroppedCountDiffers;
        }
    }

    /// Until a real window would go to sleep. By then the app has heard everything.
    fn settle(system: *OutsideSystem) !void {
        // Each key that is held keeps a place, and here they would leave none.
        for ([_]platform.Input{ .focus_lost, .focus_gained }) |input| {
            system.app.queue.push(system.app.window.now_ns, .{ .input = input });
        }
        for (0..10_000) |_| {
            try system.turn(std.math.maxInt(u32));
            if (system.app.window.slept and system.app.queue.count == 0) break;
        } else return error.NeverSettles;
        for (&system.channels) |*channel| {
            if (channel.expected.items.len > 0) return error.NeverHeard;
        }
        if (system.time_expected != null) return error.TimeNotTold;
        for (system.timers.items) |timer| {
            if (timer.due_ns <= system.app.window.now_ns) return error.TimerForgotten;
        }
    }

    fn hear(system: *OutsideSystem, arena: std.mem.Allocator, heard: Heard) !void {
        switch (heard.what) {
            .timer => |timer| {
                // The app went over all those before it.
                system.drop_the_gone(heard.time_ns, .any);
                // One that was started at this same time may run now, with the next event of it.
                const index = system.first_due(heard.time_ns, .any) orelse
                    return error.RanTooEarly;
                const expected = system.timers.items[index];
                if (expected.tag != timer.tag) return error.RanWrongTimer;
                if (expected.entity != timer.entity) return error.RanWrongTimer;
                if (expected.deed != timer.deed) return error.RanWrongTimer;
                try system.run_timer(index, heard.time_ns);
                return system.do_deed(arena, expected, timer.started, heard.time_ns);
            },
            .line => |line| {
                const what = try system.next_of(line.channel);
                if (what != .line) return error.LineDiffers;
                if (what.line.size != line.size) return error.LineDiffers;
                if (what.line.byte != line.byte) return error.LineDiffers;
            },
            .lost => |channel| if (try system.next_of(channel) != .lost) return error.LostNothing,
            .closed => |channel| {
                var what = try system.next_of(channel);
                // The end says more than the losses before it, and takes their place in the queue.
                // No line can be between them.
                while (what == .lost) {
                    system.note(.end_after_a_loss);
                    what = try system.next_of(channel);
                }
                if (what != .closed) return error.ClosedTooEarly;
                if (system.channels[channel].expected.items.len > 0) return error.ClosedTooEarly;
                system.channels[channel].is_open = false;
            },
            .time_of_day => |seconds| {
                if (system.time_expected != seconds) return error.ToldOldTime;
                system.time_expected = null;
            },
        }
        try system.check_timers(heard.time_ns);
    }

    fn next_of(system: *OutsideSystem, number: u8) !@FieldType(ModelChannel.Expected, "what") {
        const expected = &system.channels[number].expected;
        if (expected.items.len == 0) return error.ToldTooMuch;
        const first = expected.orderedRemove(0);
        if (first.offset > system.app.window.pipes[number].read_size) return error.ToldTooEarly;
        return first.what;
    }

    /// Nothing that was due before this time is left.
    fn check_timers(system: *OutsideSystem, time_ns: u64) !void {
        system.drop_the_gone(time_ns, .from_before);
        if (system.first_due(time_ns, .from_before) != null) return error.TimerRanLate;
    }

    const Started = enum { any, from_before };

    /// Goes over all of them, and not only over the first.
    fn first_due(
        system: *const OutsideSystem,
        time_ns: u64,
        started: Started,
    ) ?u32 {
        var best: ?u32 = null;
        for (system.timers.items, 0..) |timer, index| {
            if (timer.due_ns > time_ns) continue;
            // It may have run or not: the app cannot tell two events of the same time apart.
            if (started == .from_before and timer.started_ns == time_ns) continue;
            if (best) |other| if (system.timers.items[other].due_ns <= timer.due_ns) continue;
            best = @intCast(index);
        }
        return best;
    }

    /// Those of a destroyed entity never run, and each one counts once.
    fn drop_the_gone(system: *OutsideSystem, time_ns: u64, started: Started) void {
        while (system.first_due(time_ns, started)) |index| {
            const timer = system.timers.items[index];
            if (system.is_the_same(timer)) return;
            _ = system.timers.orderedRemove(index);
            system.dropped_count += 1;
            system.note(.timer_of_the_gone);
        }
    }

    /// A timer that was started at this same time, and whose entity left, says nothing when another
    /// event of that time drops it. Only the count of the app tells whether that has happened yet.
    fn drop_the_unseen(system: *OutsideSystem, time_ns: u64) void {
        const dropped_count = system.app.ui.store.dropped_destroyed_count;
        while (system.dropped_count < dropped_count) {
            const index = for (system.timers.items, 0..) |timer, index| {
                if (timer.due_ns == time_ns and !system.is_the_same(timer)) break index;
            } else return;
            _ = system.timers.orderedRemove(index);
            system.dropped_count += 1;
        }
    }

    fn is_the_same(system: *const OutsideSystem, timer: ModelTimer) bool {
        return system.is_alive[timer.entity] and system.lives[timer.entity] == timer.life;
    }

    fn run_timer(system: *OutsideSystem, index: u32, time_ns: u64) !void {
        const timer = system.timers.items[index];
        system.note(.timer_ran);
        for (system.timers.items, 0..) |other, position| {
            if (position == index or other.due_ns != timer.due_ns) continue;
            system.note(.timers_at_the_same_time);
        }
        if (timer.period_ns == 0) {
            _ = system.timers.orderedRemove(index);
        } else {
            // The next of its times that is still to come.
            const left_ns = timer.period_ns - (time_ns - timer.due_ns) % timer.period_ns;
            if (time_ns - timer.due_ns >= timer.period_ns) system.note(.timer_was_late);
            system.timers.items[index].due_ns = time_ns + left_ns;
        }
    }

    fn do_deed(
        system: *OutsideSystem,
        arena: std.mem.Allocator,
        timer: ModelTimer,
        started: core.Timer,
        now_ns: u64,
    ) !void {
        switch (timer.deed) {
            .nothing => {},
            .starts, .starts_at_once => {
                const is_full = system.timers.items.len == timers_max;
                if (is_full != (started == .none)) return error.RefusedWithRoom;
                if (is_full) return;
                system.note(.timer_started_by_a_timer);
                const delay_ns: u64 = if (timer.deed == .starts) deed_delay_ns else 0;
                try system.add_timer(
                    arena,
                    timer.entity,
                    .{ .delay_ns = delay_ns, .period_ns = 0, .deed = .nothing },
                    .{ .tag = 0, .name = started, .now_ns = now_ns },
                );
            },
            .leaves => {
                system.note(.left_in_its_own_timer);
                system.is_alive[timer.entity] = false;
                system.app.people[timer.entity] = null;
            },
            .cancels => for (system.timers.items, 0..) |other, index| {
                if (other.name != system.timer_last) continue;
                _ = system.timers.orderedRemove(index);
                return system.note(.timer_cancelled_by_a_timer);
            },
        }
    }
};
