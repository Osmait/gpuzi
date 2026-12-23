//! A page that scrolls, with a long list inside that scrolls too, in a view of its own.
//!
//! The model knows how far each one is and works out where every row should be painted, from the
//! first row and in 64 bits. The frame only has a few of them. Each row has the color of its
//! number.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const stdx = @import("stdx");

const width = 100;
const page_key = 1;
const list_key = 2;
const rows_seen_max = 256;

const bar_color: scene.Color = .{ .red = 9, .green = 9, .blue = 9, .alpha = 99 };

/// What the app has. Everything else follows from it.
const Page = struct {
    window: f32,
    /// Above the list and below it.
    header: f32,
    footer: f32,
    list_height: f32,
    row_height: f32,
    /// Of its rows, which may be wider than the list.
    row_width: f32,
    count: u32,

    fn content(page: Page) f64 {
        return page.header + page.list_height + page.footer;
    }

    fn rows_total(page: Page) f64 {
        return @as(f64, page.row_height) * @as(f64, @floatFromInt(page.count));
    }
};

/// How far one thing is and how far it can go, as of the last frame.
const Position = struct {
    offset: f64 = 0,
    viewport: f64 = 0,
    content: f64 = 0,
    /// As it was when the user last saw it.
    painted_offset: f64 = 0,

    fn offset_max(position: Position) f64 {
        return @max(0, position.content - position.viewport);
    }

    fn settle(position: *Position, viewport: f64, content: f64) void {
        position.viewport = viewport;
        position.content = content;
        position.offset = std.math.clamp(position.offset, 0, position.offset_max());
        position.painted_offset = position.painted();
    }

    /// False when it is at its end already.
    fn move(position: *Position, distance: f64) bool {
        const target = std.math.clamp(position.offset + distance, 0, position.offset_max());
        defer position.offset = target;
        return target != position.offset;
    }

    fn painted(position: Position) f64 {
        return @round(position.offset);
    }
};

