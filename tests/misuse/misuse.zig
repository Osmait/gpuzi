//! No value that an app says may close it (ADR 0144). It describes elements, texts, drawings,
//! grids, lists and controls with numbers that make no sense, and each one is either shown or
//! refused. After that it says something right, and it has to look as if nothing had happened.
//!
//! What is left out are the uses that the guide says are a mistake of the code and not of a value,
//! such as what scrolls without a `key`: those stop the program with what is wrong.
//!
//! misuse [--seed N] [--seeds M] [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const files = @import("test_fonts");
const Controls = @import("controls.zig").Controls;
const Generator = @import("absurd.zig").Generator;
const ask = calls.ask;
const calls = @import("calls.zig");

/// Every wrong value is told. Here they are thousands, and all are on purpose.
pub const std_options: std.Options = .{ .logFn = keep_quiet };

fn keep_quiet(
    comptime _: std.log.Level,
    comptime _: @EnumLiteral(),
    comptime _: []const u8,
    _: anytype,
) void {}

var trying: struct { seed: u64 = 0, step: u32 = 0 } = .{};

pub const panic = std.debug.FullPanic(on_panic);

fn on_panic(message: []const u8, address: ?usize) noreturn {
    @branchHint(.cold);
    std.debug.print("misuse: to do it again: --seed {d} --seeds 1 (at step {d})\n", .{
        trying.seed, trying.step,
    });
    std.debug.defaultPanic(message, address);
}

const steps_per_seed = 60;
const size: gpuzi.Size = .{ .width = 400, .height = 300 };
const dot =
    \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><path d="M0 0h8v8H0z"/></svg>
;

/// Says what its seed says, the same each time that it is asked.
const Wild = struct {
    const Context = gpuzi.Context(Wild);

    state: struct {
        /// Null for the view that is right.
        seed: ?u64 = null,
        image: gpuzi.Image,
        inner: ?gpuzi.Entity(Wild) = null,
        controls: ?Controls = null,
        heard: u32 = 0,
    },
    data: struct { arena: *std.heap.ArenaAllocator },

    pub fn deinit(wild: *Wild) void {
        wild.* = undefined;
    }

    /// Whatever happens to it, it asks for some things, and for something of a control.
    pub fn hear(wild: *Wild, context: *Context) void {
        wild.answer(context, true);
    }

    /// What a control tells. One that would be asked for something again would tell it again, and
    /// two that tell each other without end are a mistake of the code.
    pub fn hear_control(wild: *Wild, context: *Context) void {
        wild.answer(context, false);
    }

    fn answer(wild: *Wild, context: *Context, asks_controls: bool) void {
        wild.state.heard +%= 1;
        const seed = wild.state.seed orelse return;
        var source: std.Random.DefaultPrng = .init(seed +% wild.state.heard);
        const prng = source.random();
        // What is asked for is copied, so nothing of it may be read later: it goes back to the
        // system at once.
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const absurd: Generator = .{
            .prng = prng,
            .arena = arena.allocator(),
            .odds = 3,
            .handler = context.on(.nothing),
            .image = wild.state.image,
        };
        for (0..3) |_| ask(Wild, context, absurd);
        if (asks_controls) if (wild.state.controls) |controls| {
            controls.act(context, seed % Controls.count, absurd);
        };
    }

    // What was asked for may be answered after it says something else.
    pub fn nothing(_: *Wild, _: *Context) void {}
    pub fn told_notice(_: *Wild, _: *Context, _: gpuzi.NoticeNews) void {}
    pub fn told_files(_: *Wild, _: *Context, _: gpuzi.FilesAnswer) void {}
    pub fn told_secret(_: *Wild, _: *Context, _: gpuzi.SecretAnswer) void {}

    pub fn describe(wild: *const Wild, context: *const Context, builder: *gpuzi.Builder) !void {
        const seed = wild.state.seed orelse return describe_right(wild, builder);
        _ = wild.data.arena.reset(.retain_capacity);
        var source: std.Random.DefaultPrng = .init(seed);
        const prng = source.random();
        // Some have a single absurd value, and it is known that the rest is not to blame.
        const odds = [_]u32{ 200, 60, 20, 4 };
        var has_list = false;
        const making: Making = .{
            .has_list = &has_list,
            .wild = wild,
            .builder = builder,
            .prng = prng,
            .absurd = .{
                .prng = prng,
                .arena = wild.data.arena.allocator(),
                .odds = odds[prng.uintLessThan(usize, odds.len)],
                .handler = context.on(.hear),
                .image = wild.state.image,
            },
        };
        try builder.open(.{ .key = 1, .style = .{ .direction = .row, .wrap = prng.boolean() } });
        var key: u64 = 10;
        for (0..1 + prng.uintLessThan(u32, 5)) |_| try making.add(&key, 0);
        if (wild.state.controls) |controls| {
            try builder.leaf(.{ .view = controls.views()[seed % Controls.count] });
        }
        builder.close();
    }

    fn describe_right(wild: *const Wild, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(8), .gap = 4 } });
        try builder.leaf(.{ .text = .{ .bytes = "All is right" }, .fill = .{
            .red = 10,
            .green = 20,
            .blue = 30,
        } });
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 20 }, .height = .{ .points = 20 } },
            .image = wild.state.image,
        });
        if (wild.state.inner) |inner| try builder.leaf(.{ .view = inner.view() });
        builder.close();
    }
};

