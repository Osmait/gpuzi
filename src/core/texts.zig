//! The texts of the tree: their glyphs, kept from one frame to the next, and how much room they
//! take. What turns bytes into glyphs comes from outside, so this layer knows no fonts.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const Handler = @import("handler.zig").Handler;
const Limits = @import("limits.zig").Limits;
const Slots = @import("tree.zig").Slots;
const sections_zig = @import("sections.zig");
const Measured = sections_zig.Measured;
const Section = sections_zig.Section;
const Sections = sections_zig.Sections;
const SectionStore = sections_zig.SectionStore;
const Stop = sections_zig.Stop;
const assert = stdx.assert;
const none = layout.none;

/// Larger letters would not fit in the memory of the graphics card for them.
pub const size_max = text.size_max;

pub const Alignment = enum(u2) {
    /// Where the paragraph starts: at the left, or at the right if it is read from there.
    start,
    center,
    end,
};

/// What an element writes. The bytes only have to last until `describe` returns.
pub const Text = struct {
    bytes: []const u8,
    style: Style = .{},
    /// For a text that somebody is writing. It is copied, so it may be a temporary.
    marks: ?*const Marks = null,
    /// What looks different inside it. They go in order, and none starts inside another. The list
    /// is copied too.
    parts: []const Part = &.{},

    /// Some of its letters. What it does not say is as in the rest of the text.
    pub const Part = struct {
        /// In bytes of the text, where characters start.
        start: u32,
        end: u32,
        family: ?u8 = null,
        /// Of its letters, in times the size of the text. A line is as tall as its largest part.
        scale: f32 = 1,
        color: ?scene.Color = null,
        /// Behind its letters.
        fill: scene.Color = .transparent,
        is_underlined: bool = false,
        is_struck: bool = false,
        /// How the line under it looks, when it is underlined, and the one through it, when it is
        /// struck.
        under: Line = .{},
        through: Line = .{},
        /// Of its letters, its lines and its fill, over the opacity of the element. With it, a hint
        /// is paler than the text around it in every theme.
        opacity: f32 = 1,
        /// Its letters are clicked apart from the rest of the text, and the pointer shows it.
        on_click: ?Handler = null,

        pub fn is_shaped_apart(part: *const Part) bool {
            return part.family != null or part.scale != 1;
        }
    };

    pub const Line = struct {
        /// Without one it is the color of the letters.
        color: ?scene.Color = null,
        /// Zero is what goes with the size of the letters.
        thickness: f32 = 0,
        /// As under a word that is wrong.
        is_wavy: bool = false,
    };

    pub const Marks = struct {
        /// A text that does not wrap moves inside its box to show it.
        caret: ?Caret = null,
        selection: ?Selection = null,
        /// What an input method is still composing.
        underline: ?Selection = null,
        /// In a text that wraps, a word that is wider than the line goes on in the next one, so
        /// that whoever writes it sees it. Without this it sticks out, as in a text that is only
        /// read.
        breaks_words: bool = false,
        /// Also without any letter it is as tall as a line, as what a person writes in, so that
        /// nothing moves with the first letter.
        keeps_line: bool = false,
        /// Only the first lines are seen, and there is only room for them. Zero for all of them, as
        /// it is always in a text with a caret.
        lines_max: u32 = 0,
        /// With `has_ellipsis` in a text that does not wrap: what does not fit is cut at the start
        /// of the line instead of at its end, as with a path, where the last name says the most.
        cuts_start: bool = false,
        /// The same in the middle, as with the name of a file, whose start and end both say
        /// something. Not with `cuts_start`.
        cuts_middle: bool = false,
    };

    /// Places are in bytes from the start of the text.
    pub const Caret = struct { offset: u32, color: scene.Color };
    pub const Selection = struct { start: u32, end: u32, color: scene.Color };

    pub const Style = struct {
        /// One of the families that the app gave when it started.
        family: u8 = 0,
        /// Of the letters, in the same units as everything else.
        size: f32 = 14,
        /// After each letter, in the same units. Less than zero brings them together, as large
        /// titles often want. Letters that are joined, as the ones of Arabic, stay as they are.
        letter_spacing: f32 = 0,
        /// From one line to the next, in times the size.
        line_height: f32 = 1.4,
        color: scene.Color = .{ .red = 0, .green = 0, .blue = 0 },
        alignment: Alignment = .start,
        /// Goes on in the next line when it does not fit. If not, only a line break starts one.
        wraps: bool = true,
        /// What does not fit ends in "…": each line of a text that does not wrap, which may then
        /// be as narrow as the "…", and the last one of `Marks.lines_max`. Not in one with a
        /// caret.
        has_ellipsis: bool = false,
    };
};

/// Between the letters, in em, as the glyphs are kept.
pub fn spacing_of(style: Text.Style) f32 {
    return if (style.letter_spacing == 0) 0 else style.letter_spacing / style.size;
}

/// Turns bytes into glyphs. Any bytes: they may come from outside and not even be text.
pub const TextMaker = struct {
    context: *anyopaque,
    /// How many glyphs it wrote in `storage`. The same bytes always give the same ones.
    compose: *const fn (
        context: *anyopaque,
        written: text.Written,
        storage: []text.Glyph,
    ) error{GlyphsFull}!u32,
    ellipsis: *const fn (context: *anyopaque, family: u8) text.Glyph,
    measures: *const fn (context: *anyopaque, family: u8) text.Measures,
};

/// What tells two texts apart without keeping their bytes. Two different ones look the same once in
/// 2^64, and then the window shows the old one.
pub const Fingerprint = struct {
    hash: u64,
    size: u32,
    family: u8,
    /// Of the parts with other glyphs, and of the space between letters. Zero without any.
    looks: u64 = 0,

    pub fn hash_of(bytes: []const u8) u64 {
        return std.hash.Wyhash.hash(0, bytes);
    }

    pub fn of(written: Text) Fingerprint {
        var looks: u64 = 0;
        for (written.parts) |*part| {
            // The rest of a part does not change the glyphs.
            if (!part.is_shaped_apart()) continue;
            const family = part.family orelse written.style.family;
            const said = [_]u32{ part.start, part.end, family, @bitCast(part.scale) };
            looks = std.hash.Wyhash.hash(looks, std.mem.asBytes(&said));
        }
        const spacing = spacing_of(written.style);
        if (spacing != 0) looks = std.hash.Wyhash.hash(looks, std.mem.asBytes(&spacing));
        return .{
            .hash = hash_of(written.bytes),
            .looks = looks,
            .size = @intCast(written.bytes.len),
            .family = written.style.family,
        };
    }
};

