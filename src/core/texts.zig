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
        /// Its letters are clicked apart from the rest of the text, and the pointer shows it.
        on_click: ?Handler = null,

        fn is_shaped_apart(part: *const Part) bool {
            return part.family != null or part.scale != 1;
        }
    };

    pub const Marks = struct {
        /// A text that does not wrap moves inside its box to show it.
        caret: ?Caret = null,
        selection: ?Selection = null,
        /// What an input method is still composing.
        underline: ?Selection = null,
    };

    /// Places are in bytes from the start of the text.
    pub const Caret = struct { offset: u32, color: scene.Color };
    pub const Selection = struct { start: u32, end: u32, color: scene.Color };

    pub const Style = struct {
        /// One of the families that the app gave when it started.
        family: u8 = 0,
        /// Of the letters, in the same units as everything else.
        size: f32 = 14,
        /// From one line to the next, in times the size.
        line_height: f32 = 1.4,
        color: scene.Color = .{ .red = 0, .green = 0, .blue = 0 },
        alignment: Alignment = .start,
        /// Goes on in the next line when it does not fit. If not, only a line break starts one.
        wraps: bool = true,
        /// A line that does not fit ends in "…". Only for a text that does not wrap and has no
        /// caret. It may then be as narrow as the "…".
        has_ellipsis: bool = false,
    };
};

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
    /// Of the parts with other glyphs. Zero without any.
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
    chain: text.Chain,
    widths: text.Widths,
    measures: text.Measures,
    parts: PartChain = .{},
    /// Some line may have another height.
    has_scales: bool = false,
    /// Of its largest letters.
    scale_max: f32 = 1,
    ellipsis: ?text.Glyph = null,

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
    free_first: u32,
    free_count: u32,

    fn init(allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!PartStore {
        assert(count < unstyled);
        const parts = try allocator.alloc(Text.Part, count);
        errdefer allocator.free(parts);
        const next = try allocator.alloc(u32, count);
        for (next, 1..) |*link, index| link.* = if (index == count) none else @intCast(index);
        return .{
            .parts = parts,
            .next = next,
            .free_first = if (count == 0) none else 0,
            .free_count = count,
        };
    }

    fn deinit(store: *PartStore, allocator: std.mem.Allocator) void {
        allocator.free(store.parts);
        allocator.free(store.next);
        store.* = undefined;
    }

    fn add(store: *PartStore, parts: []const Text.Part) PartChain {
        assert(parts.len <= store.free_count);
        var chain: PartChain = .{ .count = @intCast(parts.len) };
        var link: *u32 = &chain.first;
        for (parts) |part| {
            const index = store.free_first;
            store.free_first = store.next[index];
            store.parts[index] = part;
            link.* = index;
            link = &store.next[index];
            link.* = none;
        }
        store.free_count -= chain.count;
        return chain;
    }

    fn release(store: *PartStore, chain: PartChain) void {
        var index = chain.first;
        for (0..chain.count) |_| {
            const next = store.next[index];
            store.next[index] = store.free_first;
            store.free_first = index;
            index = next;
        }
        assert(index == none);
        store.free_count += chain.count;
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
    /// One line, while its glyphs are put in order.
    line: *[text.line_glyphs_max]text.Glyph,
    /// And its letters, while their places are looked at.
    letters: *text.LettersStorage,

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Texts {
        // Otherwise the last block would have room that nobody counts.
        assert(limits.glyphs % text.glyphs_per_block == 0);
        const entries = try allocator.alloc(Entry, limits.texts);
        errdefer allocator.free(entries);
        const slots: Slots = try .init(allocator, limits.texts);
        errdefer allocator.free(slots.free);
        var glyphs: text.GlyphStore = try .init(allocator, limits.glyphs);
        errdefer glyphs.deinit(allocator);
        var parts: PartStore = try .init(allocator, limits.text_parts);
        errdefer parts.deinit(allocator);
        const line = try allocator.create([text.line_glyphs_max]text.Glyph);
        errdefer allocator.destroy(line);
        return .{
            .entries = entries,
            .slots = slots,
            .parts = parts,
            .glyphs = glyphs,
            .line = line,
            .letters = try allocator.create(text.LettersStorage),
        };
    }

    pub fn deinit(texts: *Texts, allocator: std.mem.Allocator) void {
        allocator.free(texts.entries);
        allocator.free(texts.slots.free);
        texts.parts.deinit(allocator);
        texts.glyphs.deinit(allocator);
        allocator.destroy(texts.line);
        allocator.destroy(texts.letters);
        texts.* = undefined;
    }

    pub fn is_same(texts: *const Texts, slot: u32, fingerprint: Fingerprint) bool {
        return std.meta.eql(texts.entries[slot].fingerprint, fingerprint);
    }

    pub fn blocks_of(texts: *const Texts, slot: u32) u32 {
        return text.blocks_for(texts.entries[slot].chain.count);
    }

    pub fn parts_of(texts: *const Texts, slot: u32) u32 {
        return texts.entries[slot].parts.count;
    }

    pub fn parts_used(texts: *const Texts) u32 {
        return @as(u32, @intCast(texts.parts.parts.len)) - texts.parts.free_count;
    }

    pub fn walk_parts(texts: *const Texts, slot: u32) PartWalk {
        return texts.parts.walk(texts.entries[slot].parts);
    }

    pub fn blocks_used(texts: *const Texts) u32 {
        return @as(u32, @intCast(texts.glyphs.blocks.len)) - texts.glyphs.free_count;
    }

    pub const New = struct {
        written: Text,
        glyphs: []const text.Glyph,
        measures: text.Measures,
        /// Only for a text that asks for it.
        ellipsis: ?text.Glyph,
    };

    /// Whoever calls has counted before that there is room.
    pub fn add(texts: *Texts, new: New) u32 {
        const slot = texts.slots.acquire();
        const chain = texts.glyphs.add(new.glyphs);
        const written = new.written;
        texts.entries[slot] = .{
            .fingerprint = .of(written),
            .style = written.style,
            .marks = marks_of(written),
            .chain = chain,
            .widths = text.widths(texts.glyphs.cursor(chain)),
            .measures = new.measures,
            .ellipsis = new.ellipsis,
        };
        texts.write_parts(slot, written.parts);
        return slot;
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
    }

    /// Before `restyle`, once for every text that stays, so that they do not need room twice.
    pub fn release_parts(texts: *Texts, slot: u32) void {
        const entry = &texts.entries[slot];
        texts.parts.release(entry.parts);
        entry.parts = .{};
    }

    pub fn release(texts: *Texts, slot: u32) void {
        texts.release_parts(slot);
        texts.glyphs.release(texts.entries[slot].chain);
        texts.slots.release(slot);
    }

    /// True when it takes another room than before. `ellipsis` as in `New`.
    pub fn restyle(texts: *Texts, slot: u32, written: Text, ellipsis: ?text.Glyph) bool {
        const entry = &texts.entries[slot];
        const before = entry.style;
        const was_cut = entry.is_cut();
        const style = written.style;
        entry.style = style;
        entry.marks = marks_of(written);
        assert(before.family == style.family);
        entry.ellipsis = ellipsis;
        texts.write_parts(slot, written.parts);
        if (was_cut != entry.is_cut()) return true;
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
        const limit = entry.limit(width);
        if (entry.has_scales) {
            const box: scene.Rect = .{ .x = 0, .y = 0, .width = width, .height = 0 };
            return texts.height_of(slot, box);
        }
        // Almost every text of an app has all the room that it wants.
        const count = if (entry.widths.have_room(limit))
            entry.widths.lines
        else
            text.count(texts.glyphs.cursor(entry.chain), limit);
        return @as(f32, @floatFromInt(count)) * entry.line_height();
    }

    /// Goes over the glyphs that may be seen, from the first line to the last one.
    pub fn glyphs_in(texts: *const Texts, slot: u32, box: scene.Rect, clip: scene.Clip) Seen {
        const entry = &texts.entries[slot];
        return .{
            .texts = texts,
            .entry = entry,
            .clip = clip,
            .rows = texts.rows_of(slot, box),
            .parts = texts.parts.walk(entry.parts),
        };
    }

    pub const Range = struct { start: u32, end: u32 };

    /// The row that a letter is in, in bytes, with the break or the spaces that end it.
    pub fn row_at(texts: *const Texts, slot: u32, box: scene.Rect, offset: u32) Range {
        const size = texts.entries[slot].fingerprint.size;
        var found: Range = .{ .start = 0, .end = 0 };
        var rows = texts.rows_of(slot, box);
        while (rows.next()) |row| {
            found = .{ .start = row.line.offset, .end = rows.lines.offset };
            if (offset < found.end) return found;
            // Below a break at the very end is a row with nothing yet.
            if (found.end == size and text.ends_with_break(row.line)) {
                return .{ .start = size, .end = size };
            }
        }
        return found;
    }

    fn rows_of(texts: *const Texts, slot: u32, box: scene.Rect) Rows {
        const entry = &texts.entries[slot];
        return .{
            .entry = entry,
            .box = box,
            .lines = .init(texts.glyphs.cursor(entry.chain), entry.limit(box.width)),
            .parts = texts.parts.walk(entry.parts),
            .top = box.y,
        };
    }

    /// From the top of its box to the end of its last row.
    pub fn height_of(texts: *const Texts, slot: u32, box: scene.Rect) f32 {
        var rows = texts.rows_of(slot, box);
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
        while (rows.next()) |row| : (index += 1) {
            if (y < row.top + row.height) break;
        }
        const wanted = index + count;
        if (wanted < 0) return box.y - usual / 2;
        rows = texts.rows_of(slot, box);
        index = 0;
        while (rows.next()) |row| : (index += 1) {
            if (index == wanted) return row.top + row.height / 2;
        }
        return rows.top + usual / 2;
    }

    /// Where the caret goes, or null when there is none.
    pub fn caret_in(texts: *Texts, slot: u32, box: scene.Rect) ?scene.Rect {
        const caret = texts.entries[slot].marks.caret orelse return null;
        return texts.caret_at(slot, box, caret.offset);
    }

    /// Where a caret at this byte would go.
    pub fn caret_at(texts: *Texts, slot: u32, box: scene.Rect, offset: u32) scene.Rect {
        const entry = &texts.entries[slot];
        const size = entry.style.size;
        // The last line that starts at the caret or before it, and what there is after it.
        var last: ?Row = null;
        var bottom = box.y;
        var end: u32 = 0;
        var rows = texts.rows_of(slot, box);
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
            const letters = text.letters_of(row.line, texts.letters);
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
        var left: f32 = 0;
        var right: f32 = from + caret.width;
        var rows = texts.rows_of(slot, box);
        while (rows.next()) |row| {
            left = @min(left, row.left - box.x);
            right = @max(right, row.left - box.x + row.line.width * entry.style.size);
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

    /// Of the parts of the text, once `Pieces.turn_to` says which one. The spaces at the end of a
    /// line have no line under them and no fill, as they are not seen.
    pub fn part_pieces_in(texts: *Texts, slot: u32, box: scene.Rect) Pieces {
        var pieces = texts.pieces_in(slot, box, .{ .start = 0, .end = 0, .color = .transparent });
        pieces.has_last_spaces = false;
        return pieces;
    }

    /// The byte that is closest to a point, between two letters.
    pub fn offset_at(texts: *Texts, slot: u32, box: scene.Rect, x: f32, y: f32) u32 {
        const entry = &texts.entries[slot];
        var rows = texts.rows_of(slot, box);
        var found: u32 = 0;
        while (rows.next()) |row| {
            const letters = text.letters_of(row.line, texts.letters);
            found = row.line.offset;
            const has_break = text.ends_with_break(row.line);
            if (letters.len > 0) {
                found = text.offset_at(letters, (x - row.left) / entry.style.size);
                // The offset where the next line starts is shown there, so on this one the
                // cursor stays before what ends it: a line break, or a space where it wraps.
                const is_next = has_break or rows.lines.offset < entry.fingerprint.size;
                const is_past = found == rows.lines.offset and is_next;
                if (is_past and y < rows.top) found = before_end(letters, found);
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
};

/// Goes over the lines from the first one to the last one.
const Rows = struct {
    entry: *const Entry,
    box: scene.Rect,
    lines: text.Lines,
    parts: PartWalk,
    /// Of the next line.
    top: f32,

    fn next(rows: *Rows) ?Row {
        const entry = rows.entry;
        const line = rows.lines.next() orelse return null;
        const scale = if (entry.has_scales)
            rows.parts.scale_in(line.offset, rows.lines.offset)
        else
            1;
        const top = rows.top;
        const height = entry.line_height() * scale;
        rows.top += height;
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
        // What comes back from the layout may have another rounding.
        if (!entry.is_cut() or line.width * size <= width + 0.01) {
            row.left = rows.box.x + entry.left_of(width, line.width, is_right_to_left);
            return row;
        }
        const advance = entry.ellipsis.?.advance;
        row.line = text.shortened(line, @max(0, width / size - advance));
        const whole = row.line.width + advance;
        const left = rows.box.x + entry.left_of(width, whole, is_right_to_left);
        row.left = if (is_right_to_left) left + advance * size else left;
        row.ellipsis = if (is_right_to_left) left else left + row.line.width * size;
        return row;
    }
};

pub const Pieces = struct {
    texts: *Texts,
    rows: Rows,
    range: Text.Selection,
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
                pieces.row = pieces.rows.next() orelse return null;
                pieces.row_letters = &.{};
                // Its letters are only worked out if some are in the range.
                if (pieces.rows.lines.offset <= range.start) continue;
                const line = &pieces.row.line;
                if (!pieces.has_last_spaces) line.count_whole = line.count;
                pieces.row_letters = text.letters_of(line.*, pieces.texts.letters);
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

    /// The line under the letters of the last piece, halfway to the lowest that they reach.
    pub fn under(pieces: *const Pieces, piece: scene.Rect, scale: f32) scene.Rect {
        const entry = pieces.rows.entry;
        const depth = entry.measures.descent / 2 * entry.style.size * scale;
        return pieces.line_at(piece, pieces.row.baseline + depth, scale);
    }

    /// The line through them, at half of the height of the small ones.
    pub fn through(pieces: *const Pieces, piece: scene.Rect, scale: f32) scene.Rect {
        const height = pieces.rows.entry.style.size * scale * 0.25;
        return pieces.line_at(piece, pieces.row.baseline - height, scale);
    }

    fn line_at(pieces: *const Pieces, piece: scene.Rect, y: f32, scale: f32) scene.Rect {
        const size = pieces.rows.entry.style.size * scale;
        return .{
            .x = piece.x,
            .y = @round(y),
            .width = piece.width,
            .height = @max(1, @round(size / 16)),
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
    clip: scene.Clip,
    rows: Rows,
    /// Of the letters that come next.
    parts: PartWalk,
    glyphs: []const text.Glyph = &.{},
    x: f32 = 0,
    row: Row = .{ .line = undefined, .left = 0, .top = 0, .height = 0, .baseline = 0 },

    pub fn next(seen: *Seen) ?scene.NamedGlyph {
        const style = &seen.entry.style;
        while (seen.glyphs.len == 0) {
            if (seen.row.ellipsis) |x| {
                seen.row.ellipsis = null;
                return seen.place(&seen.entry.ellipsis.?, x, style.size, style.color);
            }
            if (!seen.next_line()) return null;
        }
        const glyph = &seen.glyphs[0];
        seen.glyphs = seen.glyphs[1..];
        defer seen.x += glyph.advance * style.size;
        const number = if (seen.entry.parts.count == 0) unstyled else glyph.size;
        if (number == unstyled) return seen.place(glyph, seen.x, style.size, style.color);
        const part = &seen.texts.parts.parts[number];
        const color = part.color orelse style.color;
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
        if (seen.rows.top - reach >= seen.clip.bottom) return false;
        const row = seen.rows.next() orelse return false;
        seen.row = row;
        if (seen.rows.top + reach <= seen.clip.top) {
            seen.row.ellipsis = null;
            return true;
        }
        seen.x = row.left;
        seen.glyphs = if (entry.parts.count == 0)
            text.visual(row.line, seen.texts.line)
        else
            seen.with_parts(row.line);
        return true;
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
        text.reorder(text.Glyph, glyphs);
        return glyphs;
    }
};
