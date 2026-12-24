//! A mouse over a page whose rows come, go and change places, with frames that arrive late.
//!
//! The model knows each row by a number that is never used again, and from the last frame shown it
//! works out what the mouse is over. Then it says which color everything has, and who was told that
//! the mouse came and went (ADR 0043).

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

const rows_max = 6;
const row_height = 10;
const row_width = 80;
const button_width = 30;
const window_width = 100;
const window_height = 70;
const submitted_max = 2;

const dark: scene.Color = .{ .red = 1, .green = 0, .blue = 0 };
const bright: scene.Color = .{ .red = 2, .green = 0, .blue = 0 };
/// What the page gives to the icons in its own rows.
const pale: scene.Color = .{ .red = 3, .green = 0, .blue = 0 };

const Row = struct {
    /// It is also its key. The odd ones are views of their own.
    id: u32,
    /// Where its view is among the entities.
    entity: u32,
    changes: bool,
    has_button: bool,
    button_changes: bool,
    /// Whether it is told that the mouse came and went.
    hears: bool,
    /// When its button appeared for the last time.
    button_made: u64 = 0,

    fn handle(row: Row) stdx.Handle {
        return .{ .index = row.entity + 1, .generation = row.id };
    }

    /// Some of the rows that do not hear the mouse come and go say something else about it.
    fn has_keys(row: Row) bool {
        return row.hears or row.id % 4 >= 2;
    }

    fn is_view(row: Row) bool {
        return row.id % 2 == 1;
    }

    /// Whether the icon inside takes another color while the mouse is over the row.
    fn colors(row: Row) bool {
        return row.id % 3 == 0;
    }

    fn button_colors(row: Row) bool {
        return row.id % 5 < 2;
    }

    /// Whether the icon of the button ignores the colors of what is around the button.
    fn keeps(row: Row) bool {
        return row.id % 7 < 2;
    }

    fn is_lit(row: Row) bool {
        return row.changes or row.colors();
    }

    fn is_button_lit(row: Row) bool {
        return row.button_changes or row.button_colors();
    }
};

const Page = struct {
    rows: [rows_max]Row = undefined,
    count: u32 = 0,
    changes: bool = true,

    fn slice(page: *const Page) []const Row {
        return page.rows[0..page.count];
    }

    fn find(page: *const Page, id: u32) ?Row {
        return for (page.slice()) |row| {
            if (row.id == id) break row;
        } else null;
    }
};

/// Something that the mouse may be over.
const Thing = union(enum) {
    nothing,
    page,
    row: u32,
    button: struct { row: u32, made: u64 },
};

const Point = struct { x: u32, y: u32 };

/// Of the page, which always hears the mouse. The rows have smaller ones.
const page_key = std.math.maxInt(u32);

/// Who was told last that the mouse is over it.
const Told = struct { key: u32, is_hushed: bool = false };

