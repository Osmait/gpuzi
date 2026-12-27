//! The places where a slider may be are a list, and everything goes from one of them to another.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Input = gpuzi.testing.Input;
const Person = gpuzi.testing.Person;

pub const name = "slider";

const actions = 120;
const width = 200;
const knob = 18;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { slider: gpuzi.Entity(gpuzi.Slider), told: u32 = 0, last: f32 = 0 },

    pub fn hear(page: *Page, _: *Context, value: f32) void {
        page.state.told += 1;
        page.state.last = value;
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = page.state.slider.view() });
        builder.close();
    }
};

const Model = struct {
    value: f64,
    min: f64,
    max: f64,
    step: f64,
    told: u32 = 0,
    /// It moved so little that 32 bits may say that it did not.
    is_told_unsure: bool = false,

    fn shown(model: *const Model) f64 {
        return std.math.clamp(model.value, model.min, model.max);
    }

    /// The ends are places too, also when the last step does not fit.
    fn place(model: *const Model, index: u32) f64 {
        return @min(model.min + model.step * @as(f64, @floatFromInt(index)), model.max);
    }

    fn after(model: *const Model, from: f64) f64 {
        if (model.step == 0) return @min(from + (model.max - model.min) / 100, model.max);
        var index: u32 = 0;
        while (model.place(index) < model.max) : (index += 1) {
            if (model.place(index) > from + model.step * 1e-3) return model.place(index);
        }
        return model.max;
    }

    fn before(model: *const Model, from: f64) f64 {
        if (model.step == 0) return @max(from - (model.max - model.min) / 100, model.min);
        var found = model.min;
        var index: u32 = 0;
        while (model.place(index) < @min(from - model.step * 1e-3, model.max)) : (index += 1) {
            found = model.place(index);
        }
        return found;
    }

    /// How far the nearest place is.
    fn away(model: *const Model, wanted: f64) f64 {
        if (model.step == 0) return 0;
        var least = @abs(model.max - wanted);
        var index: u32 = 0;
        while (model.place(index) < model.max) : (index += 1) {
            least = @min(least, @abs(model.place(index) - wanted));
        }
        return least;
    }

    fn put(model: *Model, value: f64) void {
        const way = @abs(value - model.value);
        if (way > model.close()) model.told += 1;
        model.is_told_unsure = way > 0 and way <= model.close();
        model.value = value;
    }

    /// What 32 bits cannot tell apart.
    fn close(model: *const Model) f64 {
        return 1e-5 * @max(@abs(model.min), @abs(model.max), 1);
    }
};

const Case = struct {
    ui: *gpuzi.Ui,
    slider: gpuzi.Entity(gpuzi.Slider),
    page: gpuzi.Entity(Page),
    person: Person,
    model: Model,
};

pub fn run(gpa: std.mem.Allocator, prng: std.Random) !void {
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = &.{ .of(Page, 1), .of(gpuzi.Slider, 1) },
    });
    defer ui.deinit(gpa);
    const ends = random_ends(prng);
    const slider = try ui.create(gpuzi.Slider, .{ .state = .{
        .min = @floatCast(ends.min),
        .max = @floatCast(ends.max),
        .step = @floatCast(ends.step),
        .value = @floatCast(ends.value),
    } });
    const page = try ui.create(Page, .{ .state = .{ .slider = slider } });
    {
        var lease = ui.lease(slider).?;
        defer lease.release();
        lease.value.state.on_change = page.on(.hear);
    }
    ui.show(page);
    ui.ask_focus(slider, gpuzi.controls_key);
    var case: Case = .{
        .ui = &ui,
        .slider = slider,
        .page = page,
        .person = try .init(gpa, &ui),
        .model = ends,
    };
    defer case.person.deinit();
    for (0..actions) |_| {
        switch (prng.uintLessThan(u32, 12)) {
            0...6 => try strike(&case, prng),
            7...10 => try drag(&case, prng),
            else => try change(&case, prng),
        }
        try check(&case);
    }
}

fn random_ends(prng: std.Random) Model {
    const steps = [_]f64{ 0, 1, 3, 0.25, 7, 50 };
    const ways = [_]f64{ 10, 1, 100, 33, 0.75 };
    const min = ([_]f64{ 0, -5, 20 })[prng.uintLessThan(usize, 3)];
    const max = min + ways[prng.uintLessThan(usize, ways.len)];
    // Sometimes it is where no step is, or beyond the ends.
    const value = min + (prng.float(f64) * 1.4 - 0.2) * (max - min);
    return .{
        .min = min,
        .max = max,
        .step = steps[prng.uintLessThan(usize, steps.len)],
        .value = @as(f32, @floatCast(value)),
    };
}

