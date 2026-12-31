//! A list whose rows have any height, such as a chat. The model knows all the heights and where
//! each row should be. The frame only measures the few that it describes, and it must agree.
//!
//! Where the frame has to guess, because it goes over rows that nobody measured, the model checks
//! what can be known, and goes on from there.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const stdx = @import("stdx");

const width = 100;
const header = 30;
const list_key = 2;
/// Of the window. Less than this could show only what separates two rows.
const seen_least = header + 8;
const rows_max = 4_096;
const seen_max = 512;
const salts_count = 32;
/// Rows are described so many at a time.
const group = 8;

const bar_color: scene.Color = .{ .red = 9, .green = 9, .blue = 9, .alpha = 99 };

/// What the app has.
const Chat = struct {
    window: f32 = 200,
    /// Above the rows and below them. It goes away with them.
    padding: f32 = 0,
    /// Its rows are at the bottom when they do not fill it, as in a chat.
    is_low: bool = false,
    least: f32,
    gap: f32,
    stays: core.Stays,
    numbered_from: i64 = 0,
    count: u32,
    /// As an app does that never takes it back.
    opens_at: ?core.RowPlace = null,
    is_away: bool = false,
    /// Each one changes a few rows, everywhere in the list.
    salts: [salts_count]u8 = @splat(0),
    /// Rows have other heights in each one, as texts do when they take other lines.
    breadth: u8 = 0,

    fn height_of(chat: *const Chat, number: i64) f32 {
        const salt = chat.salts[@intCast(@mod(number, salts_count))];
        const mix = std.hash.int(@as(u64, @bitCast(number *% 1_000 + salt)) ^
            (@as(u64, chat.breadth) << 40));
        const more: f32 = switch (mix % 40) {
            0...9 => 0,
            10...37 => @as(f32, @floatFromInt((mix >> 8) % 700)) / 10,
            38 => 300,
            else => 900,
        };
        return chat.least + more;
    }

    fn box(chat: *const Chat) f32 {
        return @max(0, chat.window - header);
    }

    fn seen(chat: *const Chat) f32 {
        return @max(0, chat.box() - 2 * chat.padding);
    }
};

const Aim = union(enum) {
    part: f64,
    first: i64,
    last: i64,
    at: core.RowPlace,
};

