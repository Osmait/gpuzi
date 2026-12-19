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

    pub fn of(written: Text) Fingerprint {
        return .{
            .hash = std.hash.Wyhash.hash(0, written.bytes),
            .size = @intCast(written.bytes.len),
            .family = written.style.family,
        };
    }
};

const Entry = struct {
    fingerprint: Fingerprint,
    style: Text.Style,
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
};

pub const Texts = struct {
    entries: []Entry,
    slots: Slots,
    glyphs: text.GlyphStore,
    /// One line, while its glyphs are put in order.
    line: *[text.line_glyphs_max]text.Glyph,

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
        return .{ .entries = entries, .slots = slots, .glyphs = glyphs, .line = line };
    }

    pub fn deinit(texts: *Texts, allocator: std.mem.Allocator) void {
        allocator.free(texts.entries);
        allocator.free(texts.slots.free);
        texts.glyphs.deinit(allocator);
        allocator.destroy(texts.line);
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
        fingerprint: Fingerprint,
        style: Text.Style,
        glyphs: []const text.Glyph,
        measures: text.Measures,
    };

    /// Whoever calls has counted before that there is room.
    pub fn add(texts: *Texts, new: New) u32 {
        const slot = texts.slots.acquire();
        const chain = texts.glyphs.add(new.glyphs);
        texts.entries[slot] = .{
            .fingerprint = new.fingerprint,
            .style = new.style,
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
    pub fn restyle(texts: *Texts, slot: u32, style: Text.Style) bool {
        const entry = &texts.entries[slot];
        const before = entry.style;
        entry.style = style;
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
        const count = text.count(texts.glyphs.cursor(entry.chain), entry.limit(width));
        return @as(f32, @floatFromInt(count)) * entry.line_height();
    }

    /// Goes over the glyphs that may be seen, from the first line to the last one.
    pub fn glyphs_in(texts: *const Texts, slot: u32, box: scene.Rect, clip: scene.Clip) Seen {
        const entry = &texts.entries[slot];
        return .{
            .texts = texts,
            .entry = entry,
            .box = box,
            .clip = clip,
            .lines = .init(texts.glyphs.cursor(entry.chain), entry.limit(box.width)),
            .top = box.y,
        };
    }
};

pub const Seen = struct {
    texts: *const Texts,
    entry: *const Entry,
    box: scene.Rect,
    clip: scene.Clip,
    lines: text.Lines,
    /// Of the next line.
    top: f32,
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
        const height = entry.line_height();
        // Letters may leave a line that is low for them. Lines go downwards, so after one that is
        // below, nothing can be seen either.
        if (seen.top - entry.style.size >= seen.clip.bottom) return false;
        const line = seen.lines.next() orelse return false;
        const top = seen.top;
        seen.top += height;
        if (seen.top + entry.style.size <= seen.clip.top) return true;
        const size = entry.style.size;
        const measures = entry.measures;
        const letters = (measures.ascent + measures.descent) * size;
        // The room that is left over goes half above and half below.
        seen.baseline = top + (height - letters) / 2 + measures.ascent * size;
        const free = seen.box.width - line.width * size;
        const share: f32 = switch (entry.style.alignment) {
            .start => if (line.is_right_to_left) 1 else 0,
            .center => 0.5,
            .end => if (line.is_right_to_left) 0 else 1,
        };
        seen.x = seen.box.x + free * share;
        seen.glyphs = text.visual(line, seen.texts.line);
        return true;
    }
};