fn strike(case: *Case, prng: std.Random) !void {
    const model = &case.model;
    var value = model.shown();
    switch (prng.uintLessThan(u32, 8)) {
        0, 1 => {
            try case.person.presses("left");
            value = model.before(value);
        },
        2, 3 => {
            try case.person.presses("up");
            value = model.before(value);
        },
        4 => {
            try case.person.presses("right");
            value = model.after(value);
        },
        5 => {
            try case.person.presses("page_up");
            for (0..10) |_| value = model.before(value);
        },
        6 => {
            try case.person.presses("page_down");
            for (0..10) |_| value = model.after(value);
        },
        else => if (prng.boolean()) {
            try case.person.presses("home");
            value = model.min;
        } else {
            try case.person.presses("end");
            value = model.max;
        },
    }
    model.put(value);
}

fn drag(case: *Case, prng: std.Random) !void {
    const model = &case.model;
    const way = width - knob;
    var xs: [3]f32 = undefined;
    for (&xs, 0..) |*x, index| {
        const wide: f32 = if (index == 0) 0 else 20;
        x.* = prng.float(f32) * (width - 1 + 2 * wide) - wide;
    }
    const at = case.model;
    const middle = knob / 2 + way * (at.shown() - at.min) / (at.max - at.min);
    const from_middle = xs[0] - middle;
    // On the edge of the knob either is right.
    if (@abs(@abs(from_middle) - knob / 2) < 0.01) return;
    const is_on_knob = @abs(from_middle) < knob / 2;
    const grip = if (is_on_knob) from_middle else 0;
    var inputs: [5]Input = undefined;
    inputs[0] = .{ .pointer_entered = .{ .x = xs[0], .y = 9 } };
    inputs[1] = .{ .button_pressed = .left };
    const moves = prng.uintAtMost(u32, 2);
    for (xs[1..][0..moves], inputs[2..][0..moves]) |x, *input| {
        input.* = .{ .pointer_moved = .{ .x = x, .y = 9 } };
    }
    inputs[2 + moves] = .{ .button_released = .left };
    try case.person.does(inputs[0 .. 3 + moves]);
    if (moves == 0 and is_on_knob) return;
    // Only where it ends is compared: how many places it went through is not of the model.
    const told = case.ui.read(case.page).?.state.told;
    const x = xs[moves];
    const wanted = std.math.clamp(
        model.min + (x - grip - knob / 2.0) / way * (model.max - model.min),
        model.min,
        model.max,
    );
    const value: f64 = case.ui.read(case.slider).?.state.value;
    if (@abs(value - wanted) > model.away(wanted) + 10 * model.close()) {
        std.debug.print("controls: {any}, dragged to {d}, is at {d}\n", .{ at, wanted, value });
        return error.DraggedElsewhere;
    }
    if (model.away(value) > model.close()) return error.BetweenTwoSteps;
    model.value = value;
    model.told = told;
}

/// Something else in the app moves it, or gives it other ends.
fn change(case: *Case, prng: std.Random) !void {
    const ends = random_ends(prng);
    {
        var lease = case.ui.lease(case.slider).?;
        defer lease.release();
        const state = &lease.value.state;
        state.min = @floatCast(ends.min);
        state.max = @floatCast(ends.max);
        state.step = @floatCast(ends.step);
        state.value = @floatCast(ends.value);
        lease.context.notify();
    }
    const told = case.model.told;
    case.model = ends;
    case.model.told = told;
    try case.person.does(&.{});
}

fn check(case: *Case) !void {
    const model = &case.model;
    const state = &case.ui.read(case.slider).?.state;
    const page = &case.ui.read(case.page).?.state;
    errdefer std.debug.print("controls: the model is {any}, and the slider {any}, told {d}\n", .{
        model.*, state.*, page.told,
    });
    if (@abs(state.value - model.value) > 10 * model.close()) return error.ValueDiffers;
    if (model.is_told_unsure and page.told == model.told + 1) model.told += 1;
    model.is_told_unsure = false;
    if (page.told != model.told) return error.ToldDiffers;
    if (page.told > 0 and !std.math.isFinite(page.last)) return error.ToldNoNumber;
    const reading = case.ui.reading(.main).?;
    const thing = reading.last_of(.slider) orelse return error.NotSeen;
    const said = reading.access(thing).value orelse return error.SaysNoValue;
    if (@abs(said.now - model.shown()) > 10 * model.close()) return error.SaysAnother;
    // From here on it is what 32 bits keep.
    model.value = state.value;
}