const Making = struct {
    wild: *const Wild,
    builder: *gpuzi.Builder,
    prng: std.Random,
    absurd: Generator,
    /// The first list of every view has the same key, so it goes on with other rows and other
    /// numbers, and what was asked of its rows is still waiting.
    has_list: *bool,

    const depth_max = 4;

    fn element(making: *const Making, key: *u64) gpuzi.Element {
        var made = making.absurd.any(gpuzi.Element);
        key.* += 1;
        // One without a key, or with the one of another, is a mistake of the code.
        made.key = key.*;
        made.text = null;
        made.view = null;
        made.floats = false;
        made.scroll = null;
        // Two that are modal at once are one too many for what is around them.
        if (made.keys) |keys| {
            const copy = making.absurd.arena.create(gpuzi.Keys) catch unreachable;
            copy.* = keys.*;
            copy.is_modal = keys.is_modal and key.* == 11;
            copy.answers = null;
            made.keys = copy;
        }
        return made;
    }

    fn add(making: *const Making, key: *u64, depth: u32) error{DescriptionFull}!void {
        const prng = making.prng;
        const absurd = making.absurd;
        const builder = making.builder;
        var made = making.element(key);
        switch (prng.uintLessThan(u32, if (depth < depth_max) 9 else 3)) {
            0, 1 => {
                made.text = absurd.any(gpuzi.Text);
                if (prng.uintLessThan(u32, 4) == 0) {
                    try making.add_own_field(made);
                } else try builder.leaf(made);
            },
            2 => try builder.leaf(made),
            3 => {
                try builder.open(made);
                if (prng.boolean()) try builder.say(absurd.any(gpuzi.Access));
                try making.add_inside(key, depth);
            },
            4 => {
                made.scroll = &.{ .axes = prng.enumValue(@FieldType(gpuzi.Scroll, "axes")) };
                try builder.open(made);
                try making.add_inside(key, depth);
            },
            5 => {
                try builder.open_grid(made, absurd.any(gpuzi.Template));
                try making.add_inside(key, depth);
            },
            6 => if (prng.boolean())
                try making.draw(made)
            else
                try absurd.any(gpuzi.ProgressBar).add(builder),
            7 => try making.add_rows(key, made),
            else => if (depth == 0) if (making.wild.state.inner) |inner| {
                made.view = inner.view();
                made.keys = null;
                // It can be in one place only.
                if (key.* == 11) try builder.leaf(made);
            },
        }
    }

    /// A text that the app writes in by itself. What it says of its letters is as absurd as the
    /// rest, and few texts would have all of it at once.
    fn add_own_field(making: *const Making, made: gpuzi.Element) error{DescriptionFull}!void {
        const absurd = making.absurd;
        var own = made;
        const marks = absurd.arena.create(gpuzi.Text.Marks) catch unreachable;
        marks.* = .{
            .caret = absurd.any(gpuzi.Text.Caret),
            .selection = absurd.any(gpuzi.Text.Selection),
            .underline = absurd.any(gpuzi.Text.Selection),
        };
        own.text.?.marks = marks;
        const keys = absurd.arena.create(gpuzi.Keys) catch unreachable;
        const handler = absurd.handler;
        keys.* = .{ .on_point = .{ .function = handler.function, .entity = handler.entity } };
        own.keys = keys;
        try making.builder.open(own);
        try making.builder.say(.{ .role = .text_field });
        making.builder.close();
    }

    fn add_inside(making: *const Making, key: *u64, depth: u32) error{DescriptionFull}!void {
        for (0..making.prng.uintLessThan(u32, 4)) |_| try making.add(key, depth + 1);
        making.builder.close();
    }

    fn draw(making: *const Making, made: gpuzi.Element) error{DescriptionFull}!void {
        const absurd = making.absurd;
        var pen = try making.builder.open_drawing(made, absurd.any(gpuzi.Drawing));
        for (0..making.prng.uintLessThan(u32, 4)) |_| {
            for (0..1 + making.prng.uintLessThan(u32, 5)) |_| {
                const Place = [2]f32;
                switch (making.prng.uintLessThan(u32, 8)) {
                    0 => try pen.move(absurd.any(Place)),
                    1, 2 => try pen.line(absurd.any(Place)),
                    3 => try pen.quadratic(absurd.any(Place), absurd.any(Place)),
                    4 => try pen.cubic(absurd.any(Place), absurd.any(Place), absurd.any(Place)),
                    5 => try pen.arc(
                        absurd.any(Place),
                        absurd.any(Place),
                        absurd.any(f32),
                        absurd.any(f32),
                    ),
                    6 => try pen.ellipse(absurd.any(Place), absurd.any(Place)),
                    else => try pen.rectangle(absurd.any(Place), absurd.any(Place)),
                }
            }
            if (making.prng.uintLessThan(u32, 5) == 0) {
                const look = absurd.any(gpuzi.DrawingBoxLook);
                try pen.box(absurd.any([2]f32), absurd.any([2]f32), look);
            }
            if (making.prng.boolean()) try pen.close();
            try pen.paint(absurd.any(gpuzi.DrawingLook));
        }
        making.builder.close();
    }

    fn add_rows(
        making: *const Making,
        key: *u64,
        given: gpuzi.Element,
    ) error{DescriptionFull}!void {
        const absurd = making.absurd;
        var made = given;
        if (!making.has_list.*) made.key = calls.list_key;
        making.has_list.* = true;
        made.style.direction = .column;
        made.style.wrap = false;
        made.style.reverse = false;
        made.style.max_height = .{ .points = 100 };
        made.scroll = &.{ .thumb = .{ .red = 1, .green = 1, .blue = 1 } };
        const is_measured = making.prng.boolean();
        const rows = if (is_measured) many: {
            var asked = absurd.any(gpuzi.MeasuredRows);
            asked.least_height = @max(asked.least_height, 10);
            // The last numbers that all of its rows have, or some that a few lack.
            if (making.prng.boolean()) {
                const last = std.math.maxInt(i64) - @as(i64, asked.count);
                asked.numbered_from = last +| making.prng.uintLessThan(u32, 4);
            }
            break :many try making.builder.open_measured_rows(made, asked);
        } else try making.builder.open_rows(made, .{
            .count = absurd.any(u32),
            .row_height = @max(absurd.any(f32), 10),
        });
        for (rows.first..rows.end) |index| {
            _ = index;
            key.* += 1;
            try making.builder.leaf(.{ .key = key.*, .text = .{ .bytes = "row" } });
        }
        making.builder.close();
    }
};