const Entry = struct {
    fingerprint: Fingerprint,
    style: Text.Style,
    marks: Text.Marks,
    /// How far to the left it is painted to show the caret.
    shift: f32 = 0,
    sections: Sections = .{},
    /// While it changes: the last section that stays before the new ones.
    gap: u32 = none,
    widths: text.Widths = .{ .min = 0, .max = 0, .lines = 0 },
    measures: text.Measures,
    parts: PartChain = .{},
    /// Some line may have another height.
    has_scales: bool = false,
    /// Of its largest letters.
    scale_max: f32 = 1,
    ellipsis: ?text.Glyph = null,

    fn lines_max(entry: *const Entry) u32 {
        const is_whole = entry.marks.lines_max == 0 or entry.marks.caret != null;
        return if (is_whole) std.math.maxInt(u32) else entry.marks.lines_max;
    }

    fn is_cut(entry: *const Entry) bool {
        return entry.style.has_ellipsis and !entry.style.wraps and entry.marks.caret == null;
    }

    /// Where the letters of a line stand. The room that is left over goes half above them and half
    /// below.
    fn baseline_of(entry: *const Entry, top: f32, scale: f32) f32 {
        const size = entry.style.size * scale;
        const letters = (entry.measures.ascent + entry.measures.descent) * size;
        const height = entry.line_height() * scale;
        return top + (height - letters) / 2 + entry.measures.ascent * size;
    }

    /// The top and the height of what letters can cover, whatever they are.
    fn letters_box(entry: *const Entry, baseline: f32, scale: f32) [2]f32 {
        const size = entry.style.size * scale;
        const height = (entry.measures.ascent + entry.measures.descent) * size;
        return .{ baseline - entry.measures.ascent * size, height };
    }

    /// How far letters may leave their lines, up and down.
    pub fn reach(entry: *const Entry) f32 {
        return entry.style.size * entry.scale_max;
    }

    fn line_height(entry: *const Entry) f32 {
        return entry.style.line_height * entry.style.size;
    }

    /// In em, so that it can be compared with the glyphs.
    fn limit(entry: *const Entry, width: f32) f32 {
        return if (entry.style.wraps) width / entry.style.size else std.math.floatMax(f32);
    }

    /// Where a line of this width starts, from the left of its box.
    fn left_of(entry: *const Entry, box_width: f32, width: f32, is_right_to_left: bool) f32 {
        const share: f32 = switch (entry.style.alignment) {
            .start => if (is_right_to_left) 1 else 0,
            .center => 0.5,
            .end => if (is_right_to_left) 0 else 1,
        };
        return (box_width - width * entry.style.size) * share;
    }
};

const PartChain = struct { first: u32 = none, count: u32 = 0 };