pub const ScrollSystem = struct {
    pub const name = "scroll";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "rows_are_where_they_should",
        "few_rows_are_described",
        "nothing_is_described_in_vain",
        "both_axes",
        "says_where_it_is",
    };
    pub const Event = union(enum) {
        wheel: struct { y: u32, distance: i32 },
        /// To the sides, or both ways at once.
        tilt: struct { y: u32, across: i32, down: i32 },
        /// Takes one of the two bars of the list and drops it somewhere else.
        drag: struct { is_across: bool, distance: i32 },
        breadth: u32,
        reveal: u32,
        count: u32,
        header: u32,
        resize: u32,
        show,
    };
    pub const Options = struct { row_height: f32, list_height: u32, row_width: u32, count: u32 };
    pub const Situation = enum {
        list_moved,
        page_moved,
        page_moved_from_the_list,
        nothing_moved,
        cut_at_the_end,
        revealed,
        empty_list,
        far_away,
        described_nothing,
        moved_across,
        nothing_to_the_sides,
        dragged_down,
        dragged_across,
        two_bars,
        is_at_the_end,
        row_cut_above,
    };

    frame: core.Frame,
    page: Page,
    list: Position = .{},
    list_across: Position = .{},
    outer: Position = .{},
    /// What the user is looking at: where the list is in the window.
    list_shown: struct { top: f64 = 0, bottom: f64 = 0 } = .{},
    window_shown: f64 = 0,
    /// How many rows the frame knows of.
    count_shown: u32 = 0,
    described: core.Builder.Range = .{ .first = 0, .end = 0 },
    /// How tall the window or the list was then.
    described_for: f32 = 0,
    described_lists: u32 = 0,
    /// The app or the window changed since the last frame, or the list went where it had no rows,
    /// even if it came back.
    needs_rows: bool = true,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        const heights = [_]f32{ 10, 24, 7.5, 33.3 };
        return .{
            .row_height = heights[prng.below(heights.len)],
            .list_height = prng.between(10, 200),
            .row_width = prng.between(20, 300),
            .count = random_count(prng),
        };
    }

    fn random_count(prng: *stdx.Prng) u32 {
        return switch (prng.below(10)) {
            0 => 0,
            1...3 => prng.below(12),
            4...7 => prng.below(400),
            else => prng.below(200_000),
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !ScrollSystem {
        const page: Page = .{
            .window = 150,
            .header = 40,
            .footer = 60,
            .list_height = @floatFromInt(options.list_height),
            .row_height = options.row_height,
            .row_width = @floatFromInt(options.row_width),
            .count = options.count,
        };
        var system: ScrollSystem = .{
            .frame = try .init(arena, .{
                .nodes = rows_seen_max + 8,
                .views = 2,
                .entities = 2,
                .descriptions = rows_seen_max + 8,
                .text_size = 0,
                .texts = 1,
                .glyphs = 16,
                .keys = 1,
                .scrolls = 2,
                .blocks = 64,
                .primitives = rows_seen_max,
                .hit_areas = rows_seen_max + 8,
            }, .{ .width = width, .height = page.window }),
            .page = page,
            .situations = situations,
        };
        system.frame.set_root(handle_of(0));
        return system;
    }

    fn handle_of(view: u32) stdx.Handle {
        return .{ .index = view, .generation = 1 };
    }

    fn note(system: *ScrollSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    pub fn random_event(_: *const ScrollSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...30 => .{ .wheel = .{
                .y = prng.below(220),
                .distance = random_distance(prng),
            } },
            31...37 => .{ .tilt = .{
                .y = prng.below(220),
                .across = random_distance(prng),
                .down = if (prng.chance(50)) 0 else random_distance(prng),
            } },
            38...43 => .{ .drag = .{
                .is_across = prng.chance(50),
                .distance = random_distance(prng),
            } },
            44 => .{ .breadth = prng.between(1, 400) },
            45...52 => .{ .reveal = prng.below(if (prng.chance(50)) 30 else 200_000) },
            53...56 => .{ .count = random_count(prng) },
            57...59 => .{ .header = prng.below(120) },
            60...63 => .{ .resize = prng.between(1, 400) },
            else => .show,
        };
    }

    fn random_distance(prng: *stdx.Prng) i32 {
        const reach: u32 = switch (prng.below(8)) {
            0...4 => 15,
            5...6 => 300,
            else => 2_000_000,
        };
        const distance: i32 = @intCast(prng.below(reach) + 1);
        return if (prng.chance(40)) -distance else distance;
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .wheel => |wheel| if (@abs(wheel.distance) > 1) .{ .wheel = .{
                .y = wheel.y,
                .distance = @divTrunc(wheel.distance, 2),
            } } else null,
            .tilt => |tilt| if (tilt.down != 0) .{ .tilt = .{
                .y = tilt.y,
                .across = tilt.across,
                .down = 0,
            } } else if (@abs(tilt.across) > 1) .{ .tilt = .{
                .y = tilt.y,
                .across = @divTrunc(tilt.across, 2),
                .down = 0,
            } } else null,
            .drag => |one| if (@abs(one.distance) > 1) .{ .drag = .{
                .is_across = one.is_across,
                .distance = @divTrunc(one.distance, 2),
            } } else null,
            .breadth => |breadth| if (breadth > 1) .{ .breadth = breadth / 2 } else null,
            .reveal => |row| if (row > 0) .{ .reveal = row / 2 } else null,
            .count => |count| if (count > 0) .{ .count = count / 2 } else null,
            .header => |height| if (height > 0) .{ .header = height / 2 } else null,
            .resize => |height| if (height > 1) .{ .resize = height / 2 } else null,
            .show => null,
        };
    }

    pub fn apply(system: *ScrollSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .wheel => |wheel| system.turn(@floatFromInt(wheel.y), 0, @floatFromInt(wheel.distance)),
            .tilt => |tilt| system.turn(
                @floatFromInt(tilt.y),
                @floatFromInt(tilt.across),
                @floatFromInt(tilt.down),
            ),
            .drag => |one| try system.drag_bar(one.is_across, @floatFromInt(one.distance)),
            .breadth => |breadth| {
                system.page.row_width = @floatFromInt(breadth);
                system.edit(1);
            },
            .reveal => |row| system.reveal(row),
            .count => |count| {
                system.page.count = count;
                system.edit(1);
            },
            .header => |height| {
                system.page.header = @floatFromInt(height);
                system.edit(0);
            },
            .resize => |height| {
                system.page.window = @floatFromInt(height);
                system.frame.resize(.{ .width = width, .height = system.page.window });
                system.needs_rows = true;
            },
            .show => try system.show(),
        }
        if (system.window_shown > 0) try system.check_place();
        return @intFromFloat(system.list.offset * 8 + system.list_across.offset * 3);
    }

    fn edit(system: *ScrollSystem, view: u32) void {
        system.frame.mark(handle_of(view));
        system.needs_rows = true;
    }

    /// Over what the user sees, which may be older than what the app has.
    fn turn(system: *ScrollSystem, y: f32, across: f32, distance: f32) void {
        system.frame.scroll(width / 2, y + 0.5, .{ .x = across, .y = distance });
        const point = y + 0.5;
        if (point >= system.window_shown) return system.note(.nothing_moved);
        const shown = system.list_shown;
        const is_over_list = point >= shown.top and point < shown.bottom;
        if (across != 0) {
            // The page around it does not go to the sides.
            const is_moved = is_over_list and system.list_across.move(across);
            system.note(if (is_moved) .moved_across else .nothing_to_the_sides);
        }
        if (distance == 0) return;
        if (is_over_list and system.list.move(distance)) {
            system.look_for_rows();
            return system.note(.list_moved);
        }
        if (!system.outer.move(distance)) return system.note(.nothing_moved);
        system.note(if (is_over_list) .page_moved_from_the_list else .page_moved);
    }

    /// What is seen of the list, in the window that the user sees.
    fn list_seen(system: *const ScrollSystem) [2]f64 {
        const shown = system.list_shown;
        return .{ @max(0, shown.top), @min(shown.bottom, system.window_shown) };
    }

    /// Where a bar starts and how far it can go, or null when there is none.
    fn bar_of(system: *const ScrollSystem, is_across: bool) ?struct { start: f64, travel: f64 } {
        const top, const bottom = system.list_seen();
        const position = if (is_across) &system.list_across else &system.list;
        const other = if (is_across) &system.list else &system.list_across;
        // Less than that is a rounding.
        if (position.offset_max() < 0.5) return null;
        const length = if (is_across) width else bottom - top;
        const thickness = if (is_across) bottom - top else width;
        const corner: f64 = if (other.offset_max() >= 0.5) 8 else 0;
        const room = length - 4 - corner;
        if (room < 8 or thickness < 8) return null;
        const part = room * position.viewport / position.content;
        const size = std.math.clamp(part, @min(24, room / 2), room);
        const first: f64 = if (is_across) 0 else top;
        const done = @min(1, position.painted_offset / position.offset_max());
        return .{ .start = first + 2 + (room - size) * done, .travel = room - size };
    }

    fn drag_bar(system: *ScrollSystem, is_across: bool, distance: f32) !void {
        const bar = system.bar_of(is_across) orelse return;
        _, const bottom = system.list_seen();
        const along: f32 = @floatCast(bar.start + 1);
        const beside: f32 = @floatCast(if (is_across) bottom - 4 else width - 4);
        const x, const y = if (is_across) .{ along, beside } else .{ beside, along };
        const grabbed = system.frame.thumb_at(x, y) orelse return error.NoBar;
        const moved: [2]f32 = if (is_across) .{ distance, 0 } else .{ 0, distance };
        system.frame.drag_thumb(grabbed, x + moved[0], y + moved[1]);
        const position = if (is_across) &system.list_across else &system.list;
        const further = distance / bar.travel * position.offset_max();
        _ = position.move(further);
        // The frame only knows how far the bar goes in 32 bits. Half a pixel may round either way,
        // so from here on the model has what the frame has.
        const id: core.ElementId = .{ .view = handle_of(1), .key = list_key };
        const entry = system.frame.tree.scrolls.find(id) orelse return error.NoBar;
        const offset = if (is_across) entry.across.offset else entry.down.offset;
        const doubt = 0.01 + 1e-6 * position.offset_max();
        if (@abs(offset - position.offset) > doubt) return error.DraggedElsewhere;
        position.offset = offset;
        if (!is_across) system.look_for_rows();
        system.note(if (is_across) .dragged_across else .dragged_down);
    }

    fn reveal(system: *ScrollSystem, row: u32) void {
        // Asking for what there is not is a mistake of the app.
        if (row >= system.page.count or system.window_shown == 0) return;
        const list: core.ElementId = .{ .view = handle_of(1), .key = list_key };
        system.frame.reveal_row(.{ .list = list, .row = row });
        const top = @as(f64, system.page.row_height) * @as(f64, @floatFromInt(row));
        const bottom = top + system.page.row_height;
        const position = &system.list;
        if (bottom > position.offset + position.viewport) position.offset = bottom -
            position.viewport;
        if (top < position.offset) position.offset = top;
        system.look_for_rows();
        system.note(.revealed);
    }

    fn look_for_rows(system: *ScrollSystem) void {
        if (!system.had_enough(system.described)) system.needs_rows = true;
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        const system: *ScrollSystem = @ptrCast(@alignCast(context));
        const page = &system.page;
        if (view.index == 0) {
            try builder.open(.{
                .key = page_key,
                .style = .{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } },
                .scroll = &.{},
            });
            try builder.leaf(.{ .style = .{ .height = .{ .points = page.header } } });
            try builder.leaf(.{
                .style = .{ .height = .{ .points = page.list_height } },
                .view = handle_of(1),
            });
            try builder.leaf(.{ .style = .{ .height = .{ .points = page.footer } } });
            return builder.close();
        }
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = .{ .height = .{ .percent = 100 }, .align_items = .start },
            .scroll = &.{ .axes = .both, .thumb = bar_color },
        }, .{ .count = page.count, .row_height = page.row_height });
        system.described_lists += 1;
        system.described = .{ .first = rows.first, .end = rows.end };
        system.described_for = @max(page.window, page.list_height);
        for (rows.first..rows.end) |index| try builder.leaf(.{
            .key = index + 1,
            .style = .{
                .width = .{ .points = page.row_width },
                .height = .{ .points = page.row_height },
            },
            .fill = color_of(@intCast(index)),
        });
        builder.close();
    }

    fn color_of(row: u32) scene.Color {
        return .{
            .red = @truncate(row),
            .green = @truncate(row >> 8),
            .blue = @truncate(row >> 16),
        };
    }

    fn show(system: *ScrollSystem) !void {
        const lists_before = system.described_lists;
        const source: core.Source = .{ .context = system, .describe = &describe };
        // A list that is taller than the window gets its last rows in a second one.
        for (0..3) |_| switch (system.frame.build(source)) {
            .prepared => |number| {
                system.frame.submit(number);
                if (!system.frame.present(number)) return error.NotPresented;
            },
            .nothing => break,
            .refused => return error.Refused,
        } else return error.NeverRests;
        const page = &system.page;
        const before = system.list.offset;
        system.outer.settle(page.window, page.content());
        system.list.settle(page.list_height, page.rows_total());
        const row_width = if (page.count == 0) 0 else page.row_width;
        system.list_across.settle(width, row_width);
        if (system.list.offset < before) system.note(.cut_at_the_end);
        if (page.count == 0) system.note(.empty_list);
        if (system.list.offset > 1_000_000) system.note(.far_away);
        const top = page.header - system.outer.painted();
        system.list_shown = .{ .top = top, .bottom = top + page.list_height };
        system.window_shown = page.window;
        system.count_shown = page.count;
        try system.check_rows();
        try system.check_bars();
        const enough = 2 * (system.described_for / page.row_height + 1) + 20;
        const count: f32 = @floatFromInt(system.described.end - system.described.first);
        if (count > enough) return error.TooManyRows;
        if (system.described_lists == lists_before) system.note(.described_nothing);
        const is_taller = page.list_height > page.window;
        const most: u32 = if (is_taller) 2 else 1;
        if (system.described_lists > lists_before + most) return error.DescribedTwice;
        const is_described = system.described_lists > lists_before;
        if (is_described and !system.needs_rows) return error.DescribedInVain;
        system.needs_rows = false;
    }

    /// Whether these rows cover the whole height that the list may show, with room to spare.
    fn had_enough(system: *const ScrollSystem, rows: core.Builder.Range) bool {
        const page = &system.page;
        const tallest = @max(page.window, page.list_height);
        const height: f64 = page.row_height;
        const top = @min(system.list.offset, @max(0, page.rows_total() - tallest));
        const bottom = @min(system.list.offset + tallest, page.rows_total());
        return height * @as(f64, @floatFromInt(rows.first)) <= @max(0, top - 2) and
            height * @as(f64, @floatFromInt(rows.end)) >= @min(bottom + 2, page.rows_total());
    }

    /// Every row that can be seen is painted once, in its place, and no other is.
    fn check_rows(system: *ScrollSystem) !void {
        const page = &system.page;
        const origin = system.list_shown.top - system.list.painted();
        const top = @max(0, system.list_shown.top);
        const bottom = @min(system.list_shown.bottom, page.window);
        const height: f64 = page.row_height;
        // Some before, because the first one may be there only in part.
        const start = @max(0, @floor((top - origin) / height) - 2);
        var row: u32 = @intFromFloat(start);
        const primitives = system.frame.scene.items();
        var index: u32 = 0;
        while (row < page.count) : (row += 1) {
            const place = origin + height * @as(f64, @floatFromInt(row));
            if (place >= bottom) break;
            const seen = @min(bottom, place + height) - @max(top, place);
            const is_painted = index < primitives.len and
                std.meta.eql(primitives[index].color, color_of(row));
            if (!is_painted) {
                // So little of it that a rounding decides.
                if (seen < 0.1) continue;
                return error.RowMissing;
            }
            if (seen < -0.1) return error.RowUnseen;
            if (@abs(primitives[index].bounds[1] - place) > 0.1) return error.RowElsewhere;
            const left = primitives[index].bounds[0] + system.list_across.painted();
            if (@abs(left) > 0.1) return error.RowBesideItsPlace;
            index += 1;
        }
        const bars = @as(u32, @intFromBool(system.bar_of(false) != null)) +
            @intFromBool(system.bar_of(true) != null);
        if (index + bars != primitives.len) return error.RowsLeft;
    }

    /// What an app is told of the first row that is seen, also between two frames.
    fn check_place(system: *ScrollSystem) !void {
        const place = system.frame.row_place(.{ .view = handle_of(1), .key = list_key }) orelse {
            return if (system.count_shown == 0) {} else error.NoPlace;
        };
        if (place.number < 0 or place.number >= system.count_shown) return error.PlaceElsewhere;
        const height: f64 = system.page.row_height;
        const offset = system.list.offset;
        const doubt = 0.6 + 1e-6 * system.list.offset_max();
        const said = height * @as(f64, @floatFromInt(place.number)) + place.hidden;
        if (@abs(said - offset) > doubt) return error.PlaceElsewhere;
        // Right after `reveal_row` it may be past the rows of the last frame.
        const is_last = place.number == system.count_shown - 1;
        if (place.hidden < 0) return error.PlaceElsewhere;
        if (place.hidden > height and !is_last) return error.PlaceElsewhere;
        if (place.hidden > 1) system.note(.row_cut_above);
        const left = system.list.offset_max() - offset;
        // Half a pixel is as good as nothing, and there a rounding decides.
        if (@abs(left - 0.5) < 0.1) return;
        if (place.is_at_end != (left < 0.5)) return error.PlaceForgetsTheEnd;
        if (place.is_at_end) system.note(.is_at_the_end);
    }

    /// After every row, the one that goes down first.
    fn check_bars(system: *ScrollSystem) !void {
        const primitives = system.frame.scene.items();
        var index = primitives.len;
        for ([_]bool{ true, false }) |is_across| {
            const bar = system.bar_of(is_across) orelse continue;
            if (index == 0) return error.NoBar;
            index -= 1;
            const primitive = primitives[index];
            if (!std.meta.eql(primitive.color, bar_color)) return error.NoBar;
            const start = primitive.bounds[if (is_across) 0 else 1];
            if (@abs(start - bar.start) > 0.1) return error.BarElsewhere;
        }
        if (primitives.len - index == 2) system.note(.two_bars);
    }
};
