//! Who has the focus while the window changes, frames arrive late and keys are pressed.
//!
//! The app is two views, one inside the other, made of elements that may take the focus. For each
//! frame the model keeps a list with, for every element, the whole path of the ones around it. From
//! that it works out who should have the focus, as ADR 0020 says it.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const assert = stdx.assert;

const views_count = 2;
const parts_max = 10;
const depth_max = 5;
const shown_max = 2 * parts_max;
const actions_count = 4;

const Part = struct {
    depth: u32,
    key: u64,
    takes_focus: bool,
    skips_tab: bool,
    groups_tabs: bool,
    tab_index: i16,
    writes: bool,
    is_modal: bool,
    is_leaving: bool,
    /// One bit for each action.
    answers: u8,
};

/// One view: its elements in order, the first one around all the others.
const Content = struct {
    parts: [parts_max]Part = undefined,
    count: u32 = 0,

    fn slice(content: *const Content) []const Part {
        return content.parts[0..content.count];
    }

    fn insert(content: *Content, at: u32, part: Part) void {
        var index = content.count;
        while (index > at) : (index -= 1) content.parts[index] = content.parts[index - 1];
        content.parts[at] = part;
        content.count += 1;
    }

    /// With everything inside it.
    fn remove(content: *Content, at: u32) void {
        var end = at + 1;
        while (end < content.count and content.parts[end].depth > content.parts[at].depth) end += 1;
        for (content.parts[end..content.count], at..) |part, index| content.parts[index] = part;
        content.count -= end - at;
    }
};

const Id = struct { view: u32, key: u64 };

/// An element of a frame, and the ones around it from the closest one.
const Shown = struct {
    id: Id,
    part: Part,
    path: [2 * depth_max]u32 = undefined,
    path_count: u32 = 0,
};

const Picture = struct {
    number: u64 = 0,
    list: [shown_max]Shown = undefined,
    count: u32 = 0,

    fn slice(picture: *const Picture) []const Shown {
        return picture.list[0..picture.count];
    }

    fn find(picture: *const Picture, id: Id) ?u32 {
        for (picture.slice(), 0..) |shown, index| {
            if (picture.is_behind(@intCast(index))) continue;
            if (shown.part.takes_focus and std.meta.eql(shown.id, id)) return @intCast(index);
        }
        return null;
    }

    /// The one that had the focus, or the closest one around it that is left.
    fn find_held(picture: *const Picture, before: *const Focused) ?u32 {
        if (picture.find(before.id)) |index| return index;
        for (before.around[0..before.around_count]) |id| {
            if (picture.find(id)) |index| return index;
        }
        return null;
    }

    /// The last one is over the others.
    fn modal(picture: *const Picture) ?u32 {
        var found: ?u32 = null;
        for (picture.slice(), 0..) |*shown, position| {
            const index: u32 = @intCast(position);
            if (shown.part.is_modal and !picture.is_gone(index)) found = index;
        }
        return found;
    }

    /// It is leaving, or something around it is.
    fn is_gone(picture: *const Picture, index: u32) bool {
        const shown = &picture.list[index];
        for (shown.path[0..shown.path_count]) |around| {
            if (picture.list[around].part.is_leaving) return true;
        }
        return shown.part.is_leaving;
    }

    fn is_behind(picture: *const Picture, index: u32) bool {
        if (picture.is_gone(index)) return true;
        const over = picture.modal() orelse return false;
        const shown = &picture.list[index];
        const is_inside = std.mem.findScalar(u32, shown.path[0..shown.path_count], over) != null;
        return index != over and !is_inside;
    }

    /// The closest one before it, or after it and not inside of it, that can have the focus.
    fn near(picture: *const Picture, index: u32, is_after: bool) ?Id {
        var found: ?Id = null;
        for (picture.slice(), 0..) |*shown, position| {
            const other: u32 = @intCast(position);
            if (!shown.part.takes_focus or picture.is_behind(other)) continue;
            if (other == index or (other > index) != is_after) continue;
            const around = shown.path[0..shown.path_count];
            if (std.mem.findScalar(u32, around, index) != null) continue;
            if (is_after) return shown.id;
            found = shown.id;
        }
        return found;
    }

    /// The one that is fewest places away in that direction, going around the end.
    fn next_to(picture: *const Picture, start: ?u32, is_forward: bool) ?u32 {
        var best: ?u32 = null;
        var best_distance: u32 = std.math.maxInt(u32);
        for (picture.slice(), 0..) |shown, position| {
            const index: u32 = @intCast(position);
            if (!shown.part.takes_focus or shown.part.skips_tab) continue;
            if (picture.is_behind(index)) continue;
            const from = if (start) |one|
                picture.turn_of(one)
            else if (is_forward) picture.count - 1 else 0;
            const turn = picture.turn_of(index);
            const ahead = if (is_forward) turn + 2 * picture.count - from else from +
                2 * picture.count - turn;
            const distance = (ahead - 1) % picture.count;
            if (distance >= best_distance) continue;
            best_distance = distance;
            best = index;
        }
        return best;
    }

    /// How many go before it with Tab.
    fn turn_of(picture: *const Picture, index: u32) u32 {
        const own = picture.address_of(index);
        var turn: u32 = 0;
        for (0..picture.count) |other| {
            const its = picture.address_of(@intCast(other));
            turn += @intFromBool(std.mem.order(i32, its.slice(), own.slice()) == .lt);
        }
        return turn;
    }

    /// As the number of a chapter: for each group around it, from the outside, its number and its
    /// place, and then its own.
    fn address_of(picture: *const Picture, index: u32) Address {
        const shown = &picture.list[index];
        var address: Address = .{};
        var left = shown.path_count;
        while (left > 0) {
            left -= 1;
            const around = shown.path[left];
            if (picture.list[around].part.groups_tabs) address.add(picture, around);
        }
        address.add(picture, index);
        return address;
    }
};