/// The parts of every text, each one with the next of the same text.
const PartStore = struct {
    parts: []Text.Part,
    next: []u32,
    /// Linked by `next` too.
    free: stdx.FreeList(u32, null) = .{},

    fn init(allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!PartStore {
        assert(count < unstyled);
        const parts = try stdx.reserve(allocator, Text.Part, count);
        errdefer stdx.release(allocator, parts);
        return .{
            .parts = parts,
            .next = try stdx.reserve(allocator, u32, count),
        };
    }

    fn deinit(store: *PartStore, allocator: std.mem.Allocator) void {
        stdx.release(allocator, store.parts);
        stdx.release(allocator, store.next);
        store.* = undefined;
    }

    fn add(store: *PartStore, parts: []const Text.Part) PartChain {
        assert(parts.len <= store.parts.len - store.free.used);
        var chain: PartChain = .{ .count = @intCast(parts.len) };
        var link: *u32 = &chain.first;
        for (parts) |part| {
            const index = store.free.take(store.next);
            store.parts[index] = part;
            link.* = index;
            link = &store.next[index];
            link.* = none;
        }
        return chain;
    }

    fn release(store: *PartStore, chain: PartChain) void {
        var index = chain.first;
        for (0..chain.count) |_| {
            const next = store.next[index];
            store.free.give_back(store.next, index);
            index = next;
        }
        assert(index == none);
    }

    fn walk(store: *const PartStore, chain: PartChain) PartWalk {
        return .{ .store = store, .index = chain.first };
    }
};

/// A letter of no part.
const unstyled = std.math.maxInt(u16);

/// Goes over the parts of a text from the first one to the last one.
pub const PartWalk = struct {
    store: *const PartStore,
    index: u32,

    pub fn next(walk: *PartWalk) ?*const Text.Part {
        if (walk.index == none) return null;
        defer walk.index = walk.store.next[walk.index];
        return &walk.store.parts[walk.index];
    }

    /// Which part has this byte, or `unstyled`. Only for bytes that do not go back.
    fn at(walk: *PartWalk, offset: u32) u16 {
        while (walk.index != none and walk.store.parts[walk.index].end <= offset) {
            walk.index = walk.store.next[walk.index];
        }
        if (walk.index == none or walk.store.parts[walk.index].start > offset) return unstyled;
        return @intCast(walk.index);
    }

    /// Of the largest letters in some bytes, which do not go back either.
    fn scale_in(walk: *PartWalk, start: u32, end: u32) f32 {
        var place = start;
        var largest: f32 = 0;
        while (place < end) {
            const found = walk.at(place);
            if (found != unstyled) {
                const part = &walk.store.parts[found];
                largest = @max(largest, part.scale);
                place = part.end;
                continue;
            }
            largest = @max(largest, 1);
            place = if (walk.index == none) end else walk.store.parts[walk.index].start;
        }
        return if (largest == 0) 1 else largest;
    }
};

pub const Texts = struct {
    entries: []Entry,
    slots: Slots,
    parts: PartStore,
    glyphs: text.GlyphStore,
    sections: SectionStore,
    /// See `sections.zig`.
    section_size_min: u32 = sections_zig.size_min_default,
    /// One line, while its glyphs are put in order.
    line: *[text.line_glyphs_max]text.Glyph,
    /// And its letters, while their places are looked at.
    letters: *text.LettersStorage,
    /// How many rows were gone through to say where they are, for tests and measurements.
    rows_walked: u64 = 0,
    /// Of how many rows the places of the letters were worked out, for tests.
    rows_measured_count: u64 = 0,
    /// And how many were looked at to find where a part of a text is.
    rows_searched_count: u64 = 0,

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Texts {
        // Otherwise the last block would have room that nobody counts.
        assert(limits.glyphs % text.glyphs_per_block == 0);
        const entries = try stdx.reserve(allocator, Entry, limits.texts);
        errdefer stdx.release(allocator, entries);
        var slots: Slots = try .init(allocator, limits.texts);
        errdefer slots.deinit(allocator);
        var glyphs: text.GlyphStore = try .init(allocator, limits.glyphs);
        errdefer glyphs.deinit(allocator);
        var sections: SectionStore = try .init(allocator, @intCast(glyphs.blocks.len));
        errdefer sections.deinit(allocator);
        var parts: PartStore = try .init(allocator, limits.text_parts);
        errdefer parts.deinit(allocator);
        const line = try allocator.create([text.line_glyphs_max]text.Glyph);
        errdefer allocator.destroy(line);
        return .{
            .entries = entries,
            .slots = slots,
            .parts = parts,
            .glyphs = glyphs,
            .sections = sections,
            .line = line,
            .letters = try allocator.create(text.LettersStorage),
        };
    }

    pub fn deinit(texts: *Texts, allocator: std.mem.Allocator) void {
        stdx.release(allocator, texts.entries);
        texts.slots.deinit(allocator);
        texts.parts.deinit(allocator);
        texts.glyphs.deinit(allocator);
        texts.sections.deinit(allocator);
        allocator.destroy(texts.line);
        allocator.destroy(texts.letters);
        texts.* = undefined;
    }

    pub fn is_same(texts: *const Texts, slot: u32, fingerprint: Fingerprint) bool {
        return std.meta.eql(texts.entries[slot].fingerprint, fingerprint);
    }

    pub fn blocks_of(texts: *const Texts, slot: u32) u32 {
        return texts.entries[slot].sections.blocks;
    }

    pub fn parts_of(texts: *const Texts, slot: u32) u32 {
        return texts.entries[slot].parts.count;
    }

    pub fn parts_used(texts: *const Texts) u32 {
        return texts.parts.free.used;
    }

    pub fn walk_parts(texts: *const Texts, slot: u32) PartWalk {
        return texts.parts.walk(texts.entries[slot].parts);
    }

    pub fn blocks_used(texts: *const Texts) u32 {
        return texts.glyphs.free.used;
    }

    pub const New = struct {
        written: Text,
        sections: []const sections_zig.New,
        /// Of all the sections that are new in this frame.
        glyphs: []const text.Glyph,
        measures: text.Measures,
        /// Only for a text that asks for it.
        ellipsis: ?text.Glyph,
    };

    /// Whoever calls has counted before that there is room.
    pub fn add(texts: *Texts, new: New) u32 {
        const slot = texts.slots.acquire();
        texts.entries[slot].sections = .{};
        texts.entries[slot].gap = none;
        texts.entries[slot].marks = marks_of(new.written);
        texts.entries[slot].shift = 0;
        texts.fill(slot, new);
        return slot;
    }

    /// Which sections of a text stay when it becomes this one.
    pub fn kept_in(texts: *const Texts, slot: u32, written: text.Written) sections_zig.Kept {
        const sections = texts.entries[slot].sections;
        return texts.sections.kept_in(sections, written, texts.section_size_min);
    }

    /// Takes out the sections between the first and the last ones that stay, and all the parts.
    /// `fill` comes later, when everything that goes has gone.
    pub fn cut(texts: *Texts, slot: u32, start: u32, end: u32) void {
        texts.release_parts(slot);
        const sections = &texts.entries[slot].sections;
        const items = texts.sections.items;
        var gap: u32 = none;
        for (0..start) |_| gap = if (gap == none) sections.first else items[gap].after;
        var after: u32 = none;
        for (0..end) |_| after = if (after == none) sections.last else items[after].before;
        texts.entries[slot].gap = gap;
        var index = if (gap == none) sections.first else items[gap].after;
        while (index != after) {
            const next = items[index].after;
            texts.glyphs.release(items[index].chain);
            texts.sections.remove(sections, index);
            index = next;
        }
    }

    /// Puts the new sections where `cut` took out the old ones.
    pub fn fill(texts: *Texts, slot: u32, new: New) void {
        const written = new.written;
        const breaks_words = marks_of(written).breaks_words;
        const broke_words = texts.entries[slot].marks.breaks_words;
        var sections = texts.entries[slot].sections;
        var before = texts.entries[slot].gap;
        for (new.sections) |*section| {
            const glyphs = new.glyphs[section.glyphs_first..][0..section.glyphs_count];
            const chain = texts.glyphs.add(glyphs);
            before = texts.sections.insert(&sections, before, .{
                .key = section.key,
                .size = section.size,
                .chain = chain,
                .widths = text.widths(texts.glyphs.cursor(chain), breaks_words),
                .is_right_to_left = glyphs[0].flags.is_right_to_left,
            });
        }
        texts.entries[slot] = .{
            .fingerprint = .of(written),
            .style = written.style,
            .marks = marks_of(written),
            .sections = sections,
            .measures = new.measures,
            .ellipsis = new.ellipsis,
            // How far it is moved to show the caret, which moves it as little as it can.
            .shift = texts.entries[slot].shift,
        };
        // The sections that stay were measured with the words as they were cut then.
        if (broke_words != breaks_words) texts.measure_again(slot) else texts.add_up_widths(slot);
        texts.write_parts(slot, written.parts);
    }

    /// From the ones of its sections.
    fn add_up_widths(texts: *Texts, slot: u32) void {
        const all = &texts.entries[slot].widths;
        all.* = .{ .min = 0, .max = 0, .lines = 0 };
        var index = texts.entries[slot].sections.first;
        while (index != none) : (index = texts.sections.items[index].after) {
            const each = &texts.sections.items[index].widths;
            all.min = @max(all.min, each.min);
            all.max = @max(all.max, each.max);
            all.lines += each.lines;
        }
    }

    /// When words may be broken and could not before, or the other way around.
    fn measure_again(texts: *Texts, slot: u32) void {
        const entry = &texts.entries[slot];
        var index = entry.sections.first;
        while (index != none) : (index = texts.sections.items[index].after) {
            const section = &texts.sections.items[index];
            const cursor = texts.glyphs.cursor(section.chain);
            section.widths = text.widths(cursor, entry.marks.breaks_words);
            section.measured = .{};
        }
        texts.add_up_widths(slot);
    }

    fn write_parts(texts: *Texts, slot: u32, parts: []const Text.Part) void {
        const entry = &texts.entries[slot];
        assert(entry.parts.count == 0);
        entry.parts = texts.parts.add(parts);
        entry.has_scales = false;
        entry.scale_max = 1;
        for (parts) |*part| {
            if (part.scale != 1) entry.has_scales = true;
            entry.scale_max = @max(entry.scale_max, part.scale);
        }
        var walk = texts.parts.walk(entry.parts);
        var place: u32 = 0;
        var index = entry.sections.first;
        while (index != none) {
            const section = &texts.sections.items[index];
            _ = walk.at(place);
            section.part = walk.index;
            place += section.size;
            index = section.after;
        }
    }

    /// Before `restyle`, once for every text that stays, so that they do not need room twice.
    pub fn release_parts(texts: *Texts, slot: u32) void {
        const entry = &texts.entries[slot];
        texts.parts.release(entry.parts);
        entry.parts = .{};
    }

    pub fn release(texts: *Texts, slot: u32) void {
        texts.cut(slot, 0, 0);
        texts.slots.release(slot);
    }

    /// True when it takes another room than before. `ellipsis` as in `New`.
    pub fn restyle(texts: *Texts, slot: u32, written: Text, ellipsis: ?text.Glyph) bool {
        const entry = &texts.entries[slot];
        const before = entry.style;
        const broke_words = entry.marks.breaks_words;
        const was_cut = entry.is_cut();
        const lines_before = entry.lines_max();
        const kept_line = entry.marks.keeps_line;
        const style = written.style;
        entry.style = style;
        entry.marks = marks_of(written);
        assert(before.family == style.family);
        entry.ellipsis = ellipsis;
        texts.write_parts(slot, written.parts);
        if (broke_words != entry.marks.breaks_words) {
            texts.measure_again(slot);
            return true;
        }
        if (was_cut != entry.is_cut() or lines_before != entry.lines_max()) return true;
        if (kept_line != entry.marks.keeps_line) return true;
        if (before.size != style.size or before.line_height != style.line_height) return true;
        return before.wraps != style.wraps;
    }

    pub fn widths(texts: *const Texts, slot: u32) layout.Range {
        const entry = &texts.entries[slot];
        const size = entry.style.size;
        const widest = entry.widths.max * size;
        if (entry.is_cut()) {
            return .{ .min = @min(widest, entry.ellipsis.?.advance * size), .max = widest };
        }
        const narrowest = if (entry.style.wraps) entry.widths.min * size else widest;
        return .{ .min = narrowest, .max = widest };
    }

    pub fn height(texts: *const Texts, slot: u32, width: f32) f32 {
        const entry = &texts.entries[slot];
        if (entry.fingerprint.size == 0) {
            return if (entry.marks.keeps_line) entry.line_height() else 0;
        }
        // Almost every text of an app has all the room that it wants.
        if (!entry.has_scales and entry.widths.have_room(entry.limit(width))) {
            const lines = @min(entry.widths.lines, entry.lines_max());
            return @as(f32, @floatFromInt(lines)) * entry.line_height();
        }
        return texts.height_of(slot, .{ .x = 0, .y = 0, .width = width, .height = 0 });
    }

    /// From the top of a text to where the letters of its first line stand.
    pub fn first_baseline(texts: *const Texts, slot: u32, width: f32) f32 {
        const entry = &texts.entries[slot];
        if (!entry.has_scales) return entry.baseline_of(0, 1);
        var rows = texts.rows_of(slot, .{ .x = 0, .y = 0, .width = width, .height = 0 });
        const row = rows.next() orelse return entry.baseline_of(0, 1);
        return row.baseline;
    }

    /// Goes over the glyphs that may be seen, from the first line to the last one.
    pub fn glyphs_in(texts: *const Texts, slot: u32, box: scene.Rect, clip: scene.Clip) Seen {
        const entry = &texts.entries[slot];
        return .{
            .texts = texts,
            .entry = entry,
            .color = entry.style.color,
            .clip = clip,
            .rows = texts.rows_of(slot, box),
            .parts = texts.parts.walk(entry.parts),
        };
    }

    pub const Range = struct { start: u32, end: u32 };

    /// The row that a letter is in, in bytes, with the break or the spaces that end it.
    pub fn row_at(texts: *Texts, slot: u32, box: scene.Rect, offset: u32) Range {
        const size = texts.entries[slot].fingerprint.size;
        var found: Range = .{ .start = 0, .end = 0 };
        var rows = texts.rows_of(slot, box);
        rows.pass_before(offset);
        while (rows.next()) |row| {
            texts.rows_walked += 1;
            found = .{ .start = row.line.offset, .end = rows.lines.offset };
            if (offset < found.end) return found;
            // Below a break at the very end is a row with nothing yet.
            if (found.end == size and text.ends_with_break(row.line)) {
                return .{ .start = size, .end = size };
            }
        }
        return found;
    }

    /// Where a caret goes at the end of the row that a letter is in. When another one follows, that
    /// is before the break or the last space, as for a press beside the row: after it the caret is
    /// at the start of the next one.
    pub fn row_end(texts: *Texts, slot: u32, box: scene.Rect, offset: u32) u32 {
        const entry = &texts.entries[slot];
        const size = entry.fingerprint.size;
        var rows = texts.rows_of(slot, box);
        rows.pass_before(offset);
        while (rows.next()) |row| {
            texts.rows_walked += 1;
            const end = rows.lines.offset;
            const is_followed = end < size or text.ends_with_break(row.line);
            if (!is_followed) return end;
            if (offset >= end) continue;
            const letters = texts.letters_in(&row, entry.style.size);
            return if (letters.len == 0) row.line.offset else before_end(letters, end);
        }
        return size;
    }

    /// The rows from the first one, for who wants several of them: `row_at` goes through those
    /// before it each time. As there, below a break at the very end is a row with nothing yet.
    pub const RowRanges = struct {
        texts: *Texts,
        rows: Rows,
        /// Of the text.
        size: u32,
        /// That row is the next one.
        has_empty: bool = false,

        pub fn next(ranges: *RowRanges) ?Range {
            if (ranges.has_empty) {
                ranges.has_empty = false;
                return .{ .start = ranges.size, .end = ranges.size };
            }
            const row = ranges.rows.next() orelse return null;
            ranges.texts.rows_walked += 1;
            const end = ranges.rows.lines.offset;
            ranges.has_empty = end == ranges.size and text.ends_with_break(row.line);
            return .{ .start = row.line.offset, .end = end };
        }
    };

    pub fn row_ranges(texts: *Texts, slot: u32, box: scene.Rect) RowRanges {
        const size = texts.entries[slot].fingerprint.size;
        return .{ .texts = texts, .rows = texts.rows_of(slot, box), .size = size };
    }

    fn rows_of(texts: *const Texts, slot: u32, box: scene.Rect) Rows {
        const entry = &texts.entries[slot];
        const limit = entry.limit(box.width);
        var lines: text.Lines = .init(texts.glyphs.cursor(.{}), limit);
        lines.breaks_words = entry.marks.breaks_words;
        return .{
            .texts = texts,
            .entry = entry,
            .box = box,
            .lines = lines,
            .lines_left = entry.lines_max(),
            .after = entry.sections.first,
            .parts = texts.parts.walk(entry.parts),
            .top = box.y,
        };
    }

    /// From the top of its box to the end of its last row.
    pub fn height_of(texts: *const Texts, slot: u32, box: scene.Rect) f32 {
        var rows = texts.rows_of(slot, box);
        while (rows.ahead()) |section| rows.pass(section);
        // Of a section that is not seen whole.
        while (rows.next()) |_| {}
        return rows.top - box.y;
    }

    /// The middle of the line that is `count` lines below the one at `y`, or above it when that is
    /// negative. Outside of the text there are lines too, as tall as a usual one.
    pub fn y_after(texts: *const Texts, slot: u32, box: scene.Rect, y: f32, count: i32) f32 {
        const entry = &texts.entries[slot];
        const usual = entry.line_height();
        if (!entry.has_scales) return y + @as(f32, @floatFromInt(count)) * usual;
        var rows = texts.rows_of(slot, box);
        var index: i32 = 0;
        while (rows.ahead()) |section| {
            if (!(section.bottom <= y)) break;
            index += @intCast(section.measured.lines);
            rows.pass(section);
        }
        index += @intCast(rows.start_late(.{ .y = y }));
        while (rows.next()) |_| : (index += 1) {
            if (y < rows.top) break;
        }
        const wanted = index + count;
        if (wanted < 0) return box.y - usual / 2;
        rows = texts.rows_of(slot, box);
        index = 0;
        while (rows.ahead()) |section| {
            const lines: i32 = @intCast(section.measured.lines);
            if (index + lines > wanted) break;
            index += lines;
            rows.pass(section);
        }
        index += @intCast(rows.start_late(.{ .lines = @intCast(wanted - index) }));
        while (rows.next()) |row| : (index += 1) {
            if (index == wanted) return row.top + row.height / 2;
        }
        return rows.top + usual / 2;
    }

    /// The letters of a row from left to right, from where its first ones start. Between the two
    /// halves of one that is cut in the middle there is the room of the "…".
    fn letters_in(texts: *Texts, row: *const Row, size: f32) []const text.Letters {
        texts.rows_measured_count += 1;
        const first = text.letters_of(row.line, texts.letters);
        const rest = row.rest orelse return first;
        const count = first.len;
        const last = text.letters_of(rest.line, texts.letters[count..]);
        const away = (rest.left - row.left) / size;
        for (texts.letters[count..][0..last.len]) |*each| each.left += away;
        const all = texts.letters[0 .. count + last.len];
        if (row.line.is_right_to_left) std.mem.rotate(text.Letters, all, count);
        return all;
    }

    /// Where the caret goes, or null when there is none.
    pub fn caret_in(texts: *Texts, slot: u32, box: scene.Rect) ?scene.Rect {
        const caret = texts.entries[slot].marks.caret orelse return null;
        return texts.caret_at(slot, box, caret.offset);
    }

    /// Where a caret at this byte would be painted. The spaces at the end of a row that wraps go on
    /// out of its box, and a caret after them waits at the edge, where it can be seen.
    pub fn caret_at(texts: *Texts, slot: u32, box: scene.Rect, offset: u32) scene.Rect {
        var caret = texts.caret_among_letters(slot, box, offset);
        // One line moves sideways to show it.
        if (!texts.entries[slot].style.wraps) return caret;
        const last = @floor(box.x + box.width - caret_width);
        caret.x = @max(@round(box.x), @min(caret.x, last));
        return caret;
    }

    /// Where it is among the letters of its row, also out of the box. The moves by rows keep it.
    pub fn caret_among_letters(
        texts: *Texts,
        slot: u32,
        box: scene.Rect,
        offset: u32,
    ) scene.Rect {
        const entry = &texts.entries[slot];
        const size = entry.style.size;
        // The last line that starts at the caret or before it, and what there is after it.
        var last: ?Row = null;
        var bottom = box.y;
        var end: u32 = 0;
        var rows = texts.rows_of(slot, box);
        rows.pass_before(offset);
        while (rows.next()) |row| {
            if (row.line.offset > offset) break;
            last = row;
            bottom = rows.top;
            end = rows.lines.offset;
        }
        var x = box.x + entry.left_of(box.width, 0, false);
        var baseline = entry.baseline_of(bottom, 1);
        // It is as tall as the letter that was written last.
        var scale: f32 = 1;
        if (last) |row| if (offset != end or !text.ends_with_break(row.line)) {
            const letters = texts.letters_in(&row, size);
            x = row.left + text.x_of(letters, offset) * size;
            baseline = row.baseline;
            scale = texts.scale_at(slot, if (offset > row.line.offset) offset - 1 else offset);
        };
        const letters = entry.letters_box(baseline, scale);
        // On a whole pixel it is sharp. Letters have some room before them, and none after.
        return .{ .x = @round(x), .y = letters[0], .width = caret_width, .height = letters[1] };
    }

    fn scale_at(texts: *const Texts, slot: u32, offset: u32) f32 {
        var parts = texts.walk_parts(slot);
        var place: u32 = 0;
        var index = texts.entries[slot].sections.first;
        while (index != none) {
            const section = &texts.sections.items[index];
            if (place > offset) break;
            parts.index = section.part;
            place += section.size;
            index = section.after;
        }
        const found = parts.at(offset);
        return if (found == unstyled) 1 else texts.parts.parts[found].scale;
    }

    /// Moves a text that does not wrap as little as possible to show its caret. The result is how
    /// far to the left it has to be painted.
    pub fn follow_caret(texts: *Texts, slot: u32, box: scene.Rect) f32 {
        const entry = &texts.entries[slot];
        if (entry.style.wraps or entry.marks.caret == null) {
            entry.shift = 0;
            return 0;
        }
        const caret = texts.caret_in(slot, box).?;
        const from = caret.x - box.x;
        // After the spaces at the end of a line that goes from right to left it is left of it.
        var left: f32 = @min(0, from);
        var right: f32 = from + caret.width;
        var rows = texts.rows_of(slot, box);
        while (rows.next_extent()) |extent| {
            left = @min(left, extent[0]);
            right = @max(right, extent[1]);
        }
        var shift = @max(entry.shift, from + caret.width - box.width);
        shift = @min(shift, from);
        // Without leaving a gap at any side.
        entry.shift = std.math.clamp(shift, left, @max(left, right - box.width));
        return entry.shift;
    }

    /// Where a part of the text is, piece by piece. Letters that go in two directions make several.
    pub fn pieces_in(texts: *Texts, slot: u32, box: scene.Rect, range: Text.Selection) Pieces {
        return .{ .texts = texts, .rows = texts.rows_of(slot, box), .range = range };
    }

    /// The same, only of the lines that may be seen.
    pub fn pieces_seen(
        texts: *Texts,
        slot: u32,
        box: scene.Rect,
        range: Text.Selection,
        clip: scene.Clip,
    ) Pieces {
        var pieces = texts.pieces_in(slot, box, range);
        pieces.clip = clip;
        return pieces;
    }

    /// The parts of a text in the sections that may be seen, and the byte where those end.
    pub const PartsSeen = struct { walk: PartWalk, end: u32 };

    pub fn parts_in(texts: *const Texts, slot: u32, box: scene.Rect, clip: scene.Clip) PartsSeen {
        const reach = texts.entries[slot].reach();
        var rows = texts.rows_of(slot, box);
        while (rows.ahead()) |section| {
            if (!(section.bottom + reach <= clip.top)) break;
            rows.pass(section);
        }
        const walk = rows.parts;
        while (rows.ahead()) |section| {
            if (rows.top - reach >= clip.bottom) break;
            rows.pass(section);
        }
        // Of a section that is not seen whole.
        if (rows.top - reach < clip.bottom) while (rows.next()) |_| {};
        return .{ .walk = walk, .end = rows.lines.offset };
    }

    /// Of the parts of the text, once `Pieces.turn_to` says which one. The spaces at the end of a
    /// line have no line under them and no fill, as they are not seen.
    pub fn part_pieces_in(texts: *Texts, slot: u32, box: scene.Rect) Pieces {
        var pieces = texts.pieces_in(slot, box, .{ .start = 0, .end = 0, .color = .transparent });
        pieces.has_last_spaces = false;
        return pieces;
    }

    /// The byte that is closest to a point, between two letters.
    pub fn offset_at(texts: *Texts, slot: u32, box: scene.Rect, x: f32, y: f32) u32 {
        return texts.place_at(slot, box, x, y, false);
    }

    /// Where the letter under a point starts. To the right of a line it is its last one, and never
    /// what ends it.
    pub fn letter_at(texts: *Texts, slot: u32, box: scene.Rect, x: f32, y: f32) u32 {
        return texts.place_at(slot, box, x, y, true);
    }

    fn place_at(
        texts: *Texts,
        slot: u32,
        box: scene.Rect,
        x: f32,
        y: f32,
        is_letter: bool,
    ) u32 {
        const entry = &texts.entries[slot];
        var rows = texts.rows_of(slot, box);
        var found: u32 = 0;
        while (rows.ahead()) |section| {
            if (section.is_last or !(section.bottom <= y)) break;
            rows.pass(section);
        }
        _ = rows.start_late(.{ .y = y });
        while (rows.next()) |row| {
            // It is in a later one. Below them all it is in the last one.
            if (y >= rows.top and rows.is_followed()) continue;
            const letters = texts.letters_in(&row, entry.style.size);
            found = row.line.offset;
            const has_break = text.ends_with_break(row.line);
            if (letters.len > 0) {
                found = text.offset_at(letters, (x - row.left) / entry.style.size);
                // The offset where the next line starts is shown there, so on this one the
                // cursor stays before what ends it: a line break, or a space where it wraps.
                const is_next = has_break or rows.lines.offset < entry.fingerprint.size;
                const is_past = found == rows.lines.offset and is_next;
                if (is_letter) {
                    const end: ?u32 = if (is_next) rows.lines.offset else null;
                    found = text.letter_at(letters, (x - row.left) / entry.style.size, end);
                } else if (is_past and y < rows.top) found = before_end(letters, found);
            }
            if (y < rows.top) break;
            // Below a break at the very end is a line with nothing yet.
            if (has_break and rows.lines.offset == entry.fingerprint.size) {
                found = entry.fingerprint.size;
            }
        }
        return found;
    }
};

const caret_width = 2;

/// Where the letters that end at `end` start.
fn before_end(letters: []const text.Letters, end: u32) u32 {
    for (letters) |each| {
        if (each.offset + each.size == end) return each.offset;
    }
    unreachable;
}

fn marks_of(written: Text) Text.Marks {
    return if (written.marks) |marks| marks.* else .{};
}

/// A line in its place.
const Row = struct {
    /// Only what is seen of it.
    line: text.Line,
    left: f32,
    top: f32,
    height: f32,
    /// Where its letters stand.
    baseline: f32,
    /// Where the "…" goes, if it does not fit.
    ellipsis: ?f32 = null,
    /// What is seen after the "…" of one that is cut in the middle. Its left is a place of the box
    /// too.
    rest: ?struct { line: text.Line, left: f32 } = null,
};

/// Goes over the lines from the first one to the last one, or passes over whole sections of them.
const Rows = struct {
    texts: *const Texts,
    entry: *const Entry,
    box: scene.Rect,
    /// Of the section that is open. Between two of them it has no more.
    lines: text.Lines,
    /// How many more may be seen.
    lines_left: u32,
    /// The section that comes after it.
    after: u32,
    parts: PartWalk,
    /// Of the next line.
    top: f32,
    /// How far down that is, in times the height of a usual line: the sections that ended, and what
    /// came of this one. They are added apart, so that passing over a section ends exactly where
    /// going through its lines does.
    above: f32 = 0,
    inside: f32 = 0,

    /// A section before any of its lines.
    const Ahead = struct {
        section: *const Section,
        measured: Measured,
        /// In bytes of the text.
        end: u32,
        bottom: f32,
        /// Nothing more is seen after it.
        is_last: bool,
    };

    /// The next section, if none is open and it is seen whole.
    fn ahead(rows: *const Rows) ?Ahead {
        if (rows.lines.cursor.left > 0 or rows.after == none) return null;
        const section = &rows.texts.sections.items[rows.after];
        const measured = rows.measure(section);
        if (measured.lines > rows.lines_left) return null;
        return .{
            .section = section,
            .measured = measured,
            .end = rows.lines.offset + section.size,
            .bottom = rows.top_at(rows.above + measured.height),
            .is_last = section.after == none or measured.lines == rows.lines_left,
        };
    }

    fn pass(rows: *Rows, passed: Ahead) void {
        rows.lines.offset = passed.end;
        rows.after = passed.section.after;
        rows.above += passed.measured.height;
        rows.lines_left -= passed.measured.lines;
        rows.top = passed.bottom;
        if (rows.after != none) rows.parts.index = rows.texts.sections.items[rows.after].part;
    }

    /// The sections that end at a byte or before it, but never the last one.
    fn pass_before(rows: *Rows, offset: u32) void {
        while (rows.ahead()) |section| {
            if (section.is_last or section.end > offset) break;
            rows.pass(section);
        }
        _ = rows.start_late(.{ .offset = offset });
    }

    /// What may be passed over: any of these is enough.
    const Unwanted = struct {
        /// The lines before the one with this byte.
        offset: u32 = 0,
        /// Those that end here or higher.
        y: f32 = -std.math.inf(f32),
        /// How far below its line a letter may be seen.
        reach: f32 = 0,
        /// The first ones of the section.
        lines: u32 = 0,
    };

    /// Opens the next section at the last of its stops with nothing before it that is wanted. How
    /// many lines were passed over.
    fn start_late(rows: *Rows, unwanted: Unwanted) u32 {
        const section = (rows.ahead() orelse return 0).section;
        const stops = rows.texts.sections.stops;
        var last: ?*const Stop = null;
        var index = section.stop_first;
        while (index != none) : (index = stops[index].after) {
            const stop = &stops[index];
            const is_before = rows.lines.offset + stop.offset <= unwanted.offset;
            const top = rows.top_at(rows.above + stop.height);
            const is_above = top + unwanted.reach <= unwanted.y;
            if (!is_before and !is_above and stop.lines > unwanted.lines) break;
            last = stop;
        }
        const stop = last orelse return 0;
        if (!rows.open()) unreachable;
        rows.lines.cursor.block = stop.block;
        rows.lines.cursor.index = stop.index;
        rows.lines.cursor.left = stop.left;
        rows.lines.offset += stop.offset;
        rows.lines_left -= stop.lines;
        rows.inside = stop.height;
        rows.top = rows.top_at(rows.above + rows.inside);
        return stop.lines;
    }

    fn top_at(rows: *const Rows, height: f32) f32 {
        return rows.box.y + height * rows.entry.line_height();
    }

    /// The section remembers it for the next time.
    fn measure(rows: *const Rows, section: *Section) Measured {
        const limit = rows.lines.width;
        if (section.measured.limit == limit) return section.measured;
        var measured: Measured = .{ .limit = limit };
        var lines = rows.lines;
        lines.cursor = rows.texts.glyphs.cursor(section.chain);
        const has_scales = rows.entry.has_scales;
        if (!has_scales and section.stop_first == none) {
            const has_room = section.widths.have_room(limit);
            measured.lines = if (has_room) section.widths.lines else text.count(lines);
            measured.height = @floatFromInt(measured.lines);
        } else {
            var parts = rows.parts;
            const stops = rows.texts.sections.stops;
            const distance = rows.texts.sections.stop_distance;
            var index = section.stop_first;
            var place = distance;
            while (lines.next()) |line| {
                while (index != none and place < section.chain.count - lines.cursor.left) {
                    const stop = &stops[index];
                    stop.* = .{
                        .block = line.start.block,
                        .index = line.start.index,
                        .left = line.start.left,
                        .offset = line.offset - rows.lines.offset,
                        .lines = measured.lines,
                        .height = measured.height,
                        .after = stop.after,
                    };
                    index = stop.after;
                    place += distance;
                }
                measured.lines += 1;
                measured.height += if (has_scales)
                    parts.scale_in(line.offset, lines.offset)
                else
                    1;
            }
            assert(index == none);
        }
        section.measured = measured;
        return measured;
    }

    /// Where the next line starts and ends, from the left of the box. A section with only one, as
    /// they often are when nothing wraps, is not gone through.
    fn next_extent(rows: *Rows) ?[2]f32 {
        const size = rows.entry.style.size;
        if (rows.ahead()) |each| if (each.section.widths.lines == 1) {
            const width = each.section.widths.max;
            const is_right_to_left = each.section.is_right_to_left;
            const left = rows.entry.left_of(rows.box.width, width, is_right_to_left);
            rows.pass(each);
            return .{ left, left + width * size };
        };
        const row = rows.next() orelse return null;
        const left = row.left - rows.box.x;
        return .{ left, left + row.line.width * size };
    }

    fn open(rows: *Rows) bool {
        if (rows.after == none) return false;
        const section = &rows.texts.sections.items[rows.after];
        rows.lines.cursor = rows.texts.glyphs.cursor(section.chain);
        rows.after = section.after;
        return true;
    }

    /// Whether there is another line after the last one that `next` gave.
    fn is_followed(rows: *const Rows) bool {
        return rows.lines_left > 0 and (rows.lines.cursor.left > 0 or rows.after != none);
    }

    fn next(rows: *Rows) ?Row {
        const entry = rows.entry;
        if (rows.lines_left == 0) return null;
        if (rows.lines.cursor.left == 0 and !rows.open()) return null;
        rows.lines_left -= 1;
        const line = rows.lines.next().?;
        const scale = if (entry.has_scales)
            rows.parts.scale_in(line.offset, rows.lines.offset)
        else
            1;
        const top = rows.top;
        const height = entry.line_height() * scale;
        rows.inside += scale;
        rows.top = rows.top_at(rows.above + rows.inside);
        if (rows.lines.cursor.left == 0) {
            rows.above += rows.inside;
            rows.inside = 0;
        }
        var row: Row = .{
            .line = line,
            .left = undefined,
            .top = top,
            .height = height,
            .baseline = entry.baseline_of(top, scale),
        };
        const size = entry.style.size;
        const width = rows.box.width;
        const is_right_to_left = line.is_right_to_left;
        const has_more = rows.lines.cursor.left > 0 or rows.after != none;
        const is_last_seen = rows.lines_left == 0 and has_more and entry.style.has_ellipsis;
        // What comes back from the layout may have another rounding.
        const has_room = !entry.is_cut() or line.width * size <= width + 0.01;
        if (has_room and !is_last_seen) {
            row.left = rows.box.x + entry.left_of(width, line.width, is_right_to_left);
            return row;
        }
        const advance = entry.ellipsis.?.advance;
        const room = @max(0, width / size - advance);
        if (entry.marks.cuts_middle and !has_room) {
            rows.cut_middle(&row, room);
            return row;
        }
        // A last line that fits says that there are more of them after it.
        const cuts_start = entry.marks.cuts_start and !has_room;
        row.line = if (cuts_start)
            text.shortened_before(line, room)
        else
            text.shortened(line, room);
        const whole = row.line.width + advance;
        const left = rows.box.x + entry.left_of(width, whole, is_right_to_left);
        const is_first = is_right_to_left != cuts_start;
        row.left = if (is_first) left + advance * size else left;
        row.ellipsis = if (is_first) left else left + row.line.width * size;
        return row;
    }

    /// Half of the room is for its first letters, and what they leave is for the last ones. Both
    /// halves go in the direction of the line.
    fn cut_middle(rows: *const Rows, row: *Row, room: f32) void {
        const entry = rows.entry;
        const size = entry.style.size;
        const is_right_to_left = row.line.is_right_to_left;
        var last = row.line;
        // A hyphen at its end is only there where a text wraps.
        assert(!last.has_hyphen);
        row.line = text.shortened(row.line, room / 2);
        last = text.shortened_before(last, @max(0, room - row.line.width));
        const advance = entry.ellipsis.?.advance;
        const whole = row.line.width + advance + last.width;
        const left = rows.box.x + entry.left_of(rows.box.width, whole, is_right_to_left);
        const before = if (is_right_to_left) last.width else row.line.width;
        const after = left + (before + advance) * size;
        row.ellipsis = left + before * size;
        row.left = if (is_right_to_left) after else left;
        row.rest = .{ .line = last, .left = if (is_right_to_left) left else after };
    }
};

pub const Pieces = struct {
    texts: *Texts,
    rows: Rows,
    range: Text.Selection,
    /// The lines outside of it have no pieces.
    clip: scene.Clip = .everywhere,
    has_last_spaces: bool = true,
    row: Row = undefined,
    /// Of the whole line, and the ones that are left of it.
    row_letters: []const text.Letters = &.{},
    letters: []const text.Letters = &.{},

    /// To a part that starts where the one before it ended, or after. It goes on from that line,
    /// so all the parts of a text cost one walk over its lines.
    pub fn turn_to(pieces: *Pieces, part: *const Text.Part) void {
        assert(part.start >= pieces.range.end);
        pieces.range = .{ .start = part.start, .end = part.end, .color = .transparent };
        pieces.letters = pieces.row_letters;
    }

    pub fn next(pieces: *Pieces) ?scene.Rect {
        const entry = pieces.rows.entry;
        const range = pieces.range;
        if (range.start >= range.end) return null;
        while (true) {
            if (pieces.letters.len == 0) {
                // The next line starts there, and a later part may be in this one.
                if (pieces.rows.lines.offset >= range.end) return null;
                const reach = entry.reach();
                if (pieces.rows.top - reach >= pieces.clip.bottom) return null;
                while (pieces.rows.ahead()) |section| {
                    const is_above = section.bottom + reach <= pieces.clip.top;
                    if (section.end > range.start and !is_above) break;
                    pieces.rows.pass(section);
                }
                _ = pieces.rows.start_late(.{
                    .offset = range.start,
                    .y = pieces.clip.top,
                    .reach = reach,
                });
                pieces.row = pieces.rows.next() orelse return null;
                pieces.texts.rows_searched_count += 1;
                pieces.row_letters = &.{};
                // Its letters are only worked out if some are in the range.
                if (pieces.rows.lines.offset <= range.start) continue;
                if (pieces.rows.top + reach <= pieces.clip.top) continue;
                if (!pieces.has_last_spaces) {
                    const row = &pieces.row;
                    row.line.count_whole = row.line.count;
                    if (row.rest) |*rest| rest.line.count_whole = rest.line.count;
                }
                pieces.row_letters = pieces.texts.letters_in(&pieces.row, entry.style.size);
                pieces.letters = pieces.row_letters;
                if (pieces.letters.len == 0) continue;
            }
            const piece = pieces.take_piece(range) orelse continue;
            return .{
                .x = pieces.row.left + piece[0] * entry.style.size,
                .y = pieces.row.top,
                .width = (piece[1] - piece[0]) * entry.style.size,
                .height = pieces.row.height,
            };
        }
    }

    /// Behind the letters of the last piece, when they are `scale` times as large as the text.
    pub fn behind(pieces: *const Pieces, piece: scene.Rect, scale: f32) scene.Rect {
        const letters = pieces.rows.entry.letters_box(pieces.row.baseline, scale);
        return .{ .x = piece.x, .y = letters[0], .width = piece.width, .height = letters[1] };
    }

    /// The line under the letters of the last piece, halfway to the lowest that they reach. As
    /// thick as `thickness`, or as goes with the letters when that is zero.
    pub fn under(pieces: *const Pieces, piece: scene.Rect, scale: f32, thickness: f32) scene.Rect {
        const entry = pieces.rows.entry;
        const depth = entry.measures.descent / 2 * entry.style.size * scale;
        return pieces.line_at(piece, pieces.row.baseline + depth, scale, thickness);
    }

    /// The line through them, at half of the height of the small ones.
    pub fn through(
        pieces: *const Pieces,
        piece: scene.Rect,
        scale: f32,
        thickness: f32,
    ) scene.Rect {
        const height = pieces.rows.entry.style.size * scale * 0.25;
        return pieces.line_at(piece, pieces.row.baseline - height, scale, thickness);
    }

    fn line_at(
        pieces: *const Pieces,
        piece: scene.Rect,
        y: f32,
        scale: f32,
        thickness: f32,
    ) scene.Rect {
        const size = pieces.rows.entry.style.size * scale;
        const usual = @max(1, @round(size / 16));
        return .{
            .x = piece.x,
            .y = @round(y),
            .width = piece.width,
            .height = if (thickness == 0) usual else thickness,
        };
    }

    /// The next letters that are selected and touch each other, from edge to edge in em. Null when
    /// the line has no more.
    fn take_piece(pieces: *Pieces, range: Text.Selection) ?[2]f32 {
        var piece: ?[2]f32 = null;
        while (pieces.letters.len > 0) {
            const letters = pieces.letters[0];
            const start = @max(range.start, letters.offset);
            const end = @min(range.end, letters.offset + letters.size);
            if (start >= end) {
                if (piece != null) return piece;
                pieces.letters = pieces.letters[1..];
                continue;
            }
            const edges = [2]f32{ letters.edge(start), letters.edge(end) };
            const left = @min(edges[0], edges[1]);
            const right = @max(edges[0], edges[1]);
            if (piece) |*open| {
                // Letters that are joined may be selected only in part.
                if (left > open[1] + 0.001) return piece;
                open[1] = right;
            } else piece = .{ left, right };
            pieces.letters = pieces.letters[1..];
        }
        return piece;
    }
};

pub const Seen = struct {
    texts: *const Texts,
    entry: *const Entry,
    /// Of the letters that are in no part, or in one without a color.
    color: scene.Color,
    clip: scene.Clip,
    rows: Rows,
    /// Of the letters that come next.
    parts: PartWalk,
    glyphs: []const text.Glyph = &.{},
    x: f32 = 0,
    row: Row = .{ .line = undefined, .left = 0, .top = 0, .height = 0, .baseline = 0 },

    pub fn next(seen: *Seen) ?scene.NamedGlyph {
        const style = &seen.entry.style;
        const glyph = while (true) {
            while (seen.glyphs.len == 0) {
                if (seen.row.ellipsis) |x| {
                    seen.row.ellipsis = null;
                    return seen.place(&seen.entry.ellipsis.?, x, style.size, seen.color);
                }
                if (seen.row.rest) |rest| {
                    seen.row.rest = null;
                    seen.x = rest.left;
                    seen.glyphs = seen.glyphs_of(rest.line);
                    continue;
                }
                if (!seen.next_line()) return null;
            }
            const first = &seen.glyphs[0];
            seen.glyphs = seen.glyphs[1..];
            // In the middle of a line it is not seen.
            if (!first.flags.is_soft_hyphen) break first;
        };
        defer seen.x += glyph.advance * style.size;
        const number = if (seen.entry.parts.count == 0) unstyled else glyph.size;
        if (number == unstyled) return seen.place(glyph, seen.x, style.size, seen.color);
        const part = &seen.texts.parts.parts[number];
        const color = (part.color orelse seen.color).faded(part.opacity);
        return seen.place(glyph, seen.x, style.size * part.scale, color);
    }

    fn place(
        seen: *const Seen,
        glyph: *const text.Glyph,
        x: f32,
        size: f32,
        color: scene.Color,
    ) scene.NamedGlyph {
        const per_part = seen.entry.style.size / text.parts_per_em;
        return .{
            .x = x + @as(f32, @floatFromInt(glyph.x)) * per_part,
            .y = seen.row.baseline - @as(f32, @floatFromInt(glyph.y)) * per_part,
            .size = size,
            .advance = glyph.advance * seen.entry.style.size,
            .name = @bitCast(glyph.name),
            .color = color,
        };
    }

    /// False after the last one.
    fn next_line(seen: *Seen) bool {
        const entry = seen.entry;
        // Letters may leave a line that is low for them. Lines go downwards, so after one that is
        // below, nothing can be seen either.
        const reach = entry.reach();
        while (seen.rows.ahead()) |section| {
            if (!(section.bottom + reach <= seen.clip.top)) break;
            seen.rows.pass(section);
            seen.parts = seen.rows.parts;
        }
        _ = seen.rows.start_late(.{ .y = seen.clip.top, .reach = reach });
        if (seen.rows.top - reach >= seen.clip.bottom) return false;
        const row = seen.rows.next() orelse return false;
        seen.row = row;
        if (seen.rows.top + reach <= seen.clip.top) {
            seen.row.ellipsis = null;
            seen.row.rest = null;
            return true;
        }
        seen.x = row.left;
        seen.glyphs = seen.glyphs_of(row.line);
        return true;
    }

    fn glyphs_of(seen: *Seen, line: text.Line) []const text.Glyph {
        if (seen.entry.parts.count == 0) return text.visual(line, seen.texts.line);
        return if (line.count == 0) &.{} else seen.with_parts(line);
    }

    /// The glyphs from left to right, each one with the number of its part instead of its size.
    fn with_parts(seen: *Seen, line: text.Line) []const text.Glyph {
        const glyphs = seen.texts.line[0..line.count];
        var cursor = line.start;
        var offset = line.offset;
        var number: u16 = unstyled;
        for (glyphs) |*glyph| {
            glyph.* = cursor.next().?.*;
            // One without bytes is a mark of the letter before it.
            if (glyph.size > 0) number = seen.parts.at(offset);
            offset += glyph.size;
            glyph.size = number;
        }
        if (line.has_hyphen) glyphs[glyphs.len - 1] = glyphs[glyphs.len - 1].shown_hyphen();
        text.reorder(text.Glyph, glyphs);
        return glyphs;
    }
};