pub const RowsSystem = struct {
    pub const name = "rows";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "rows_are_where_they_should",
        "nothing_jumps",
        "stays_at_the_end",
        "few_rows_are_described",
        "a_turn_brings_what_it_lacks",
        "bar_follows",
        "opens_where_it_was_left",
        "asked_row_is_one_of_the_new_ones",
    };
    pub const Event = union(enum) {
        wheel: i32,
        /// In thousandths of what the bar can go.
        drag: i32,
        reveal: u32,
        /// New rows after the others, or before them.
        newer: u8,
        older: u8,
        forget_oldest: u8,
        count: u32,
        change: u8,
        breadth: u8,
        resize: u16,
        /// The list goes and comes back, with so many rows more after the others.
        leave: u8,
        show,
    };
    pub const Options = struct {
        least: f32,
        gap: f32,
        stays: core.Stays,
        count: u32,
        padding: f32 = 0,
        is_low: bool = false,
    };
    pub const Situation = enum {
        moved,
        moved_far,
        nothing_moved,
        two_rows_could_stay,
        dragged,
        dragged_far,
        revealed_here,
        revealed_far,
        revealed_among_new_rows,
        stayed_at_the_end,
        older_above,
        grew_above,
        covered_by_one_row,
        empty_list,
        everything_fits,
        described_nothing,
        described_again,
        turned_to_new_rows,
        opened_again,
        opened_at_its_end,
        opened_without_rows,
        asked_during_an_aim,
        rows_at_the_bottom,
    };

    frame: core.Frame,
    chat: Chat,
    /// The heights as of the last frame: where each row starts, and where the last one ends.
    tops: []f64,
    laid: struct {
        count: u32 = 0,
        numbered_from: i64 = 0,
        /// Of the list without its padding, and with it.
        seen: f32 = 0,
        box: f32 = 0,
    } = .{},
    offset: f64 = 0,
    /// The row that should stay where it is, and how far from the start of what is seen.
    held: ?struct { number: i64, distance: f64, part: ?f64 } = null,
    is_at_end: bool = true,
    aim: ?Aim = null,
    /// A row that was asked for since the rows changed, by its index in what the app has now.
    wish: ?u32 = null,
    /// The list came back and was not shown with rows yet, so where it was left still counts.
    is_opening: bool = false,
    /// The frame had to guess, so only it knows where this is.
    is_guess: bool = false,
    /// Two rows could be the one that stays, and only a rounding in 32 bits decides.
    is_tie: bool = false,
    /// Which way it guessed, compared with `offset_before`.
    guess_goes: f64 = 0,
    offset_before: f64 = 0,
    described: core.Builder.Range = .{ .first = 0, .end = 0 },
    described_count: u32 = 0,
    /// Where the first row was in the first frame of the last `build`, and which one it was.
    row_first: ?struct { color: scene.Color, place: f32 } = null,
    /// How tall the window or the list was then.
    described_for: f32 = 0,
    /// The tallest that the window was when the wheel turned, since the last `show`. Up to there
    /// the rows that were passed are described, also when it is lower by now.
    turned_for: f32 = 0,
    has_shown: bool = false,
    has_changed: bool = false,
    /// Since the last `show` nothing happened but turns of the wheel.
    has_only_turned: bool = false,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        const heights = [_]f32{ 8, 20, 33.3 };
        var options: Options = .{
            .least = heights[prng.below(heights.len)],
            .gap = if (prng.chance(50)) 0 else 3,
            .stays = if (prng.chance(50)) .at_its_start else .at_its_end,
            .count = random_count(prng),
        };
        // It came later. A number of its own would change what every seed does.
        options.padding = if (options.count % 3 == 1) 3 else 0;
        options.is_low = options.count % 5 < 2;
        return options;
    }

    fn random_count(prng: *stdx.Prng) u32 {
        return switch (prng.below(10)) {
            0 => 0,
            1...3 => prng.below(12),
            4...8 => prng.below(300),
            else => prng.below(rows_max),
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !RowsSystem {
        const chat: Chat = .{
            .least = options.least,
            .gap = options.gap,
            .stays = options.stays,
            .count = options.count,
            .padding = options.padding,
            .is_low = options.is_low,
        };
        var system: RowsSystem = .{
            .frame = try .init(arena, .{
                .nodes = seen_max + 8,
                .views = 1,
                .entities = 1,
                .descriptions = seen_max + 8,
                .text_size = 0,
                .texts = 1,
                .glyphs = 16,
                .keys = 1,
                .scrolls = 1,
                .blocks = 64,
                .primitives = seen_max,
                .hit_areas = seen_max + 8,
            }, .{ .width = width, .height = chat.window }),
            .chat = chat,
            .tops = try arena.alloc(f64, rows_max + 1),
            .situations = situations,
        };
        system.tops[0] = 0;
        system.frame.set_root(view);
        return system;
    }

    const view: stdx.Handle = .{ .index = 0, .generation = 1 };

    fn note(system: *RowsSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    pub fn random_event(_: *const RowsSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...29 => .{ .wheel = random_distance(prng) },
            30...35 => .{ .drag = @as(i32, @intCast(prng.below(2_001))) - 1_000 },
            36...41 => .{ .reveal = prng.below(if (prng.chance(50)) 20 else rows_max) },
            42...46 => .{ .newer = @intCast(prng.between(1, 20)) },
            47...50 => .{ .older = @intCast(prng.between(1, 60)) },
            51...52 => .{ .forget_oldest = @intCast(prng.between(1, 60)) },
            53 => .{ .count = random_count(prng) },
            54...58 => .{ .change = @intCast(prng.below(salts_count)) },
            59...60 => .{ .breadth = @intCast(prng.below(4)) },
            61...63 => .{ .resize = @intCast(prng.between(seen_least, 500)) },
            64...67 => .{ .leave = @intCast(prng.below(4)) },
            else => .show,
        };
    }

    fn random_distance(prng: *stdx.Prng) i32 {
        const reach: u32 = switch (prng.below(8)) {
            0...4 => 60,
            5...6 => 500,
            else => 200_000,
        };
        const distance: i32 = @intCast(prng.below(reach) + 1);
        return if (prng.chance(50)) -distance else distance;
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .wheel => |distance| if (@abs(distance) > 1)
                .{ .wheel = @divTrunc(distance, 2) }
            else
                null,
            .drag => |part| if (@abs(part) > 1) .{ .drag = @divTrunc(part, 2) } else null,
            .reveal => |row| if (row > 0) .{ .reveal = row / 2 } else null,
            .newer => |count| if (count > 1) .{ .newer = count / 2 } else null,
            .older => |count| if (count > 1) .{ .older = count / 2 } else null,
            .forget_oldest => |count| if (count > 1) .{ .forget_oldest = count / 2 } else null,
            .count => |count| if (count > 0) .{ .count = count / 2 } else null,
            .change => |salt| if (salt > 0) .{ .change = salt / 2 } else null,
            .breadth => |breadth| if (breadth > 0) .{ .breadth = breadth - 1 } else null,
            .resize => |height| if (height > seen_least)
                .{ .resize = @max(seen_least, height / 2) }
            else
                null,
            .leave => |count| if (count > 0) .{ .leave = count - 1 } else null,
            .show => null,
        };
    }

    pub fn apply(system: *RowsSystem, _: std.mem.Allocator, event: Event) !u64 {
        const chat = &system.chat;
        if (event != .wheel and event != .show) system.has_only_turned = false;
        switch (event) {
            .wheel => |distance| system.turn(@floatFromInt(distance)),
            .drag => |part| try system.drag(@as(f64, @floatFromInt(part)) / 1_000),
            .reveal => |row| system.reveal(row),
            .newer => |count| {
                chat.count = @min(chat.count + count, rows_max);
                system.edit();
            },
            .older => |count| {
                const more = @min(count, rows_max - chat.count);
                chat.count += more;
                chat.numbered_from -= more;
                system.edit();
            },
            .forget_oldest => |count| {
                const fewer = @min(count, chat.count);
                chat.count -= fewer;
                chat.numbered_from += fewer;
                system.edit();
            },
            .count => |count| {
                chat.count = count;
                system.edit();
            },
            .change => |salt| {
                chat.salts[salt] +%= 1;
                system.edit();
            },
            .breadth => |breadth| {
                chat.breadth = breadth;
                system.edit();
            },
            .resize => |height| {
                chat.window = @floatFromInt(height);
                system.frame.resize(.{ .width = width, .height = chat.window });
            },
            .leave => |count| try system.leave(count),
            .show => try system.show(),
        }
        return @intFromFloat(@max(0, system.offset) * 8);
    }

    fn edit(system: *RowsSystem) void {
        system.frame.mark(view);
        system.has_changed = true;
    }

    // What the user does, over what was shown last.

    fn total(system: *const RowsSystem) f64 {
        return system.tops[system.laid.count];
    }

    /// Of the rows, when they are at the bottom and do not fill what is seen.
    fn room_above(system: *const RowsSystem) f64 {
        return if (system.chat.is_low) @max(0, system.laid.seen - system.total()) else 0;
    }

    fn offset_max(system: *const RowsSystem) f64 {
        // Less is what a layout rounds.
        const room = system.total() - system.laid.seen;
        return if (room >= 0.5) room else 0;
    }

    /// The frame counts in 32 bits, so a list that is this much longer may scroll or not.
    fn may_scroll(system: *const RowsSystem) bool {
        return @abs(system.total() - system.laid.seen - 0.5) < 0.01;
    }

    fn turn(system: *RowsSystem, distance: f64) void {
        if (!system.has_shown) return;
        system.turned_for = @max(system.turned_for, system.chat.window, system.laid.seen);
        system.frame.scroll(width / 2, header + 0.5, .{ .x = 0, .y = @floatCast(distance) });
        if (system.laid.seen == 0) return;
        if (system.is_opening) return system.note(.nothing_moved);
        const was_guess = system.is_guess or system.aim != null;
        const before = system.offset;
        system.offset += distance;
        // After a guess nobody knows how far the ends are.
        if (!was_guess) {
            const block = system.described;
            if (block.first == 0) system.offset = @max(0, system.offset);
            if (block.end == system.laid.count) {
                system.offset = @min(system.offset, system.offset_max());
            }
            // The frame may have gone the half point that is left.
            system.is_tie = system.is_tie or system.may_scroll();
            if (system.offset == before) return system.note(.nothing_moved);
        }
        system.aim = null;
        system.hold(was_guess);
        system.note(if (system.is_guess) .moved_far else .moved);
        // All that it moved since it was painted, not only this time.
        const moved = system.offset - system.offset_before;
        if (system.is_guess) system.guess_goes = if (was_guess) 0 else moved;
    }

    /// The row that stays where it is, as the frame can know it.
    fn hold(system: *RowsSystem, was_guess: bool) void {
        const block = system.described;
        const laid = &system.laid;
        system.is_at_end = !was_guess and block.end == laid.count and
            system.offset >= system.offset_max() - 0.5;
        system.is_guess = was_guess;
        if (laid.count == 0) system.held = null;
        if (laid.count == 0 or was_guess) return;
        const tallest = @max(laid.seen, system.chat.window);
        const top = system.tops[block.first];
        const bottom = system.tops[block.end];
        var row: u32 = block.first;
        var covers = false;
        system.is_tie = system.is_tie_here(tallest);
        if (system.offset < top) {
            system.is_guess = top - system.offset > tallest and block.first > 0;
        } else if (system.offset >= bottom and block.end < laid.count) {
            system.is_guess = system.offset - bottom > tallest;
            row = block.end;
        } else {
            while (row + 1 < block.end) : (row += 1) {
                if (system.tops[row] >= system.offset - 0.5) break;
                if (system.tops[row + 1] >= system.offset + laid.seen - 0.5) break;
            }
            // Only the end of the last one that is here is seen, so the next one is seen too.
            const is_above = system.tops[row] < system.offset - 0.5;
            const is_next_seen = system.tops[row + 1] < system.offset + laid.seen - 0.5;
            if (is_above and is_next_seen and row + 1 < laid.count) row += 1;
            covers = is_above and !is_next_seen;
        }
        system.held = .{
            .number = laid.numbered_from + row,
            // On the screen, also when it is at the bottom because there are few.
            .distance = system.tops[row] - system.offset + system.room_above(),
            .part = if (covers) (system.offset - system.tops[row]) /
                (system.tops[row + 1] - system.tops[row]) else null,
        };
    }

    fn drag(system: *RowsSystem, part: f64) !void {
        if (!system.has_shown) return;
        const bar = system.bar_shown() orelse return;
        const middle = bar.start + bar.size / 2;
        const x = width - 4;
        const grabbed = system.frame.thumb_at(x, middle) orelse return error.NoBar;
        const moved: f32 = @floatCast(part * bar.travel());
        const entry = system.frame.tree.scrolls.find(.{ .view = view, .key = list_key }).?;
        const is_whole = entry.down.is_known();
        const offset = entry.down.offset;
        system.frame.drag_thumb(grabbed, x, middle + moved);
        if (is_whole) {
            if (offset == entry.down.offset) return;
            // Both know all of it, but the bar only knows in 32 bits how far it goes.
            const further = moved / bar.travel() * system.offset_max();
            const wanted = std.math.clamp(system.offset + further, 0, system.offset_max());
            system.offset += entry.down.offset - offset;
            if (@abs(system.offset - wanted) > 1) return error.DraggedElsewhere;
            system.hold(false);
            return system.note(.dragged);
        }
        if (entry.measured.aim == null) return;
        const wanted = std.math.clamp(grabbed.done + moved / bar.travel(), 0, 1);
        system.aim = .{ .part = wanted };
        system.is_guess = false;
        system.is_at_end = false;
        system.note(.dragged_far);
    }

    fn reveal(system: *RowsSystem, row: u32) void {
        const laid = &system.laid;
        const count = if (system.has_changed) system.chat.count else laid.count;
        if (!system.has_shown or row >= count) return;
        const is_waiting = system.frame.tree.marked_count > 0;
        system.frame.reveal_row(.{ .list = .{ .view = view, .key = list_key }, .row = row });
        if (is_waiting) {
            system.wish = row;
            if (system.has_changed) system.note(.revealed_among_new_rows);
            return;
        }
        const block = system.described;
        const number = laid.numbered_from + row;
        if (row < block.first or row >= block.end) {
            system.aim = if (row < block.first) .{ .first = number } else .{ .last = number };
            system.is_guess = false;
            system.is_at_end = false;
            return system.note(.revealed_far);
        }
        if (system.is_guess or system.aim != null) {
            system.aim = null;
            system.is_guess = true;
            system.guess_goes = 0;
            system.is_at_end = false;
            return;
        }
        const before = system.offset;
        const bottom = system.bottom_of(row);
        if (bottom > system.offset + laid.seen) system.offset = bottom - laid.seen;
        if (system.tops[row] < system.offset) system.offset = system.tops[row];
        if (system.offset != before) system.hold(false);
        system.note(.revealed_here);
    }

    /// Reads where it is, stops showing the list, and opens it there.
    fn leave(system: *RowsSystem, newer: u8) !void {
        const chat = &system.chat;
        const laid = &system.laid;
        // After a guess nobody knows where it is, nor whether the frame had to guess after a tie.
        if (!system.has_shown or system.is_guess or system.is_tie) return;
        const id: core.ElementId = .{ .view = view, .key = list_key };
        if (system.aim) |aim| return system.check_aim(aim, system.frame.row_place(id));
        const place = system.frame.row_place(id) orelse {
            if (laid.count > 0) return error.NoPlace;
            return;
        };
        const row = place.number - laid.numbered_from;
        if (row < 0 or row >= laid.count) return error.PlaceElsewhere;
        const offset = system.tops[@intCast(row)] + place.hidden;
        if (@abs(offset - system.offset) > 0.6) return error.PlaceElsewhere;
        chat.is_away = true;
        system.wish = null;
        system.edit();
        try system.build();
        if (system.frame.row_place(id) != null) return error.PlaceOfNothing;
        chat.is_away = false;
        chat.opens_at = place;
        chat.count = @min(chat.count + newer, rows_max);
        system.edit();
        const goes_to_end = place.is_at_end and chat.stays == .at_its_end;
        system.is_at_end = goes_to_end;
        system.aim = if (goes_to_end) null else .{ .at = place };
        system.is_opening = true;
        system.held = null;
        system.note(if (goes_to_end) .opened_at_its_end else .opened_again);
        try system.show();
        // Nobody sees it somewhere else before.
        const items = system.frame.scene.items();
        if (items.len == 0) return;
        const first = system.row_first orelse return error.OpenedElsewhere;
        const has_moved = @abs(first.place - items[0].bounds[1]) > 0.1;
        if (has_moved or !std.meta.eql(first.color, items[0].color)) return error.OpenedElsewhere;
    }

    /// Before the frame that goes there, the list is said to be there already.
    fn check_aim(system: *RowsSystem, aim: Aim, said: ?core.RowPlace) !void {
        const laid = &system.laid;
        const place = said orelse return if (laid.count == 0) {} else error.NoPlace;
        const row = place.number - laid.numbered_from;
        switch (aim) {
            .first, .last => |number| if (place.number != number) return error.PlaceElsewhere,
            .at => |at| if (!std.meta.eql(place, at)) return error.PlaceElsewhere,
            .part => |part| {
                const wanted = part * @as(f64, @floatFromInt(laid.count));
                const start: f64 = @floatFromInt(row);
                // The last row is also what comes after it, and the bar goes in 32 bits.
                const is_there = start <= wanted + 0.01 and wanted <= start + 1.01;
                if (!is_there) return error.PlaceElsewhere;
            },
        }
        system.note(.asked_during_an_aim);
    }

    /// What separates two rows belongs to the first one.
    fn bottom_of(system: *const RowsSystem, row: u32) f64 {
        return system.tops[row + 1];
    }

    // What the app says.

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        const system: *RowsSystem = @ptrCast(@alignCast(context));
        const chat = &system.chat;
        try builder.open(.{
            .style = .{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } },
        });
        try builder.leaf(.{ .style = .{ .height = .{ .points = header }, .shrink = 0 } });
        if (chat.is_away) return builder.close();
        const rows = try builder.open_measured_rows(.{
            .key = list_key,
            .style = .{
                .grow = 1,
                .basis = .{ .points = 0 },
                .min_height = .{ .points = 0 },
                .gap = chat.gap,
                .padding = .{ .top = chat.padding, .bottom = chat.padding },
                .justify_content = if (chat.is_low) .end else .start,
            },
            .scroll = &.{ .thumb = bar_color },
        }, .{
            .count = chat.count,
            .least_height = chat.least,
            .numbered_from = chat.numbered_from,
            .stays = chat.stays,
            .opens_at = chat.opens_at,
        });
        system.described_count += 1;
        system.described = rows;
        system.described_for = @max(chat.window, system.laid.seen);
        for (rows.first..rows.end) |index| {
            const number = chat.numbered_from + @as(i64, @intCast(index));
            const height = chat.height_of(number);
            try builder.leaf(.{
                .key = @bitCast(number +% (1 << 40)),
                // The lowest ones count on the list to be as tall as it said.
                .style = .{ .height = .{
                    .points = if (height == chat.least) 1 else height,
                } },
                .fill = color_of(number),
            });
        }
        builder.close();
        builder.close();
    }

    fn color_of(number: i64) scene.Color {
        const bits: u64 = @bitCast(number);
        return .{
            .red = @truncate(bits),
            .green = @truncate(bits >> 8),
            .blue = @truncate(bits >> 16),
        };
    }

    // What is shown.

    fn show(system: *RowsSystem) !void {
        const described_before = system.described_count;
        const rows_before = system.described;
        const is_known = system.has_only_turned and !system.is_guess and !system.is_tie and
            system.aim == null and system.wish == null;
        const moved = @abs(system.offset - system.offset_before);
        try system.build();
        system.lay_out();
        const chat = &system.chat;
        const tallest = @max(system.described_for, system.turned_for);
        system.turned_for = 0;
        const enough = 3 * (tallest + 2) / chat.least + 24;
        const count: f32 = @floatFromInt(system.described.end - system.described.first);
        const times = system.described_count - described_before;
        // Those of before cost nothing, and to take them away would be work.
        if (times > 0 and count > enough) return error.TooManyRows;
        if (times == 0) system.note(.described_nothing);
        if (times > 1) system.note(.described_again);
        if (times > 2) return error.DescribedTooOften;
        if (times == 1 and is_known) try system.check_new_rows(rows_before, moved);
        try system.check();
        try system.check_wish();
        system.has_shown = true;
        system.has_changed = false;
        system.has_only_turned = true;
        system.is_guess = false;
        system.is_tie = false;
        if (chat.count > 0) system.is_opening = false;
        if (!system.is_opening) system.aim = null;
        system.hold(false);
        // Where it was left is what counts, and not the end of an empty list.
        if (system.aim != null) system.is_at_end = false;
    }

    /// How tall the rows that were here are was known, so only what came into sight is a guess.
    fn check_new_rows(system: *RowsSystem, before: core.Builder.Range, moved: f64) !void {
        const now = system.described;
        // There the list describes what it needs to go back and be full.
        if (now.first == 0 or now.end == system.laid.count) return;
        const more: f64 = @floatFromInt((before.first -| now.first) + (now.end -| before.end));
        if (more > 0) system.note(.turned_to_new_rows);
        if (more > (moved + 2) / system.chat.least + 1 + group) return error.TooManyNewRows;
    }

    fn build(system: *RowsSystem) !void {
        const source: core.Source = .{ .context = system, .describe = &describe };
        for (0..4) |times| switch (system.frame.build(source)) {
            .prepared => |number| {
                const items = system.frame.scene.items();
                if (times == 0) system.row_first = if (items.len == 0) null else .{
                    .color = items[0].color,
                    .place = items[0].bounds[1],
                };
                system.frame.submit(number);
                if (!system.frame.present(number)) return error.NotPresented;
            },
            .nothing => return,
            .refused => return error.Refused,
        };
        return error.NeverRests;
    }

    /// Where everything should be now, with the row that was asked for in sight.
    fn lay_out(system: *RowsSystem) void {
        system.lay_out_rows();
        const row = system.wished() orelse return;
        const is_dragged = if (system.aim) |aim| aim == .part else false;
        system.aim = null;
        system.is_opening = false;
        if (is_dragged) system.is_guess = true;
        // `check_wish` looks at it when nobody knows where the list was.
        if (system.is_guess) {
            system.guess_goes = 0;
            system.is_at_end = false;
            return;
        }
        const before = system.offset;
        const seen = system.laid.seen;
        system.offset = @max(before, system.bottom_of(row) - seen);
        system.offset = @min(system.offset, system.tops[row]);
        if (system.offset != before) system.is_at_end = false;
    }

    /// Null while there are no rows. It waits for them.
    fn wished(system: *const RowsSystem) ?u32 {
        const row = system.wish orelse return null;
        return if (system.laid.count == 0) null else @min(row, system.laid.count - 1);
    }

    /// The row that was asked for is whole, or its start is what is seen.
    fn check_wish(system: *RowsSystem) !void {
        const row = system.wished() orelse return;
        system.wish = null;
        const seen = system.laid.seen;
        if (seen < 1) return;
        // Painted on whole pixels, and half a unit from the end is at the end.
        const doubt = 1.1;
        const top = system.tops[row] - system.offset;
        const bottom = system.bottom_of(row) - system.offset;
        const is_whole = top >= -doubt and bottom <= seen + doubt;
        if (!is_whole and @abs(top) > doubt) return error.AskedRowUnseen;
    }

    fn lay_out_rows(system: *RowsSystem) void {
        const chat = &system.chat;
        const laid = &system.laid;
        const before = laid.numbered_from;
        var top: f64 = 0;
        for (0..chat.count) |index| {
            system.tops[index] = top;
            const number = chat.numbered_from + @as(i64, @intCast(index));
            top += chat.height_of(number);
            if (index + 1 < chat.count) top += chat.gap;
        }
        system.tops[chat.count] = top;
        laid.* = .{
            .count = chat.count,
            .numbered_from = chat.numbered_from,
            .seen = chat.seen(),
            .box = chat.box(),
        };
        if (chat.count == 0) {
            system.is_guess = false;
            if (!system.is_opening) system.aim = null;
            if (system.aim != null) system.note(.opened_without_rows);
            system.offset = 0;
            return system.note(.empty_list);
        }
        if (system.offset_max() == 0) system.note(.everything_fits);
        if (system.aim) |aim| {
            system.offset = switch (aim) {
                // Only the bar says whether this is right.
                .part => return,
                .first => |number| system.tops[system.index_of(number)],
                .at => |at| at: {
                    const row = system.index_of(at.number);
                    // That one is gone.
                    if (chat.numbered_from + row != at.number) break :at system.tops[row];
                    const height = system.bottom_of(row) - system.tops[row];
                    break :at system.tops[row] + @min(at.hidden, height);
                },
                .last => |number| last: {
                    const row = system.index_of(number);
                    const bottom = system.bottom_of(row);
                    break :last @min(system.tops[row], bottom - laid.seen);
                },
            };
        } else if (system.is_at_end and chat.stays == .at_its_end) {
            system.offset = system.offset_max();
            system.note(.stayed_at_the_end);
        } else if (system.is_guess) {
            return;
        } else if (system.held) |held| {
            const row = held.number - chat.numbered_from;
            const offset = system.offset;
            system.offset = if (row < 0)
                0
            else if (row >= chat.count)
                system.offset_max()
            else
                system.place_of(@intCast(row), held.distance, held.part);
            if (before > chat.numbered_from and row > 0) system.note(.older_above);
            if (before == chat.numbered_from and offset != system.offset) system.note(.grew_above);
        }
        system.offset = std.math.clamp(system.offset, 0, system.offset_max());
    }

    /// The frame counts in 32 bits from another origin, so one of these may go either way.
    fn is_tie_here(system: *const RowsSystem, tallest: f64) bool {
        const block = system.described;
        const offset = system.offset;
        const near = 0.01;
        // Whether it is at its end, and whether what is not here is so far that it is a guess.
        const room = system.total() - system.laid.seen;
        if (@abs(room - 0.5 - offset) < near or system.may_scroll()) return true;
        if (@abs(system.tops[block.first] - offset - tallest) < near) return true;
        if (@abs(offset - system.tops[block.end] - tallest) < near) return true;
        return for (system.tops[block.first .. block.end + 1]) |place| {
            if (@abs(place - offset + 0.5) < near) break true;
            if (@abs(place - offset - system.laid.seen + 0.5) < near) break true;
        } else false;
    }

    fn place_of(system: *RowsSystem, row: u32, distance: f64, part: ?f64) f64 {
        const top = system.tops[row];
        const bottom = system.tops[row + 1];
        // It was so tall that nothing else was seen, and now it is not. The same part of it is.
        const more = top - distance + system.laid.seen - bottom - 0.5;
        const is_lower = more > 0;
        if (part != null and @abs(more) < 0.01) system.is_tie = true;
        return if (is_lower and part != null) top + part.? * (bottom - top) else top - distance;
    }

    fn index_of(system: *const RowsSystem, number: i64) u32 {
        const row = number - system.chat.numbered_from;
        return @intCast(std.math.clamp(row, 0, system.chat.count - 1));
    }

    const Bar = struct {
        start: f32,
        size: f32,
        room: f32,

        fn travel(bar: Bar) f32 {
            return bar.room - bar.size;
        }

        fn done(bar: Bar) f32 {
            return (bar.start - header - 2) / bar.travel();
        }
    };

    fn bar_shown(system: *const RowsSystem) ?Bar {
        const primitives = system.frame.scene.items();
        if (primitives.len == 0) return null;
        const last = &primitives[primitives.len - 1];
        if (!std.meta.eql(last.color, bar_color)) return null;
        return .{
            .start = last.bounds[1],
            .size = last.bounds[3],
            .room = system.laid.box - 4,
        };
    }

    fn check(system: *RowsSystem) !void {
        const laid = &system.laid;
        const primitives = system.frame.scene.items();
        const bar = system.bar_shown();
        const rows = primitives[0 .. primitives.len - @intFromBool(bar != null)];
        const has_bar = system.offset_max() > 0 and laid.box >= 12;
        if (!system.may_scroll() and (bar != null) != has_bar) return error.BarOrNot;
        if (laid.count == 0 or laid.seen < 1) {
            if (laid.count == 0 and rows.len > 0) return error.RowsLeft;
            system.offset = @min(system.offset, system.offset_max());
            return;
        }
        if (rows.len == 0) return error.RowMissing;
        const first = system.find_row(rows[0].color) orelse return error.UnknownRow;
        const room = system.room_above();
        if (room > 0) system.note(.rows_at_the_bottom);
        const start = rows[0].bounds[1] - header - system.chat.padding;
        try system.check_place(first, start - room);
        try system.check_rows(first, rows);
        if (rows.len == 1 and rows[0].bounds[3] >= laid.seen) system.note(.covered_by_one_row);
        if (bar) |shown| try system.check_bar(shown);
    }

    /// Only the rows that are described can be seen.
    fn find_row(system: *const RowsSystem, color: scene.Color) ?u32 {
        for (system.described.first..system.described.end) |index| {
            const row: u32 = @intCast(index);
            if (std.meta.eql(color, color_of(system.laid.numbered_from + row))) return row;
        }
        return null;
    }

    /// The list is where it should be, or where it may be if nobody could know.
    fn check_place(system: *RowsSystem, first: u32, place: f64) !void {
        const painted = system.tops[first] - place;
        // Painted on whole pixels.
        const longest = if (system.may_scroll()) 0.5 else system.offset_max();
        if (painted < -0.6 or painted > longest + 0.6) return error.BeyondItsEnd;
        const is_dragged = if (system.aim) |aim| aim == .part else false;
        const is_free = system.is_guess or system.is_tie or is_dragged or system.may_scroll();
        const stays = system.is_at_end and system.chat.stays == .at_its_end;
        // Half a unit from the end is at the end.
        const doubt: f64 = if (stays) 1.1 else 0.6;
        if (system.is_tie) system.note(.two_rows_could_stay);
        if (!is_free and @abs(painted - system.offset) > doubt) {
            return if (stays) error.LeftTheEnd else error.Jumped;
        }
        if (system.is_guess and !system.has_changed) {
            const moved = painted - system.offset_before;
            const is_back = moved * system.guess_goes < 0 and @abs(moved) > 0.6;
            // In a window that grew, its end is further up than where it was.
            const is_at_last = painted >= system.offset_max() - 0.6;
            if (is_back and !is_at_last) return error.WentBack;
        }
        // What the frame has and does not paint is less than a pixel. It goes on from there.
        const id: core.ElementId = .{ .view = view, .key = list_key };
        const down = &system.frame.tree.scrolls.find(id).?.down;
        system.offset = painted + (down.offset - down.painted);
        system.offset_before = system.offset;
    }

    /// Each row is under the one before, and there is no hole.
    fn check_rows(
        system: *const RowsSystem,
        first: u32,
        rows: []const scene.Primitive,
    ) !void {
        const start = @as(f64, rows[0].bounds[1]);
        if (first > 0 and start > header + 0.1 + system.chat.gap) return error.RowMissing;
        for (rows, first..) |*primitive, index| {
            if (index >= system.laid.count) return error.RowsLeft;
            const number = system.laid.numbered_from + @as(i64, @intCast(index));
            if (!std.meta.eql(primitive.color, color_of(number))) return error.OtherRow;
            const place = start + system.tops[index] - system.tops[first];
            if (@abs(primitive.bounds[1] - place) > 0.1) return error.RowElsewhere;
            const height = system.chat.height_of(number);
            if (@abs(primitive.bounds[3] - height) > 0.1) return error.OtherHeight;
        }
        const end = first + rows.len;
        if (end == system.laid.count) return;
        const bottom = start + system.tops[end] - system.tops[first];
        if (bottom < system.chat.window - 0.1) return error.RowMissing;
    }

    fn check_bar(system: *const RowsSystem, bar: Bar) !void {
        if (bar.travel() <= 0) return;
        const done = bar.done();
        const pixel = 1 / bar.travel() + 0.001;
        if (done < -0.001 or done > 1.001) return error.BarElsewhere;
        if (system.offset < 0.5 and done > pixel) return error.BarElsewhere;
        const is_last = system.offset > system.offset_max() - 0.5;
        if (is_last and done < 1 - pixel) return error.BarElsewhere;
        const aim = system.aim orelse return;
        if (aim != .part) return;
        // Unless now it is all here, and then it goes by distance and not by rows.
        if (system.described.first == 0 and system.described.end == system.laid.count) return;
        if (@abs(done - aim.part) > pixel) return error.BarLeftThePointer;
    }
};
