//! Somebody writes in a text that a window keeps in small sections (ADR 0067), and another window
//! shows the same text in only one. Nobody may tell them apart: not by what they paint, nor by
//! what they answer about any letter and any place.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const none = layout.none;

const Part = core.Text.Part;

const bytes_max = 240;
const parts_max = 6;
const window_height = 70;
const key_text = 2;
const view: stdx.Handle = .{ .index = 0, .generation = 1 };

const pieces = [_][]const u8{
    "\n",     "a",        "word ",         "\n\n", "one two\n", "-", "  ",
    "\r\n",   "\u{2029}", "seven eight\n", "\r",   "x\ny\nz\n",
    "é",
    "\u{85}", "\x85b",    "\u{2028}",
};

/// Sums of these are exact, whatever the order.
const scales = [_]f32{ 1, 0.5, 1.5, 2 };

const Content = struct {
    bytes: [bytes_max]u8 = undefined,
    size: u32 = 0,
    parts: [parts_max]Part = undefined,
    parts_count: u32 = 0,

    fn written(content: *const Content) []const u8 {
        return content.bytes[0..content.size];
    }

    /// The parts stay on their letters, as in an editor.
    fn replace(content: *Content, start: u32, end: u32, new: []const u8) void {
        const rest = content.size - end;
        const count: u32 = @intCast(new.len);
        @memmove(content.bytes[start + count ..][0..rest], content.bytes[end..][0..rest]);
        @memcpy(content.bytes[start..][0..count], new);
        content.size = start + count + rest;
        var kept: u32 = 0;
        for (content.parts[0..content.parts_count]) |part| {
            var moved = part;
            moved.start = place_after(part.start, start, end, count);
            moved.end = place_after(part.end, start, end, count);
            if (moved.start >= moved.end) continue;
            content.parts[kept] = moved;
            kept += 1;
        }
        content.parts_count = kept;
    }

    fn place_after(place: u32, start: u32, end: u32, count: u32) u32 {
        if (place <= start) return place;
        return if (place >= end) place - end + start + count else start;
    }
};