const Case = struct {
    ui: gpuzi.Ui,
    app: gpuzi.testing.HeadlessApp,
    root: gpuzi.Entity(Wild),
    inner: gpuzi.Entity(Wild),
    controls: Controls,
    arenas: *[3]std.heap.ArenaAllocator,
    now_ns: u64 = std.time.ns_per_ms,

    fn init(gpa: std.mem.Allocator) !Case {
        const arenas = try gpa.create([3]std.heap.ArenaAllocator);
        for (arenas) |*arena| arena.* = .init(gpa);
        var ui: gpuzi.Ui = try .init(gpa, .{
            .entities = &([_]@TypeOf(Controls.kinds[0]){.of(Wild, 2)} ++ Controls.kinds),
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            .images = .{ .count_max = 2, .drawings_bytes_max = 4 << 10 },
            .sources = .{ .desktop = .{ .name = "Absurd" }, .is_scripted = true },
        });
        errdefer ui.deinit(gpa);
        const image = (try ui.load_image(dot)).image;
        const inner = try ui.create(Wild, .{
            .state = .{ .image = image },
            .data = .{ .arena = &arenas[1] },
        });
        const root = try ui.create(Wild, .{
            .state = .{ .image = image, .inner = inner },
            .data = .{ .arena = &arenas[0] },
        });
        ui.show(root);
        return .{
            .controls = try Controls.put_in(gpa, &ui),
            .ui = ui,
            .app = try .init(gpa, .{ .size = size }),
            .root = root,
            .inner = inner,
            .arenas = arenas,
        };
    }

    fn deinit(case: *Case, gpa: std.mem.Allocator) void {
        case.app.deinit(gpa);
        case.ui.deinit(gpa);
        for (case.arenas) |*arena| arena.deinit();
        gpa.destroy(case.arenas);
    }

    fn say(case: *Case, entity: gpuzi.Entity(Wild), seed: ?u64) void {
        var lease = case.ui.lease(entity).?;
        defer lease.release();
        lease.value.state.seed = seed;
        if (lease.value.state.inner != null) {
            lease.value.state.controls = if (seed == null) null else case.controls;
        }
        lease.context.notify();
    }

    /// The middle of the first text that the app writes in by itself and that is seen.
    fn inside_field(case: *Case) ?gpuzi.testing.Point {
        const reading = case.ui.reading(.main) orelse return null;
        var things = reading.things();
        while (things.next()) |thing| {
            const written = reading.written(thing) orelse continue;
            if (written.bytes.len == 0) continue;
            const box = reading.bounds(thing);
            const place: gpuzi.testing.Point = .{
                .x = box.x + box.width / 2,
                .y = box.y + box.height / 2,
            };
            if (place.x > 0 and place.x < size.width and place.y > 0 and place.y < size.height) {
                return place;
            }
        }
        return null;
    }

    /// Somebody uses it meanwhile, wherever that is.
    fn use(case: *Case, prng: std.Random) !void {
        const place = (if (prng.boolean()) case.inside_field() else null) orelse
            gpuzi.testing.Point{
                .x = prng.float(f32) * size.width,
                .y = prng.float(f32) * size.height,
            };
        const wheel: gpuzi.testing.Point = .{ .x = 0, .y = prng.floatNorm(f32) * 200 };
        const key: gpuzi.testing.Key = @fromBackingInt(15);
        const strokes = [_]gpuzi.testing.Stroke{
            gpuzi.testing.stroke("tab"),   gpuzi.testing.stroke("space"),
            gpuzi.testing.stroke("down"),  gpuzi.testing.stroke("end"),
            gpuzi.testing.stroke("enter"), gpuzi.testing.stroke("escape"),
            gpuzi.testing.stroke("right"), gpuzi.testing.stroke("backspace"),
            gpuzi.testing.stroke("a"),
        };
        const stroke = strokes[prng.uintLessThan(usize, strokes.len)];
        const presses_left = prng.uintLessThan(u32, 4) > 0;
        const button: gpuzi.testing.MouseButton = if (presses_left) .left else .right;
        try case.run(&.{
            .{ .focus_gained = {} },
            .{ .pointer_entered = place },
            .{ .button_pressed = button },
            .{ .pointer_moved = .{ .x = place.x + 9, .y = place.y } },
            .{ .button_released = button },
            .{ .scrolled = wheel },
            .{ .key_pressed = .{ .key = key, .stroke = stroke } },
            .{ .key_released = key },
        });
        if (prng.boolean()) {
            // A timer does it too, and what it opens is used below.
            var lease = case.ui.lease(case.root).?;
            defer lease.release();
            // Without a timer free nobody does.
            _ = lease.context.timers().after(lease.context.on(.hear), 1) catch {};
        }
        try case.run(&.{});
        // Each run is of a new window: nobody looks at it, and the pointer is not over it.
        try case.run(&.{
            .{ .focus_gained = {} },
            .{ .pointer_entered = place },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
            .{ .key_pressed = .{ .key = key, .stroke = stroke } },
            .{ .key_released = key },
        });
        if (!case.app.queue.state.focused) return error.KeysGoNowhere;
        const reading = case.ui.reading(.main) orelse return;
        var things = reading.things();
        while (things.next()) |thing| {
            const written = reading.written(thing) orelse continue;
            const chosen = written.selection orelse continue;
            if (@max(written.caret orelse 0, chosen.start, chosen.end) > written.bytes.len) {
                return error.ReaderGetsPlaceOutside;
            }
        }
        var room: [64 << 10]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&room);
        // A long name may not fit, and it was read anyway.
        gpuzi.testing.write_tree(&reading, &writer, .{ .has_places = true }) catch return;
        if (!std.unicode.utf8ValidateSlice(writer.buffered())) return error.ReaderGetsNoText;
    }

    fn run(case: *Case, inputs: []const gpuzi.testing.Input) !void {
        var moments: [16]gpuzi.testing.Moment = undefined;
        for (inputs, 0..) |input, index| {
            case.now_ns += 7 * std.time.ns_per_ms;
            moments[index] = .{ .time_ns = case.now_ns, .event = .{ .input = input } };
        }
        for (moments[inputs.len..][0..3]) |*moment| {
            case.now_ns += 20 * std.time.ns_per_ms;
            moment.* = .{ .time_ns = case.now_ns };
        }
        try case.app.run(case.ui.view(), moments[0 .. inputs.len + 3]);
    }

    /// What the right view looks like.
    fn shows_right(case: *Case) !u64 {
        case.say(case.root, null);
        case.say(case.inner, null);
        try case.run(&.{ .pointer_left, .focus_lost });
        var hasher: std.hash.Wyhash = .init(0);
        for (case.app.shown()) |shown| {
            var seen = shown;
            // One that left the atlas and came back is in another place of it, and looks the same.
            if (seen.kind == .letter or seen.kind == .picture) seen.parameters[0..2].* = @splat(0);
            hasher.update(std.mem.asBytes(&seen));
        }
        return hasher.final();
    }
};