pub const HoverSystem = struct {
    pub const name = "hover";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "lit_under_the_mouse",
        "icons_take_the_color_around",
        "hovering_describes_nothing",
        "still_mouse_draws_nothing",
        "told_who_is_under",
    };
    pub const Event = union(enum) {
        move: Point,
        leave,
        insert: struct { at: u32, looks: u32 },
        remove: u32,
        swap: struct { from: u32, to: u32 },
        /// Adds its button, or takes it away.
        toggle_button: u32,
        /// Whether it changes under the mouse.
        toggle_row: u32,
        toggle_page,
        /// Whether it hears the mouse.
        toggle_hearing: u32,
        /// Of any button.
        press,
        build,
        present,
    };
    pub const Options = struct { row_count: u32 };
    pub const Situation = enum {
        over_nothing,
        over_the_page,
        over_a_row,
        over_a_button,
        lit_three_deep,
        moved_under_a_still_mouse,
        gone_before_it_was_seen,
        gone_under_the_mouse,
        painted_alone,
        nothing_to_draw,
        told_row_came,
        told_page_came,
        told_under_a_still_mouse,
        told_nothing_after_a_press,
        inside_another_row,
        heard_only_around,
        icon_by_its_button,
        icon_by_its_row,
        icon_kept_its_color,
        icon_by_the_page,
    };

    frame: core.Frame,
    page: Page = .{},
    /// What the tree has.
    held: Page = .{},
    /// The frames that were given to the compositor, the oldest first.
    waiting: [submitted_max]Page = undefined,
    waiting_count: u32 = 0,
    number_last: u64 = 0,
    shown: ?Page = null,
    mouse: ?Point = null,
    over: Thing = .nothing,
    told: ?Told = null,
    insides: Insides = .{},
    /// The app said that something changed, or the mouse is over something else.
    is_edited: bool = true,
    is_moved: bool = false,
    was_asked: bool = false,
    builds: u64 = 0,
    id_next: u32 = 1,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .row_count = prng.below(rows_max + 1) };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !HoverSystem {
        var system: HoverSystem = .{
            .frame = try .init(arena, .{
                .nodes = 64,
                .views = rows_max * 2,
                .view_depth = 2,
                .entities = rows_max + 1,
                .descriptions = 64,
                .text_size = 1,
                .texts = 1,
                .glyphs = 16,
                .keys = rows_max * 2 + 1,
                .scrolls = 1,
                .blocks = 64,
                .primitives = 64,
                .hit_areas = 64,
            }, .{ .width = window_width, .height = window_height }),
            .situations = situations,
        };
        system.frame.set_root(.{ .index = 0, .generation = 1 });
        for (0..options.row_count) |index| system.insert(@intCast(index), @intCast(index * 5));
        return system;
    }

    fn note(system: *HoverSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    pub fn random_event(_: *const HoverSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...24 => .{ .move = .{
                .x = prng.below(window_width),
                .y = prng.below(window_height),
            } },
            25...26 => .leave,
            27...34 => .{ .insert = .{ .at = prng.below(rows_max), .looks = prng.below(16) } },
            35...41 => .{ .remove = prng.below(rows_max) },
            42...46 => .{ .swap = .{ .from = prng.below(rows_max), .to = prng.below(rows_max) } },
            47...52 => .{ .toggle_button = prng.below(rows_max) },
            53...56 => .{ .toggle_row = prng.below(rows_max) },
            57 => .toggle_page,
            58...60 => .{ .toggle_hearing = prng.below(rows_max) },
            61...62 => .press,
            63...81 => .build,
            else => .present,
        };
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .move => |point| {
                if (point.x == 0 and point.y == 0) return null;
                return .{ .move = .{ .x = point.x / 2, .y = point.y / 2 } };
            },
            .remove => |at| return if (at == 0) null else .{ .remove = at - 1 },
            .toggle_button => |at| return if (at == 0) null else .{ .toggle_button = at - 1 },
            .toggle_row => |at| return if (at == 0) null else .{ .toggle_row = at - 1 },
            .toggle_hearing => |at| return if (at == 0) null else .{ .toggle_hearing = at - 1 },
            .insert => |new| {
                if (new.at > 0) return .{ .insert = .{ .at = new.at - 1, .looks = new.looks } };
                return if (new.looks == 0) null else .{ .insert = .{ .at = 0, .looks = 0 } };
            },
            .swap, .leave, .toggle_page, .press, .build, .present => return null,
        }
    }

    pub fn apply(system: *HoverSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .move => |point| system.move(point),
            .leave => system.move(null),
            .insert => |new| system.insert(new.at, new.looks),
            .remove => |at| system.remove(at),
            .swap => |two| system.swap(two.from, two.to),
            .toggle_button => |at| if (at < system.page.count) {
                system.page.rows[at].has_button = !system.page.rows[at].has_button;
                system.mark_row(system.page.rows[at]);
            },
            .toggle_row => |at| if (at < system.page.count) {
                system.page.rows[at].changes = !system.page.rows[at].changes;
                system.mark_row(system.page.rows[at]);
            },
            .toggle_page => {
                system.page.changes = !system.page.changes;
                system.mark_page();
            },
            .toggle_hearing => |at| if (at < system.page.count) {
                system.page.rows[at].hears = !system.page.rows[at].hears;
                system.mark_row(system.page.rows[at]);
            },
            .press => try system.press(),
            .build => try system.build(),
            .present => system.present(),
        }
        try system.check_told(event);
        try system.check_insides();
        return @backingInt(system.over);
    }

    /// Who knows that the pointer is inside.
    const Insides = struct { row: ?u32 = null, page: ?u32 = null };

    // What the app does.

    fn mark_page(system: *HoverSystem) void {
        system.frame.mark(.{ .index = 0, .generation = 1 });
        system.is_edited = true;
    }

    fn mark_row(system: *HoverSystem, row: Row) void {
        if (!row.is_view()) return system.mark_page();
        system.frame.mark(row.handle());
        // If it was never described, the page is marked already.
        system.is_edited = true;
    }

    fn insert(system: *HoverSystem, at: u32, looks: u32) void {
        const page = &system.page;
        if (page.count == rows_max) return;
        const entity = for (0..rows_max) |entity| {
            for (page.slice()) |row| {
                if (row.entity == entity) break;
            } else break entity;
        } else unreachable;
        const place = @min(at, page.count);
        std.mem.copyBackwards(
            Row,
            page.rows[place + 1 .. page.count + 1],
            page.rows[place..page.count],
        );
        page.rows[place] = .{
            .id = system.id_next,
            .entity = @intCast(entity),
            .changes = looks & 1 == 0,
            .has_button = looks & 2 == 0,
            .button_changes = looks & 4 == 0,
            .hears = looks & 8 == 0,
        };
        system.id_next += 1;
        page.count += 1;
        system.mark_page();
    }

    fn remove(system: *HoverSystem, at: u32) void {
        const page = &system.page;
        if (at >= page.count) return;
        std.mem.copyForwards(
            Row,
            page.rows[at .. page.count - 1],
            page.rows[at + 1 .. page.count],
        );
        page.count -= 1;
        system.mark_page();
    }

    fn swap(system: *HoverSystem, from: u32, to: u32) void {
        if (from >= system.page.count or to >= system.page.count or from == to) return;
        std.mem.swap(Row, &system.page.rows[from], &system.page.rows[to]);
        system.mark_page();
    }

    fn source(system: *HoverSystem) core.Source {
        return .{ .context = system, .describe = &describe };
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        const system: *HoverSystem = @ptrCast(@alignCast(context));
        system.was_asked = true;
        if (view.index > 0) {
            return describe_row(builder, system.page.find(view.generation).?);
        }
        try builder.open(.{
            .key = page_key,
            .fill = dark,
            .hovered_fill = color_if(system.page.changes),
            .paint = &.{ .hovered_color = if (system.page.changes) pale else .transparent },
            .keys = &.{
                .on_hover = handler_for(core.Hovered, page_key),
                .on_inside = handler_for(core.Hovered, page_key),
            },
        });
        for (system.page.slice()) |row| {
            if (row.is_view()) {
                try builder.leaf(.{ .key = row.id, .view = row.handle() });
            } else try describe_row(builder, row);
        }
        builder.close();
    }

    fn describe_row(builder: *core.Builder, row: Row) error{DescriptionFull}!void {
        try builder.open(.{
            .key = row.id,
            .style = .{
                .width = .{ .points = row_width },
                .height = .{ .points = row_height },
                .shrink = 0,
            },
            .fill = dark,
            .hovered_fill = color_if(row.changes),
            .paint = &.{ .hovered_color = color_if(row.colors()) },
            .keys = keys_of(&row),
        });
        if (row.has_button) try builder.leaf(.{
            .key = 1,
            .style = .{
                .width = .{ .points = button_width },
                .height = .{ .points = row_height },
            },
            .fill = dark,
            .hovered_fill = color_if(row.button_changes),
            .paint = &.{
                .hovered_color = color_if(row.button_colors()),
                .keeps_color = row.keeps(),
            },
            .image = @fromBackingInt(1),
            .tint = dark,
        });
        builder.close();
    }

    fn keys_of(row: *const Row) ?*const core.Keys {
        const Kept = struct {
            var keys: core.Keys = .{};
        };
        if (!row.has_keys()) return null;
        Kept.keys = if (row.hears)
            .{
                .on_hover = handler_for(core.Hovered, row.id),
                .on_inside = handler_for(core.Hovered, row.id),
            }
        else
            .{
                .on_other_press = handler_for(core.Pressed, row.id),
                .on_inside = handler_for(core.Hovered, row.id),
            };
        // The builder copies them before the next row.
        return &Kept.keys;
    }

    /// The handlers only have to be told apart.
    fn handler_for(comptime T: type, key: u32) core.HandlerOf(T) {
        return .{
            .function = @fromBackingInt(1),
            .entity = .{ .index = 0, .generation = 1 },
            .argument = @bitCast(core.Hovered{ .tag = key, .is_over = false }),
        };
    }

    fn color_if(changes: bool) scene.Color {
        return if (changes) bright else .transparent;
    }

    // What the user sees.

    fn move(system: *HoverSystem, point: ?Point) void {
        system.mouse = point;
        system.frame.hover(if (point) |at| .{
            .x = @as(f32, @floatFromInt(at.x)) + 0.5,
            .y = @as(f32, @floatFromInt(at.y)) + 0.5,
        } else null);
        _ = system.look_under();
    }

    /// True when the mouse is over something else than before, and it is seen.
    fn look_under(system: *HoverSystem) bool {
        const now = system.find_under();
        const before = system.over;
        system.over = now;
        if (std.meta.eql(system.find_lit(now), system.find_lit(before))) return false;
        system.is_moved = true;
        return true;
    }

    /// The innermost thing that looks different because of the mouse, when it is over this one.
    fn find_lit(system: *const HoverSystem, over: Thing) Thing {
        const under: Thing = if (system.held.changes) .page else .nothing;
        const id = switch (over) {
            .nothing => return .nothing,
            .page => return under,
            .row => |id| id,
            .button => |button| button.row,
        };
        const row = system.held.find(id) orelse return under;
        if (over == .button and row.is_button_lit()) return over;
        return if (row.is_lit()) .{ .row = id } else under;
    }

    fn find_under(system: *HoverSystem) Thing {
        const point = system.mouse orelse return .nothing;
        const page = system.shown orelse return .nothing;
        const under: Thing = if (page.changes) .page else .nothing;
        const at = point.y / row_height;
        if (at >= page.count or point.x >= row_width) return under;
        const row = page.rows[at];
        const is_button = row.has_button and row.is_button_lit() and point.x < button_width;
        if (!is_button and !row.is_lit()) return under;
        // What the user sees may be gone already.
        const held = system.held.find(row.id) orelse {
            system.note(.gone_before_it_was_seen);
            return .nothing;
        };
        if (!is_button) return .{ .row = row.id };
        if (!held.has_button or held.button_made != row.button_made) return .nothing;
        return .{ .button = .{ .row = row.id, .made = row.button_made } };
    }

    /// The closest one that hears now. The user sees it already, with something about the mouse.
    fn find_hearing(system: *HoverSystem) ?u32 {
        const point = system.mouse orelse return null;
        const page = system.shown orelse return null;
        const at = point.y / row_height;
        if (at >= page.count or point.x >= row_width) return page_key;
        const row = page.rows[at];
        const held = system.held.find(row.id) orelse return page_key;
        if (row.has_keys() and held.hears) return row.id;
        system.note(.heard_only_around);
        return page_key;
    }

    /// The row under the pointer and the page around it, also when the row does not hear the rest.
    fn check_insides(system: *HoverSystem) !void {
        const now = system.find_insides();
        const before = system.insides;
        system.insides = now;
        const news = system.frame.take_inside_news();
        var left = news.items();
        // First who it left, from the inside out, and then where it came, from the outside in.
        const told = [_]struct { ?u32, bool }{
            .{ if (now.row != before.row) before.row else null, false },
            .{ if (now.page == null) before.page else null, false },
            .{ if (before.page == null) now.page else null, true },
            .{ if (now.row != before.row) now.row else null, true },
        };
        for (told) |expected| {
            const key, const is_over = expected;
            if (key == null) continue;
            if (left.len == 0) return error.InsideNotTold;
            try check_handler(left[0], key, is_over);
            left = left[1..];
        }
        if (left.len > 0) return error.ToldWithoutNeed;
        if (now.row != null and before.row != null and now.row != before.row) {
            system.note(.inside_another_row);
        }
    }

    fn find_insides(system: *HoverSystem) Insides {
        const point = system.mouse orelse return .{};
        const page = system.shown orelse return .{};
        const at = point.y / row_height;
        if (at >= page.count or point.x >= row_width) return .{ .page = page_key };
        const row = page.rows[at];
        const held = system.held.find(row.id) orelse return .{ .page = page_key };
        const hears = row.has_keys() and held.has_keys();
        return .{ .page = page_key, .row = if (hears) row.id else null };
    }

    fn check_told(system: *HoverSystem, event: Event) !void {
        const news = system.frame.take_hover_news();
        const now = system.find_hearing();
        const before = system.told;
        const is_same = if (before) |told| now == told.key else now == null;
        if (is_same) {
            if (news.gone != null or news.come != null) return error.ToldWithoutNeed;
            if (before != null and before.?.is_hushed) system.note(.told_nothing_after_a_press);
            return;
        }
        system.told = if (now) |key| .{ .key = key } else null;
        const gone = if (before) |told| if (told.is_hushed) null else told.key else null;
        try check_handler(news.gone, gone, false);
        try check_handler(news.come, now, true);
        if (now) |key| system.note(if (key == page_key) .told_page_came else .told_row_came);
        if (event == .present) system.note(.told_under_a_still_mouse);
    }

    fn check_handler(actual: ?core.Handler, expected: ?u32, is_over: bool) !void {
        const handler = actual orelse return if (expected != null) error.NotTold;
        const key = expected orelse return error.ToldWithoutNeed;
        const hovered: core.Hovered = @bitCast(handler.argument);
        if (hovered.tag != key or hovered.is_over != is_over) return error.ToldSomebodyElse;
    }

    fn press(system: *HoverSystem) !void {
        const handler = system.frame.hush_hover();
        const told = &(system.told orelse return check_handler(handler, null, false));
        try check_handler(handler, if (told.is_hushed) null else told.key, false);
        told.is_hushed = true;
    }

    fn present(system: *HoverSystem) void {
        if (system.waiting_count == 0) return;
        const number = system.number_last + 1 - system.waiting_count;
        const is_news = system.frame.present(number);
        assert(is_news);
        system.shown = system.waiting[0];
        system.waiting[0] = system.waiting[1];
        system.waiting_count -= 1;
        if (system.look_under()) system.note(.moved_under_a_still_mouse);
        system.note(switch (system.over) {
            .nothing => .over_nothing,
            .page => .over_the_page,
            .row => .over_a_row,
            .button => .over_a_button,
        });
    }

    /// The tree takes what the app has.
    fn hold(system: *HoverSystem) void {
        for (system.page.rows[0..system.page.count]) |*row| {
            const before = system.held.find(row.id);
            const had = if (before) |old| old.has_button else false;
            row.button_made = if (had) before.?.button_made else system.builds;
        }
        system.held = system.page;
        // What is around what is gone is still under the mouse.
        switch (system.over) {
            .nothing, .page => {},
            .row => |id| if (system.held.find(id) == null) {
                system.over = .page;
                system.note(.gone_under_the_mouse);
            },
            .button => |button| if (system.held.find(button.row)) |row| {
                if (!row.has_button) system.over = .{ .row = button.row };
            } else {
                system.over = .page;
            },
        }
    }

    fn build(system: *HoverSystem) !void {
        if (!system.frame.can_submit()) return;
        system.builds += 1;
        system.was_asked = false;
        const result = system.frame.build(system.source());
        if (!system.is_edited and system.was_asked) return error.DescribedWithoutNeed;
        if (system.is_edited) system.hold();
        const is_needed = system.is_edited or system.is_moved;
        system.is_edited = false;
        system.is_moved = false;
        switch (result) {
            .refused => return error.RefusedWithRoom,
            .nothing => system.note(.nothing_to_draw),
            .prepared => |number| {
                if (!is_needed) return error.DrewWithoutChange;
                if (system.frame.painted == .some_views) system.note(.painted_alone);
                system.frame.submit(number);
                system.number_last = number;
                system.waiting[system.waiting_count] = system.held;
                system.waiting_count += 1;
            },
        }
        try system.check_colors();
    }

    fn check_colors(system: *HoverSystem) !void {
        const page = &system.held;
        const over = system.over;
        const items = system.frame.scene.items();
        var at: u32 = 0;
        var lit: u32 = 0;
        const page_lit = over != .nothing and page.changes;
        try check_color(items, &at, page_lit, &lit);
        for (page.slice()) |row| {
            const in_row = switch (over) {
                .row => |id| id == row.id,
                .button => |button| button.row == row.id,
                .nothing, .page => false,
            };
            try check_color(items, &at, in_row and row.changes, &lit);
            if (!row.has_button) continue;
            const in_button = in_row and over == .button;
            try check_color(items, &at, in_button and row.button_changes, &lit);
            const color = system.icon_color(row, in_row, in_button, page_lit);
            if (at == items.len) return error.WrongPrimitiveCount;
            if (!std.meta.eql(items[at].color, color)) return error.WrongIconColor;
            at += 1;
        }
        if (at != items.len) return error.WrongPrimitiveCount;
        if (lit == 3) system.note(.lit_three_deep);
    }

    /// The closest one that says a color counts, inside one view.
    fn icon_color(
        system: *HoverSystem,
        row: Row,
        in_row: bool,
        in_button: bool,
        page_lit: bool,
    ) scene.Color {
        if (in_button and row.button_colors()) {
            system.note(.icon_by_its_button);
            return bright;
        }
        if (row.keeps()) {
            if (in_row and row.colors()) system.note(.icon_kept_its_color);
            return dark;
        }
        if (in_row and row.colors()) {
            system.note(.icon_by_its_row);
            return bright;
        }
        if (!page_lit or row.is_view()) return dark;
        system.note(.icon_by_the_page);
        return pale;
    }

    fn check_color(items: []const scene.Primitive, at: *u32, is_lit: bool, lit: *u32) !void {
        if (at.* == items.len) return error.WrongPrimitiveCount;
        const expected = if (is_lit) bright else dark;
        if (!std.meta.eql(items[at.*].color, expected)) return error.WrongColor;
        at.* += 1;
        lit.* += @intFromBool(is_lit);
    }
};