pub const SectionsSystem = struct {
    pub const name = "sections";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "look_as_one_text",
        "answer_as_one_text",
        "few_letters_are_composed",
    };
    pub const Event = union(enum) {
        replace: struct { at: u32, removed: u32, piece: u32, times: u32 },
        clear,
        add_part: struct { at: u32, size: u32, looks: u32 },
        remove_part: u32,
        restyle: struct { size: u32, alignment: u32, wraps: bool, family: u32 },
        resize: u32,
        scroll: i32,
        caret: u32,
        select: [2]u32,
        ask: struct { offset: u32, x: u32, y: u32, count: i32 },
    };
    pub const Options = struct { size_min: u32, width: u32, stop_distance: u32 };
    pub const Situation = enum {
        one_section,
        many_sections,
        kept_at_the_start,
        kept_at_the_end,
        nothing_kept,
        composed_nothing,
        several_sizes,
        scrolled_past_a_section,
        scrolled_past_a_stop,
        asked_in_a_late_section,
        selection_seen,
        selection_seen_late,
        without_text,
    };

    /// The one with sections, and the other.
    frames: [2]core.Frame,
    makers: *[2]core.PlainText,
    content: Content = .{},
    style: core.Text.Style = .{ .size = 10 },
    caret: ?u32 = null,
    selection: [2]u32 = .{ 0, 0 },
    options: Options,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{
            // Sometimes nearly all of it is one, as with a long paragraph.
            .size_min = if (prng.below(4) == 0) bytes_max / 2 else prng.between(1, 24),
            .width = prng.between(20, 120),
            .stop_distance = prng.between(1, 24),
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !SectionsSystem {
        const makers = try arena.create([2]core.PlainText);
        makers.* = @splat(.{});
        var system: SectionsSystem = .{
            .frames = undefined,
            .makers = makers,
            .options = options,
            .situations = situations,
        };
        for (&system.frames, makers) |*frame, *maker| {
            frame.* = try .init(arena, .{
                .nodes = 8,
                .views = 1,
                .view_depth = 1,
                .entities = 1,
                .descriptions = 8,
                .text_size = bytes_max,
                .texts = 1,
                .glyphs = bytes_max * 16,
                .text_parts = parts_max,
                .keys = 1,
                .scrolls = 1,
                .blocks = 2,
                .primitives = 4_096,
                .hit_areas = 512,
            }, .{ .width = @floatFromInt(options.width), .height = window_height });
            frame.text_maker = maker.maker();
            frame.set_root(view);
        }
        system.frames[0].tree.texts.section_size_min = options.size_min;
        system.frames[1].tree.texts.section_size_min = bytes_max + 1;
        for (&system.frames, [_]u32{ options.stop_distance, bytes_max * 16 }) |*frame, distance| {
            try frame.tree.texts.sections.stop_each(arena, distance);
        }
        return system;
    }

    fn note(system: *SectionsSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    pub fn random_event(_: *const SectionsSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...44 => .{ .replace = .{
                .at = prng.below(bytes_max + 1),
                .removed = if (prng.chance(60)) 0 else prng.below(40),
                .piece = prng.below(pieces.len),
                .times = if (prng.chance(80)) prng.below(3) else prng.below(16),
            } },
            45 => .clear,
            46...55 => .{ .add_part = .{
                .at = prng.below(bytes_max),
                .size = prng.between(1, 40),
                .looks = prng.below(64),
            } },
            56...60 => .{ .remove_part = prng.below(parts_max) },
            61...64 => .{ .restyle = .{
                .size = prng.below(3),
                .alignment = prng.below(3),
                .wraps = prng.chance(70),
                .family = prng.below(2),
            } },
            65...67 => .{ .resize = prng.between(1, 120) },
            68...75 => .{ .scroll = @as(i32, @intCast(prng.below(400))) - 200 },
            76...80 => .{ .caret = prng.below(bytes_max + 20) },
            81...85 => .{ .select = .{ prng.below(bytes_max + 1), prng.below(bytes_max + 1) } },
            else => .{ .ask = .{
                .offset = prng.below(bytes_max + 1),
                .x = prng.below(140),
                .y = prng.below(1_000),
                .count = @as(i32, @intCast(prng.below(40))) - 20,
            } },
        };
    }

    pub fn simpler(event: Event) ?Event {
        var less = event;
        switch (less) {
            .replace => |*replace| {
                if (replace.times > 0) {
                    replace.times -= 1;
                } else if (replace.removed > 0) {
                    replace.removed /= 2;
                } else if (replace.at > 0) replace.at /= 2 else return null;
            },
            .add_part => |*part| if (part.size > 1) {
                part.size /= 2;
            } else return null,
            .scroll => |*distance| if (distance.* != 0) {
                distance.* = @divTrunc(distance.*, 2);
            } else return null,
            .clear, .remove_part, .restyle, .resize, .caret, .select, .ask => return null,
        }
        return less;
    }

    pub fn apply(system: *SectionsSystem, _: std.mem.Allocator, event: Event) !u64 {
        // The most that a change may ask for again, besides what is new.
        var composed_max: u32 = 0;
        switch (event) {
            .replace => |replace| {
                const start = @min(replace.at, system.content.size);
                const end = @min(start + replace.removed, system.content.size);
                const before = system.longest_paragraph();
                const added = system.replace_with(start, end, replace.piece, replace.times);
                const longest = @max(before, system.longest_paragraph());
                // The sections that it touches, and one more if what is left is too small.
                composed_max = added + 4 * (2 * system.options.size_min + longest);
            },
            .clear => system.content = .{},
            .add_part => |part| {
                system.add_part(part.at, part.size, part.looks);
                composed_max = bytes_max;
            },
            .remove_part => |index| if (index < system.content.parts_count) {
                const parts = system.content.parts[0..system.content.parts_count];
                @memmove(parts[index .. parts.len - 1], parts[index + 1 ..]);
                system.content.parts_count -= 1;
                composed_max = bytes_max;
            },
            .restyle => |style| {
                system.style = .{
                    .size = ([_]f32{ 10, 16, 8 })[style.size],
                    .alignment = @fromBackingInt(@intCast(style.alignment)),
                    .wraps = style.wraps,
                    .family = @intCast(style.family),
                };
                composed_max = bytes_max;
            },
            .resize => |width| for (&system.frames) |*frame| {
                frame.resize(.{ .width = @floatFromInt(width), .height = window_height });
            },
            .scroll => |distance| for (&system.frames) |*frame| {
                frame.scroll(1, 1, .{ .y = @floatFromInt(distance) });
            },
            .caret => |offset| {
                system.caret = if (offset > bytes_max) null else offset;
            },
            .select => |range| system.selection = range,
            .ask => |question| {
                return system.ask(question.offset, question.x, question.y, question.count);
            },
        }
        try system.show(composed_max);
        return system.content.size;
    }

    fn replace_with(system: *SectionsSystem, start: u32, end: u32, piece: u32, times: u32) u32 {
        var new: [bytes_max]u8 = undefined;
        var count: u32 = 0;
        const room = bytes_max - (system.content.size - (end - start));
        const bytes = pieces[piece % pieces.len];
        for (0..times) |_| {
            if (count + bytes.len > room) break;
            @memcpy(new[count..][0..bytes.len], bytes);
            count += @intCast(bytes.len);
        }
        system.content.replace(start, end, new[0..count]);
        return count;
    }

    fn longest_paragraph(system: *const SectionsSystem) u32 {
        var longest: u32 = 0;
        var lines = std.mem.splitScalar(u8, system.content.written(), '\n');
        while (lines.next()) |line| longest = @max(longest, @as(u32, @intCast(line.len)) + 1);
        return longest;
    }

    /// Where no other part is.
    fn add_part(system: *SectionsSystem, at: u32, size: u32, looks: u32) void {
        const content = &system.content;
        if (content.parts_count == parts_max) return;
        const end = @min(at + size, content.size);
        if (at >= end) return;
        const parts = content.parts[0..content.parts_count];
        var index: u32 = 0;
        while (index < parts.len and parts[index].start < at) index += 1;
        if (index > 0 and parts[index - 1].end > at) return;
        if (index < parts.len and parts[index].start < end) return;
        const rest = parts[index..];
        @memmove(content.parts[index + 1 ..][0..rest.len], rest);
        content.parts_count += 1;
        content.parts[index] = .{
            .start = at,
            .end = end,
            .scale = scales[looks % 4],
            .family = if (looks & 4 == 0) null else 1,
            .fill = if (looks & 8 == 0) .transparent else .{ .red = 9, .green = 0, .blue = 0 },
            .is_underlined = looks & 16 != 0,
            .on_click = if (looks & 32 == 0) null else .{
                .function = @fromBackingInt(1),
                .entity = view,
                .argument = at,
            },
        };
    }

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        const system: *SectionsSystem = @ptrCast(@alignCast(context));
        const content = &system.content;
        const ends = system.selection;
        const marks: core.Text.Marks = .{
            .caret = if (system.caret) |offset| .{
                .offset = @min(offset, content.size),
                .color = .{ .red = 3, .green = 0, .blue = 0 },
            } else null,
            .selection = .{
                .start = @min(ends[0], ends[1], content.size),
                .end = @min(@max(ends[0], ends[1]), content.size),
                .color = .{ .red = 4, .green = 0, .blue = 0 },
            },
            // It goes with the style, and with how long the text is, so that both change at once.
            .breaks_words = (system.style.alignment == .center) != (content.size % 4 == 3),
        };
        try builder.open(.{
            .key = 1,
            .style = .{ .grow = 1, .min_height = .{ .points = 0 } },
            .scroll = &.{},
        });
        try builder.leaf(.{ .key = key_text, .style = .{ .shrink = 0 }, .text = .{
            .bytes = content.written(),
            .style = system.style,
            .marks = &marks,
            .parts = content.parts[0..content.parts_count],
        } });
        builder.close();
    }

    fn show(system: *SectionsSystem, composed_max: u32) !void {
        const composed_before = system.makers[0].bytes_count;
        for (&system.frames) |*frame| {
            frame.mark(view);
            const source: core.Source = .{ .context = system, .describe = &describe };
            switch (frame.build(source)) {
                .refused => return error.RefusedWithRoom,
                .nothing => {},
                .prepared => |number| {
                    frame.submit(number);
                    _ = frame.present(number);
                },
            }
        }
        const composed = system.makers[0].bytes_count - composed_before;
        if (composed > composed_max) return error.ComposedTooMuch;
        if (composed == 0) system.note(.composed_nothing);
        if (composed == system.content.size) {
            system.note(.nothing_kept);
        } else if (composed > 0) {
            system.note(if (system.changed_first()) .kept_at_the_end else .kept_at_the_start);
        }
        const seen = system.frames[0].scene.items();
        const expected = system.frames[1].scene.items();
        if (seen.len != expected.len) return error.PaintsAnotherCount;
        for (seen, expected) |one, other| {
            if (!std.meta.eql(one, other)) return error.PaintsSomethingElse;
        }
        const areas = system.frames[0].areas[0..system.frames[0].area_count];
        const areas_expected = system.frames[1].areas[0..system.frames[1].area_count];
        if (areas.len != areas_expected.len) return error.OtherAreas;
        for (areas, areas_expected) |one, other| {
            if (!std.meta.eql(one.box, other.box)) return error.OtherAreas;
            if (!std.meta.eql(one.handler, other.handler)) return error.OtherAreas;
        }
        try system.check_selection();
        try system.check_sections();
    }

    /// Of the boxes behind all that is selected, every one that is in the window is painted.
    fn check_selection(system: *SectionsSystem) !void {
        for (&system.frames, 0..) |*frame, index| {
            if (frame.window.width <= 0) continue;
            const texts = &frame.tree.texts;
            const at = system.place_in(@intCast(index));
            const selection = texts.entries[at.slot].marks.selection.?;
            var boxes = texts.pieces_in(at.slot, at.box, selection);
            const items = frame.scene.items();
            var seen: u32 = 0;
            while (boxes.next()) |piece| {
                const is_seen = piece.y + piece.height > 0 and piece.y < window_height and
                    piece.x + piece.width > 0 and piece.x < frame.window.width and
                    piece.width > 0 and piece.height > 0;
                if (!is_seen) continue;
                const wanted = [4]f32{ piece.x, piece.y, piece.width, piece.height };
                while (seen < items.len) : (seen += 1) {
                    const is_same = std.meta.eql(items[seen].bounds, wanted);
                    if (is_same and items[seen].color.red == selection.color.red) break;
                } else return error.SelectionNotPainted;
                system.note(.selection_seen);
                if (boxes.rows.lines.offset < system.content.size / 2) continue;
                system.note(.selection_seen_late);
            }
        }
    }

    /// Whether the last change was in the first section.
    fn changed_first(system: *const SectionsSystem) bool {
        const texts = &system.frames[0].tree.texts;
        const first = texts.entries[system.place_in(0).slot].sections.first;
        // One that was not measured before has never been painted before this frame.
        return first != none and system.frames[0].update.sections_count > 0 and
            system.frames[0].update.sections[0].key == texts.sections.items[first].key;
    }

    const Place = struct { slot: u32, box: scene.Rect };

    fn place_in(system: *const SectionsSystem, index: u1) Place {
        const frame = &system.frames[index];
        const nodes = frame.tree.nodes;
        // It is the only thing inside of the only view.
        const node = nodes.items(.first_child)[frame.tree.views[frame.tree.root].root];
        const slot = nodes.items(.text)[node];
        return .{ .slot = slot, .box = frame.text_box_of(node, slot) };
    }

    /// They are the text, in order, and none is too small.
    fn check_sections(system: *SectionsSystem) !void {
        const texts = &system.frames[0].tree.texts;
        const entry = &texts.entries[system.place_in(0).slot];
        const items = texts.sections.items;
        var size: u32 = 0;
        var count: u32 = 0;
        var blocks: u32 = 0;
        var before: u32 = none;
        var stops: u32 = 0;
        var index = entry.sections.first;
        while (index != none) : (index = items[index].after) {
            const section = &items[index];
            if (section.before != before) return error.WrongLink;
            const is_alone = before == none and section.after == none;
            if (section.size < system.options.size_min and !is_alone) return error.SectionTooSmall;
            size += section.size;
            count += 1;
            blocks += (section.chain.count + 15) / 16;
            before = index;
            var stop = section.stop_first;
            while (stop != none) : (stop = texts.sections.stops[stop].after) stops += 1;
        }
        if (entry.sections.last != before) return error.WrongLink;
        if (size != system.content.size) return error.SectionsAreNotTheText;
        if (blocks != entry.sections.blocks) return error.WrongBlocks;
        if (blocks != texts.blocks_used()) return error.GlyphsForgotten;
        if (stops != texts.sections.stops_free.used) return error.StopsForgotten;
        if (count == 0) system.note(.without_text);
        if (count == 1) system.note(.one_section);
        if (count > 3) system.note(.many_sections);
        if (entry.has_scales) system.note(.several_sizes);
        if (count > 0) {
            const first = items[entry.sections.first].measured;
            const height = first.height * system.style.size * system.style.line_height;
            const top = system.place_in(0).box.y;
            if (top + height * 3 < 0) system.note(.scrolled_past_a_section);
            const stop = items[entry.sections.first].stop_first;
            if (stop != none) {
                const passed = texts.sections.stops[stop];
                const down = passed.height * system.style.size * system.style.line_height;
                if (passed.lines > 0 and top + down * 3 < 0) system.note(.scrolled_past_a_stop);
            }
        }
    }

    /// The two texts say the same of any letter and any place.
    fn ask(system: *SectionsSystem, wanted: u32, x: u32, y: u32, count: i32) !u64 {
        if (system.frames[0].tree.root == none) return 0;
        const offset = @min(wanted, system.content.size);
        var answers: [2][9]u32 = undefined;
        for (&system.frames, &answers, 0..) |*frame, *answer, index| {
            const texts = &frame.tree.texts;
            const at = system.place_in(@intCast(index));
            const place_x = at.box.x + @as(f32, @floatFromInt(x)) - 10;
            const place_y = at.box.y + @as(f32, @floatFromInt(y)) - 20;
            const row = texts.row_at(at.slot, at.box, offset);
            const caret = texts.caret_at(at.slot, at.box, offset);
            answer.* = .{
                row.start,
                row.end,
                texts.offset_at(at.slot, at.box, place_x, place_y),
                @bitCast(caret.x),
                @bitCast(caret.y),
                @bitCast(caret.height),
                @bitCast(texts.height_of(at.slot, at.box)),
                @bitCast(texts.height(at.slot, at.box.width)),
                @bitCast(texts.y_after(at.slot, at.box, place_y, count)),
            };
        }
        if (offset > 3 * system.options.size_min) system.note(.asked_in_a_late_section);
        if (!std.mem.eql(u32, &answers[0], &answers[1])) return error.AnswersSomethingElse;
        return std.hash.Wyhash.hash(0, std.mem.asBytes(&answers[0]));
    }
};