const Address = struct {
    numbers: [2 * (2 * depth_max + 1)]i32 = undefined,
    count: u32 = 0,

    fn add(address: *Address, picture: *const Picture, index: u32) void {
        address.numbers[address.count] = picture.list[index].part.tab_index;
        address.numbers[address.count + 1] = @intCast(index);
        address.count += 2;
    }

    fn slice(address: *const Address) []const i32 {
        return address.numbers[0..address.count];
    }
};

const Focused = struct {
    id: Id,
    /// Those around it that can also have the focus, when it was last seen.
    around: [2 * depth_max]Id = undefined,
    around_count: u32 = 0,
};

pub const FocusSystem = struct {
    pub const name = "focus";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "valid",
        "follows_its_element",
        "keys_go_outwards",
        "stays_in_what_is_modal",
        "passes_what_is_leaving",
    };
    pub const Event = union(enum) {
        insert: struct { view: u32, at: u32, value: u32 },
        remove: struct { view: u32, at: u32 },
        /// An element goes to the start of its view.
        to_front: struct { view: u32, at: u32 },
        /// An element starts to leave, or comes back halfway.
        leave: struct { view: u32, at: u32 },
        build,
        submit,
        present: u32,
        discard,
        tab: bool,
        press: u32,
        ask: struct { view: u32, at: u32, is_missing: bool },
        type,
        act: u32,
    };
    pub const Options = struct { seed: u32 };
    pub const Situation = enum {
        went_to_one_around,
        nobody_left,
        went_on,
        followed,
        asked_before_it_exists,
        asked_for_nobody,
        went_around,
        out_of_order,
        crossed_views,
        pressed_without_effect,
        written,
        not_written,
        answered_outside,
        answered_by_nobody,
        presented_late,
        kept_inside,
        one_over_another,
        went_back,
        pressed_behind,
        pressed_leaving,
        came_back,
    };

    frame: core.Frame,
    contents: [views_count]Content = @splat(.{}),
    key_last: u64 = 0,
    /// One prepared, two submitted, one on the screen, and one that is gone.
    pictures: [5]Picture = @splat(.{}),
    /// The one built last.
    newest: u64 = 0,
    shown: ?u64 = null,
    focused: ?Focused = null,
    /// Before and after the last one that had the focus.
    near: [2]?Id = @splat(null),
    wanted: ?struct { id: Id, after: u64 } = null,
    /// Who had the focus before each one that is modal, the last one over the others.
    modals: [core.modals_max]struct { id: Id, before: ?Focused } = undefined,
    modals_count: u32 = 0,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .seed = @truncate(prng.next()) };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !FocusSystem {
        var system: FocusSystem = .{
            .frame = try .init(arena, .{
                // And the element that shows the inner view.
                .nodes = shown_max + 1,
                .views = views_count,
                .entities = views_count,
                .descriptions = shown_max + 1,
                .text_size = 0,
                .texts = 1,
                .glyphs = 16,
                .keys = shown_max,
                .blocks = 8,
                .primitives = shown_max,
                .hit_areas = shown_max,
            }, .{ .width = 100, .height = 200 }),
            .situations = situations,
        };
        system.frame.set_root(handle_of(0));
        var prng: stdx.Prng = .init(options.seed);
        for (&system.contents) |*content| {
            content.insert(0, system.random_part(&prng, 0));
            for (0..prng.below(5)) |_| system.insert_random(content, &prng);
        }
        return system;
    }

    fn handle_of(view: u32) stdx.Handle {
        return .{ .index = view, .generation = 1 };
    }

    fn note(system: *FocusSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    fn random_part(system: *FocusSystem, prng: *stdx.Prng, depth: u32) Part {
        system.key_last += 1;
        return .{
            .depth = depth,
            .key = system.key_last,
            .takes_focus = prng.chance(55),
            .writes = prng.chance(50),
            .is_modal = prng.chance(8),
            .is_leaving = false,
            .answers = @truncate(prng.next() & prng.next()),
            .skips_tab = prng.chance(15),
            .groups_tabs = prng.chance(25),
            .tab_index = if (prng.chance(60)) 0 else @as(i16, @intCast(prng.below(4))) - 2,
        };
    }

    fn insert_random(system: *FocusSystem, content: *Content, prng: *stdx.Prng) void {
        if (content.count == parts_max) return;
        const at = prng.between(1, content.count);
        const before = content.parts[at - 1].depth;
        const lowest = if (at < content.count) content.parts[at].depth else 1;
        const highest = @min(before + 1, depth_max - 1);
        const depth = prng.between(@min(lowest, highest), highest);
        content.insert(at, system.random_part(prng, depth));
    }

    pub fn random_event(_: *const FocusSystem, prng: *stdx.Prng) Event {
        const view = prng.below(views_count);
        const at = prng.below(parts_max);
        return switch (prng.below(100)) {
            0...11 => .{ .insert = .{ .view = view, .at = at, .value = @truncate(prng.next()) } },
            12...17 => .{ .remove = .{ .view = view, .at = at } },
            18...21 => .{ .leave = .{ .view = view, .at = at } },
            22...25 => .{ .to_front = .{ .view = view, .at = at } },
            26...42 => .build,
            43...55 => .submit,
            56...70 => .{ .present = prng.below(3) },
            71...72 => .discard,
            73...80 => .{ .tab = prng.chance(60) },
            81...86 => .{ .press = prng.below(shown_max) },
            87...91 => .{ .ask = .{ .view = view, .at = at, .is_missing = prng.chance(45) } },
            92...95 => .type,
            else => .{ .act = prng.below(actions_count) },
        };
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .insert => |new| if (new.value > 0) .{ .insert = .{
                .view = new.view,
                .at = new.at,
                .value = new.value / 2,
            } } else null,
            .present => |age| if (age > 0) .{ .present = age - 1 } else null,
            .press => |index| if (index > 0) .{ .press = index - 1 } else null,
            .act => |action| if (action > 0) .{ .act = action - 1 } else null,
            else => null,
        };
    }

    pub fn apply(system: *FocusSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .insert => |new| {
                var prng: stdx.Prng = .init(new.value);
                system.insert_random(&system.contents[new.view], &prng);
                system.frame.mark(handle_of(new.view));
            },
            .remove => |at| system.remove(at.view, at.at),
            .to_front => |at| system.to_front(at.view, at.at),
            .leave => |at| system.leave(at.view, at.at),
            .build => try system.build(),
            .submit => system.submit(),
            .present => |age| try system.present(age),
            .discard => system.discard(),
            .tab => |is_forward| try system.tab(is_forward),
            .press => |index| try system.press(index),
            .ask => |wish| try system.ask(wish.view, wish.at, wish.is_missing),
            .type => try system.write(),
            .act => |action| try system.act(action),
        }
        return if (system.focused) |focused| focused.id.key else 0;
    }

    // What the app does.

    fn remove(system: *FocusSystem, view: u32, at: u32) void {
        const content = &system.contents[view];
        const index = at % content.count;
        // A view has one element at least.
        if (index == 0) return;
        content.remove(index);
        system.frame.mark(handle_of(view));
    }

    fn leave(system: *FocusSystem, view: u32, at: u32) void {
        const content = &system.contents[view];
        const index = at % content.count;
        // A window never leaves in this way.
        if (view == 0 and index == 0) return;
        const part = &content.parts[index];
        if (part.is_leaving) system.note(.came_back);
        part.is_leaving = !part.is_leaving;
        system.frame.mark(handle_of(view));
    }

    fn to_front(system: *FocusSystem, view: u32, at: u32) void {
        const content = &system.contents[view];
        const index = at % content.count;
        if (index == 0) return;
        const is_leaf = index + 1 == content.count or
            content.parts[index + 1].depth <= content.parts[index].depth;
        if (!is_leaf) return;
        var part = content.parts[index];
        content.remove(index);
        part.depth = 1;
        content.insert(1, part);
        system.frame.mark(handle_of(view));
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        const system: *const FocusSystem = @ptrCast(@alignCast(context));
        const content = &system.contents[view.index];
        var depth: u32 = 0;
        for (content.slice()) |part| {
            while (depth > part.depth) : (depth -= 1) builder.close();
            try builder.open(.{
                .key = part.key,
                .style = .{ .height = .{ .points = 5 }, .shrink = 0 },
                .on_click = handler_of(view.index, part, 0),
                .keys = &keys_of(view.index, part),
            });
            depth += 1;
        }
        while (depth > 1) : (depth -= 1) builder.close();
        // The inner view goes last, inside the first element of the outer one.
        if (view.index == 0) try builder.leaf(.{ .view = handle_of(1) });
        builder.close();
    }

    /// The handlers only have to be told apart.
    fn handler_of(view: u32, part: Part, use: u64) core.Handler {
        return .{
            .function = @fromBackingInt(part.key * 10 + use),
            .entity = handle_of(view),
        };
    }

    fn keys_of(view: u32, part: Part) core.Keys {
        return .{
            .takes_focus = part.takes_focus,
            .skips_tab = part.skips_tab,
            .groups_tabs = part.groups_tabs,
            .tab_index = part.tab_index,
            .is_modal = part.is_modal,
            .is_leaving = part.is_leaving,
            .on_text = if (part.writes) .{
                .function = handler_of(view, part, 1).function,
                .entity = handle_of(view),
            } else null,
            .answers = .{
                .group = 7,
                .actions = part.answers,
                .handler = handler_of(view, part, 2),
            },
        };
    }

    // Frames.

    fn build(system: *FocusSystem) !void {
        const source: core.Source = .{ .context = system, .describe = &describe };
        switch (system.frame.build(source)) {
            .nothing => {},
            .refused => return error.Refused,
            .prepared => |number| {
                system.newest = number;
                system.draw(system.free_picture(), number);
            },
        }
    }

    fn draw(system: *const FocusSystem, picture: *Picture, number: u64) void {
        picture.* = .{ .number = number };
        var around: [2 * depth_max]u32 = undefined;
        for (system.contents, 0..) |content, view| {
            // Everything of the second view is inside the first element of the first one.
            const base: u32 = if (view == 0) 0 else 1;
            for (content.slice()) |part| {
                const depth = base + part.depth;
                const shown = &picture.list[picture.count];
                shown.* = .{ .id = .{ .view = @intCast(view), .key = part.key }, .part = part };
                for (0..depth) |step| shown.path[step] = around[depth - 1 - step];
                shown.path_count = depth;
                around[depth] = picture.count;
                picture.count += 1;
            }
        }
    }

    fn submit(system: *FocusSystem) void {
        const number = system.frame.prepared orelse return;
        if (system.frame.can_submit()) system.frame.submit(number);
    }

    fn discard(system: *FocusSystem) void {
        if (system.newest > 0) _ = system.frame.discard(system.newest);
    }

    fn present(system: *FocusSystem, age: u32) !void {
        if (system.newest <= age) return;
        const number = system.newest - age;
        const was_submitted = system.frame.state_of(number) == .submitted;
        if (!system.frame.present(number)) return;
        if (!was_submitted) return error.PresentedWithoutSubmitting;
        if (age > 0) system.note(.presented_late);
        system.shown = number;
        const picture = system.picture_of(number);
        try system.settle(picture, number);
    }

    /// After the window changed, from the rules.
    fn settle(system: *FocusSystem, picture: *const Picture, number: u64) !void {
        const returns_to = system.settle_modals(picture);
        system.settle_wanted(picture, number);
        if (system.wanted != null or system.focused != null) return system.check();
        const back = if (returns_to) |*before| picture.find_held(before) else null;
        if (back) |index| {
            system.note(.went_back);
            system.give(picture, index);
        } else if (picture.modal() != null) {
            const start = system.start_in(picture, true);
            if (picture.next_to(start, true)) |index| system.give(picture, index);
        }
        return system.check();
    }

    /// Who had the focus before those that are gone.
    fn settle_modals(system: *FocusSystem, picture: *const Picture) ?Focused {
        var returns_to: ?Focused = null;
        while (system.modals_count > 0) : (system.modals_count -= 1) {
            const last = system.modals[system.modals_count - 1];
            const is_there = for (picture.slice(), 0..) |*shown, index| {
                if (!shown.part.is_modal or picture.is_gone(@intCast(index))) continue;
                if (std.meta.eql(shown.id, last.id)) break true;
            } else false;
            if (is_there) break;
            returns_to = last.before;
        }
        const over = picture.modal() orelse return returns_to;
        const id = picture.list[over].id;
        for (system.modals[0..system.modals_count]) |known| {
            if (std.meta.eql(known.id, id)) return returns_to;
        }
        if (system.modals_count == system.modals.len) return returns_to;
        if (system.modals_count > 0) system.note(.one_over_another);
        const before = returns_to orelse system.focused;
        system.modals[system.modals_count] = .{ .id = id, .before = before };
        system.modals_count += 1;
        return null;
    }

    fn settle_wanted(system: *FocusSystem, picture: *const Picture, number: u64) void {
        if (system.wanted) |wanted| {
            const found = picture.find(wanted.id);
            if (found) |index| system.give(picture, index);
            if (found == null and number > wanted.after) system.note(.asked_for_nobody);
            if (found != null or number > wanted.after) system.wanted = null;
            if (found != null) return;
        }
        const before = system.focused orelse return;
        if (picture.find(before.id)) |index| {
            system.note(.followed);
            return system.give(picture, index);
        }
        for (before.around[0..before.around_count]) |id| {
            const index = picture.find(id) orelse continue;
            system.note(.went_to_one_around);
            return system.give(picture, index);
        }
        system.note(.nobody_left);
        system.focused = null;
    }

    fn give(system: *FocusSystem, picture: *const Picture, index: u32) void {
        const shown = &picture.list[index];
        var focused: Focused = .{ .id = shown.id };
        for (shown.path[0..shown.path_count]) |around| {
            if (!picture.list[around].part.takes_focus or picture.is_behind(around)) continue;
            focused.around[focused.around_count] = picture.list[around].id;
            focused.around_count += 1;
        }
        system.focused = focused;
        system.near = .{ picture.near(index, false), picture.near(index, true) };
    }

    /// From where Tab goes: who has the focus, or the one on the other side of who had it last.
    fn start_in(system: *FocusSystem, picture: *const Picture, is_forward: bool) ?u32 {
        if (system.focused) |focused| return picture.find(focused.id);
        const id = system.near[if (is_forward) 0 else 1] orelse return null;
        const index = picture.find(id) orelse return null;
        system.note(.went_on);
        return index;
    }

    fn check(system: *FocusSystem) !void {
        // Where somebody writes is kept from one time to the next.
        const place = system.frame.writing_place();
        system.frame.writes_at = null;
        if (!std.meta.eql(place, system.frame.writing_place())) return error.WritesElsewhere;
        const actual = system.frame.focus.current;
        const expected = system.focused orelse {
            return if (actual != null) error.FocusFromNowhere;
        };
        const id = actual orelse return error.FocusLost;
        // It has to be something that the user is looking at, whatever the rest of the rules say.
        const picture = system.current().?;
        const there: Id = .{ .view = id.view.index, .key = id.key };
        if (picture.find(there) == null) return error.FocusOnNothing;
        if (!std.meta.eql(there, expected.id)) return error.FocusElsewhere;
    }

    fn current(system: *const FocusSystem) ?*const Picture {
        const number = system.shown orelse return null;
        return system.picture_of(number);
    }

    fn picture_of(system: *const FocusSystem, number: u64) *const Picture {
        return for (&system.pictures) |*picture| {
            if (picture.number == number) break picture;
        } else unreachable;
    }

    fn free_picture(system: *FocusSystem) *Picture {
        return for (&system.pictures) |*picture| {
            if (picture.number == 0) break picture;
            if (system.frame.state_of(picture.number) == .gone) break picture;
        } else unreachable;
    }

    // What the user does.

    fn tab(system: *FocusSystem, is_forward: bool) !void {
        system.frame.move_focus(if (is_forward) .forward else .backward);
        const picture = system.current() orelse return system.check();
        const start = system.start_in(picture, is_forward);
        const index = picture.next_to(start, is_forward) orelse return system.check();
        if (picture.turn_of(index) != index) system.note(.out_of_order);
        if (picture.modal() != null) system.note(.kept_inside);
        if (start) |from| {
            const turns = [2]u32{ picture.turn_of(from), picture.turn_of(index) };
            if (is_forward and turns[1] <= turns[0]) system.note(.went_around);
            if (picture.list[from].id.view != picture.list[index].id.view) {
                system.note(.crossed_views);
            }
        }
        system.wanted = null;
        system.give(picture, index);
        return system.check();
    }

    fn press(system: *FocusSystem, index: u32) !void {
        // Where things are is what the system `frame` checks. Here it only gives a point.
        const picture = system.current() orelse return;
        if (index >= picture.count) return;
        const shown = &picture.list[index];
        const handler = handler_of(shown.id.view, shown.part, 0);
        const point = for (0..40) |row| {
            const y = @as(f32, @floatFromInt(row)) * 5 + 2;
            const found = system.frame.resolve(50, y) orelse continue;
            if (std.meta.eql(found, handler)) break y;
        } else {
            if (picture.is_gone(index)) system.note(.pressed_leaving);
            if (picture.is_behind(index)) system.note(.pressed_behind);
            return;
        };
        if (picture.is_gone(index)) return error.PressedLeaving;
        if (picture.is_behind(index)) return error.PressedBehind;
        system.frame.press_focus(50, point);
        var target: ?u32 = if (shown.part.takes_focus) index else null;
        for (shown.path[0..shown.path_count]) |around| {
            if (target != null or picture.is_behind(around)) continue;
            if (picture.list[around].part.takes_focus) target = around;
        }
        if (target) |found| {
            system.wanted = null;
            system.give(picture, found);
        } else system.note(.pressed_without_effect);
        return system.check();
    }

    fn ask(system: *FocusSystem, view: u32, at: u32, is_missing: bool) !void {
        const content = &system.contents[view];
        // One that will exist after some insertions, when nobody wants it any more.
        const missing = system.key_last + 1 + at % 2;
        const key = if (is_missing) missing else content.parts[at % content.count].key;
        const id: Id = .{ .view = view, .key = key };
        system.frame.ask_focus(.{ .view = handle_of(view), .key = key });
        system.wanted = .{ .id = id, .after = system.newest };
        const picture = system.current() orelse return;
        const index = picture.find(id) orelse return system.note(.asked_before_it_exists);
        system.wanted = null;
        system.give(picture, index);
        return system.check();
    }

    fn write(system: *FocusSystem) !void {
        const typed: core.Typed = .of("ñ");
        const found = system.frame.write(typed);
        const expected = expected: {
            const focused = system.focused orelse break :expected null;
            const picture = system.current().?;
            const part = picture.list[picture.find(focused.id).?].part;
            if (!part.writes) break :expected null;
            var handler = handler_of(focused.id.view, part, 1);
            handler.argument = @bitCast(typed);
            break :expected handler;
        };
        if (!std.meta.eql(found, expected)) return error.WroteElsewhere;
        system.note(if (found == null) .not_written else .written);
    }

    fn act(system: *FocusSystem, value: u32) !void {
        const found = system.frame.answer(.{ .group = 7, .value = @intCast(value) });
        const expected = expected: {
            const picture = system.current() orelse break :expected null;
            // Without a focus what is modal is asked, or the window, which is the first element.
            const start = if (system.focused) |focused|
                picture.find(focused.id).?
            else
                picture.modal() orelse 0;
            const shown = &picture.list[start];
            if (answer_of(shown, value)) |handler| break :expected handler;
            for (shown.path[0..shown.path_count]) |around| {
                if (picture.is_behind(around)) break;
                const handler = answer_of(&picture.list[around], value) orelse continue;
                system.note(.answered_outside);
                break :expected handler;
            }
            system.note(.answered_by_nobody);
            break :expected null;
        };
        if (!std.meta.eql(found, expected)) return error.AnsweredElsewhere;
    }

    fn answer_of(shown: *const Shown, value: u32) ?core.Handler {
        if (shown.part.answers >> @intCast(value) & 1 == 0) return null;
        var handler = handler_of(shown.id.view, shown.part, 2);
        handler.argument = value;
        return handler;
    }
};