fn run_seed(gpa: std.mem.Allocator, seed: u64) !void {
    var case: Case = try .init(gpa);
    defer case.deinit(gpa);
    var source: std.Random.DefaultPrng = .init(seed);
    const prng = source.random();
    const right = try case.shows_right();
    for (0..steps_per_seed) |step| {
        trying = .{ .seed = seed, .step = @intCast(step) };
        case.say(case.root, prng.int(u64));
        if (prng.boolean()) case.say(case.inner, prng.int(u64));
        if (prng.boolean()) {
            // What it was given before stays: its list or its menu may be open.
            case.controls.change(&case.ui, .{
                .prng = prng,
                .arena = case.arenas[2].allocator(),
                .odds = 3,
                .handler = case.root.on(.hear_control),
                .image = .none,
            });
        }
        try case.use(prng);
        if (step % 4 > 0) continue;
        if (try case.shows_right() != right) {
            std.debug.print("misuse: seed {d}, step {d}: the right view does not look right\n", .{
                seed, step,
            });
            return error.DidNotRecover;
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var ledger_path: ?[]const u8 = null;
    var seed: u64 = 1;
    var seeds: u64 = 100;
    if (words.len % 2 == 0) return error.WrongArguments;
    var index: usize = 1;
    while (index < words.len) : (index += 2) {
        const value = words[index + 1];
        if (std.mem.eql(u8, words[index], "--ledger")) {
            ledger_path = value;
        } else if (std.mem.eql(u8, words[index], "--seed")) {
            seed = try std.fmt.parseInt(u64, value, 10);
        } else if (std.mem.eql(u8, words[index], "--seeds")) {
            seeds = try std.fmt.parseInt(u64, value, 10);
        } else return error.WrongArguments;
    }
    var debug: std.heap.DebugAllocator(.{}) = .init;
    for (seed..seed + seeds) |each| run_seed(debug.allocator(), each) catch |failure| {
        // The log says nothing here, so nobody else would tell.
        std.debug.print("misuse: {s}. To do it again: --seed {d} --seeds 1\n", .{
            @errorName(failure), each,
        });
        return failure;
    };
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    std.debug.print("misuse: {d} apps went on after {d} absurd views each\n", .{
        seeds, steps_per_seed,
    });
    if (ledger_path) |path| try ledger.write(init.io, path, &.{"misuse.goes_on"});
}
