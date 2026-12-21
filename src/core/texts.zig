//! The texts of the tree: their glyphs, kept from one frame to the next, and how much room they
//! take. What turns bytes into glyphs comes from outside, so this layer knows no fonts.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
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
    };
};

/// Turns bytes into glyphs. Any bytes: they may come from outside and not even be text.
pub const TextMaker = struct {
    context: *anyopaque,
    /// How many glyphs it wrote in `storage`. The same bytes always give the same ones.
    compose: *const fn (
        context: *anyopaque,
        bytes: []const u8,
        family: u8,
        storage: []text.Glyph,
    ) error{GlyphsFull}!u32,
    measures: *const fn (context: *anyopaque, family: u8) text.Measures,
};

/// What tells two texts apart without keeping their bytes. Two different ones look the same once in
/// 2^64, and then the window shows the old one.
pub const Fingerprint = struct {
    hash: u64,
    size: u32,
    family: u8,

    pub fn hash_of(bytes: []const u8) u64 {
        return std.hash.Wyhash.hash(0, bytes);
    }

    pub fn of(written: Text) Fingerprint {
        return .{
            .hash = hash_of(written.bytes),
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

pub const Texts = struct {
    entries: []Entry,
    slots: Slots,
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
        const line = try allocator.create([text.line_glyphs_max]text.Glyph);
        errdefer allocator.destroy(line);
        return .{
            .entries = entries,
            .slots = slots,
            .glyphs = glyphs,
            .line = line,
            .letters = try allocator.create(text.LettersStorage),
        };
    }

    pub fn deinit(texts: *Texts, allocator: std.mem.Allocator) void {
        allocator.free(texts.entries);
        allocator.free(texts.slots.free);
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

    pub fn blocks_used(texts: *const Texts) u32 {
        return @as(u32, @intCast(texts.glyphs.blocks.len)) - texts.glyphs.free_count;
    }

    pub const New = struct {
        written: Text,
        glyphs: []const text.Glyph,
        measures: text.Measures,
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
        };
        return slot;
    }

    pub fn release(texts: *Texts, slot: u32) void {
        texts.glyphs.release(texts.entries[slot].chain);
        texts.slots.release(slot);
    }

    /// True when it takes another room than before.
    pub fn restyle(texts: *Texts, slot: u32, written: Text) bool {
        const entry = &texts.entries[slot];
        const before = entry.style;
        const style = written.style;
        entry.style = style;
        entry.marks = marks_of(written);
        assert(before.family == style.family);
        if (before.size != style.size or before.line_height != style.line_height) return true;
        return before.wraps != style.wraps;
    }

    pub fn widths(texts: *const Texts, slot: u32) layout.Range {
        const entry = &texts.entries[slot];
        const size = entry.style.size;
        const widest = entry.widths.max * size;
        const narrowest = if (entry.style.wraps) entry.widths.min * size else widest;
        return .{ .min = narrowest, .max = widest };
    }

    pub fn height(texts: *const Texts, slot: u32, width: f32) f32 {
        const entry = &texts.entries[slot];
        const limit = entry.limit(width);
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
        };
    }

    fn rows_of(texts: *const Texts, slot: u32, box: scene.Rect) Rows {
        const entry = &texts.entries[slot];
        return .{
            .entry = entry,
            .box = box,
            .lines = .init(texts.glyphs.cursor(entry.chain), entry.limit(box.width)),
            .top = box.y,
        };
    }

    /// From the top of its box to the end of its last row.
    pub fn height_of(texts: *const Texts, slot: u32, box: scene.Rect) f32 {
        var rows = texts.rows_of(slot, box);
        while (rows.next()) |_| {}
        return rows.top - box.y;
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
        var x = box.x + entry.left_of(box.width, 0, false);
        var top = box.y;
        var rows = texts.rows_of(slot, box);
        while (rows.next()) |row| {
            if (row.line.offset > offset) break;
            const letters = text.letters_of(row.line, texts.letters);
            x = row.left + text.x_of(letters, offset) * size;
            top = row.top;
            const is_after = offset == rows.lines.offset and text.ends_with_break(row.line);
            if (!is_after) continue;
            x = box.x + entry.left_of(box.width, 0, false);
            top = rows.top;
        }
        const letters_height = (entry.measures.ascent + entry.measures.descent) * size;
        return .{
            // On a whole pixel it is sharp. Letters have some room before them, and none after.
            .x = @round(x),
            .y = top + (entry.line_height() - letters_height) / 2,
            .width = caret_width,
            .height = letters_height,
        };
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

    /// The line under a piece, halfway between the letters and the lowest that they reach.
    pub fn under(texts: *const Texts, slot: u32, piece: scene.Rect) scene.Rect {
        const entry = &texts.entries[slot];
        const size = entry.style.size;
        const measures = entry.measures;
        const letters_height = (measures.ascent + measures.descent) * size;
        const top = piece.y + (entry.line_height() - letters_height) / 2;
        return .{
            .x = piece.x,
            .y = @round(top + letters_height - measures.descent / 2 * size),
            .width = piece.width,
            .height = 1,
        };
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
const Row = struct { line: text.Line, left: f32, top: f32 };

/// Goes over the lines from the first one to the last one.
const Rows = struct {
    entry: *const Entry,
    box: scene.Rect,
    lines: text.Lines,
    /// Of the next line.
    top: f32,

    fn next(rows: *Rows) ?Row {
        const line = rows.lines.next() orelse return null;
        const top = rows.top;
        rows.top += rows.entry.line_height();
        const left = rows.entry.left_of(rows.box.width, line.width, line.is_right_to_left);
        return .{ .line = line, .left = rows.box.x + left, .top = top };
    }
};

pub const Pieces = struct {
    texts: *Texts,
    rows: Rows,
    range: Text.Selection,
    row: Row = undefined,
    letters: []const text.Letters = &.{},

    pub fn next(pieces: *Pieces) ?scene.Rect {
        const entry = pieces.rows.entry;
        const range = pieces.range;
        if (range.start >= range.end) return null;
        while (true) {
            if (pieces.letters.len == 0) {
                pieces.row = pieces.rows.next() orelse return null;
                if (pieces.row.line.offset >= range.end) return null;
                pieces.letters = text.letters_of(pieces.row.line, pieces.texts.letters);
                if (pieces.letters.len == 0) continue;
            }
            const piece = pieces.take_piece(range) orelse continue;
            return .{
                .x = pieces.row.left + piece[0] * entry.style.size,
                .y = pieces.row.top,
                .width = (piece[1] - piece[0]) * entry.style.size,
                .height = entry.line_height(),
            };
        }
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
    glyphs: []const text.Glyph = &.{},
    x: f32 = 0,
    baseline: f32 = 0,

    pub fn next(seen: *Seen) ?scene.NamedGlyph {
        while (seen.glyphs.len == 0) if (!seen.next_line()) return null;
        const glyph = seen.glyphs[0];
        seen.glyphs = seen.glyphs[1..];
        const size = seen.entry.style.size;
        const per_part = size / text.parts_per_em;
        defer seen.x += glyph.advance * size;
        return .{
            .x = seen.x + @as(f32, @floatFromInt(glyph.x)) * per_part,
            .y = seen.baseline - @as(f32, @floatFromInt(glyph.y)) * per_part,
            .size = size,
            .name = @bitCast(glyph.name),
            .color = seen.entry.style.color,
        };
    }

    /// False after the last one.
    fn next_line(seen: *Seen) bool {
        const entry = seen.entry;
        // Letters may leave a line that is low for them. Lines go downwards, so after one that is
        // below, nothing can be seen either.
        if (seen.rows.top - entry.style.size >= seen.clip.bottom) return false;
        const row = seen.rows.next() orelse return false;
        if (seen.rows.top + entry.style.size <= seen.clip.top) return true;
        const size = entry.style.size;
        const measures = entry.measures;
        const letters = (measures.ascent + measures.descent) * size;
        // The room that is left over goes half above and half below.
        seen.baseline = row.top + (entry.line_height() - letters) / 2 + measures.ascent * size;
        seen.x = row.left;
        seen.glyphs = text.visual(row.line, seen.texts.line);
        return true;
    }
};
