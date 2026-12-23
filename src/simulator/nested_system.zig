//! A list whose rows are views with a view inside. Rows come into sight and go out of it while what
//! is inside of any of them changes, also of those that nobody sees.
//!
//! Every frame is compared with the one of another `core.Frame` where every view is marked, so that
//! it takes nothing from before: the same shapes, and the same answer to a click everywhere.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

const rows_max = 6;
const row_height = 10;
const window_width = 60;
const window_height = 50;
/// The page, the list, and two for each row.
const views_max = 2 + 2 * rows_max;

const list_index = 1;

fn view_of(index: u32) stdx.Handle {
    return .{ .index = index, .generation = 1 };
}

fn row_of(row: u32) stdx.Handle {
    return view_of(2 + 2 * row);
}

fn light_of(row: u32) stdx.Handle {
    return view_of(3 + 2 * row);
}

const Light = struct { step: u8 = 0, is_large: bool = false };

pub const NestedSystem = struct {
    pub const name = "nested";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{"what_left_paints_nothing"};
    pub const Event = union(enum) {
        /// Which row is the first one of the list. The others follow, and go around.
        scroll: u32,
        /// How tall what is above the list is.
        push: u32,
        light: u32,
        resize_light: u32,
        color_row: u32,
        build,
    };
    pub const Options = struct { height: u32 };
    pub const Situation = enum {
        list_painted_alone,
        light_painted_alone,
        everything_painted,
        light_changed_out_of_sight,
        both_changed_together,
    };

    frame: core.Frame,
    /// Everything in it is always painted again.
    other: core.Frame,
    options: Options,
    first: u32 = 0,
    above: u32 = 0,
    lights: [rows_max]Light = @splat(.{}),
    rows: [rows_max]u8 = @splat(0),
    has_scrolled: bool = false,
    has_lit: bool = false,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .height = row_height * prng.between(1, 4) + 5 * prng.below(2) };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !NestedSystem {
        const limits: core.FrameLimits = .{
            .nodes = 64,
            .views = views_max,
            .view_depth = 4,
            .entities = views_max,
            .descriptions = 64,
            .text_size = 1,
            .texts = 1,
            .glyphs = 16,
            .keys = 1,
            .scrolls = 1,
            .blocks = 64,
            .primitives = 64,
            .hit_areas = 64,
        };
        var system: NestedSystem = .{
            .frame = try .init(arena, limits, .{ .width = window_width, .height = window_height }),
            .other = try .init(arena, limits, .{ .width = window_width, .height = window_height }),
            .options = options,
            .situations = situations,
        };
        system.frame.set_root(view_of(0));
        system.other.set_root(view_of(0));
        return system;
    }

    pub fn random_event(_: *const NestedSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...24 => .{ .scroll = prng.below(rows_max) },
            25...31 => .{ .push = prng.below(3) },
            32...49 => .{ .light = prng.below(rows_max) },
            50...54 => .{ .resize_light = prng.below(rows_max) },
            55...59 => .{ .color_row = prng.below(rows_max) },
            else => .build,
        };
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .build => return null,
            inline else => |value, tag| {
                return if (value == 0) null else @unionInit(Event, @tagName(tag), value - 1);
            },
        }
    }

    pub fn apply(system: *NestedSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .scroll => |row| {
                system.has_scrolled = system.has_scrolled or system.first != row;
                system.first = row;
                system.frame.mark(view_of(list_index));
            },
            .push => |count| {
                system.above = count;
                system.frame.mark(view_of(0));
            },
            .light => |row| {
                system.lights[row].step +%= 1;
                system.has_lit = true;
                system.mark_light(row);
            },
            .resize_light => |row| {
                system.lights[row].is_large = !system.lights[row].is_large;
                system.mark_light(row);
            },
            .color_row => |row| {
                system.rows[row] +%= 1;
                system.frame.mark(row_of(row));
            },
            .build => try system.build(),
        }
        return system.frame.scene.items().len;
    }

    fn mark_light(system: *NestedSystem, row: u32) void {
        if (!system.is_seen(row)) system.note(.light_changed_out_of_sight);
        system.frame.mark(light_of(row));
    }

    fn is_seen(system: *const NestedSystem, row: u32) bool {
        const place = (row + rows_max - system.first) % rows_max;
        return place * row_height < system.options.height;
    }

    fn note(system: *NestedSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    fn build(system: *NestedSystem) !void {
        const source: core.Source = .{ .context = system, .describe = &describe };
        const result = system.frame.build(source);
        for (0..views_max) |index| system.other.mark(view_of(@intCast(index)));
        if (system.other.build(source) != .prepared) return error.NotRebuilt;
        switch (result) {
            .prepared => {
                const is_whole = system.frame.painted == .everything;
                if (is_whole) system.note(.everything_painted);
                if (!is_whole and system.has_scrolled) system.note(.list_painted_alone);
                if (!is_whole and !system.has_scrolled) system.note(.light_painted_alone);
                if (system.has_scrolled and system.has_lit) system.note(.both_changed_together);
                system.has_scrolled = false;
                system.has_lit = false;
            },
            .nothing => {},
            .refused => return error.Refused,
        }
        try system.check();
    }

    fn check(system: *const NestedSystem) !void {
        const shapes = system.frame.scene.items();
        const wanted = system.other.scene.items();
        if (shapes.len != wanted.len) return error.OtherShapes;
        for (shapes, wanted) |shape, other| {
            if (!std.meta.eql(shape, other)) return error.OtherShapes;
        }
        const areas = system.frame.areas[0..system.frame.area_count];
        const answers = system.other.areas[0..system.other.area_count];
        if (areas.len != answers.len) return error.OtherAnswers;
        for (areas, answers) |area, answer| {
            if (!std.meta.eql(area.box, answer.box)) return error.OtherAnswers;
            if (!std.meta.eql(area.handler, answer.handler)) return error.OtherAnswers;
        }
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        const system: *const NestedSystem = @ptrCast(@alignCast(context));
        switch (view.index) {
            0 => {
                try builder.open(.{});
                for (0..system.above) |_| try builder.leaf(box(window_width, 5, 1, 0));
                try builder.leaf(.{ .key = 1, .view = view_of(list_index) });
                builder.close();
            },
            list_index => {
                var list = box(window_width, system.options.height, 2, 0);
                list.clips = true;
                try builder.open(list);
                for (0..rows_max) |index| {
                    const row = (system.first + @as(u32, @intCast(index))) % rows_max;
                    try builder.leaf(.{ .key = 1 + row, .view = row_of(row) });
                }
                builder.close();
            },
            else => |index| {
                const row = (index - 2) / 2;
                const number: u8 = @intCast(10 + row);
                if (index % 2 == 1) {
                    const light = system.lights[row];
                    const side: u32 = if (light.is_large) 9 else 6;
                    var element = box(side, side, number, light.step);
                    element.on_click = handler_of(index);
                    return builder.leaf(element);
                }
                var element = box(window_width, row_height, number, system.rows[row]);
                element.on_click = handler_of(index);
                try builder.open(element);
                try builder.leaf(.{ .view = light_of(row) });
                builder.close();
            },
        }
    }

    fn box(width: u32, height: u32, red: u8, green: u8) core.Element {
        return .{
            .style = .{
                .width = .{ .points = @floatFromInt(width) },
                .height = .{ .points = @floatFromInt(height) },
                .shrink = 0,
            },
            .fill = .{ .red = red, .green = green, .blue = 0 },
        };
    }

    /// The handlers only have to be told apart.
    fn handler_of(index: u32) core.Handler {
        return .{ .function = @fromBackingInt(1), .entity = view_of(0), .argument = index };
    }
};
