//! A long text is kept in sections, each one with its own glyphs (ADR 0067). A letter changes one
//! of them, and the others keep their glyphs, how wide they are and how tall they are.
//!
//! A section ends where a paragraph does, as nothing in the glyphs of a paragraph depends on the
//! ones around it. Where exactly is of no importance to anybody else, and depends on how the text
//! was before.

const std = @import("std");
const layout = @import("layout");
const stdx = @import("stdx");
const text = @import("text");
const assert = stdx.assert;
const none = layout.none;

/// In glyphs. A paragraph is one section, however long it is, and nobody goes through more of one
/// than this to find a line of it.
pub const stop_distance_default = 1_024;

/// Every section of a text has as many bytes as this, unless it is the only one. The last block of
/// glyphs of each one has some room that nobody uses, so with fewer bytes they would take more.
pub const size_min_default = 256;

pub const Section = struct {
    /// Of its bytes, and of what else decides its glyphs.
    key: u64,
    /// In bytes.
    size: u32,
    chain: text.Chain,
    widths: text.Widths,
    /// How its last line is read.
    is_right_to_left: bool,
    before: u32 = none,
    after: u32 = none,
    /// The first part of the text that ends after the section starts.
    part: u32 = none,
    measured: Measured = .{},
    /// Of its lines, if it is long. They are right when `measured` is.
    stop_first: u32 = none,
};

/// A line of a long section, from which its lines may be read. There is one for each so many
/// glyphs: the last line that starts there or before.
pub const Stop = struct {
    /// Where it is in the glyphs.
    block: u32,
    index: u32,
    left: u32,
    /// What the section has before it: bytes, lines, and times the height of a usual line.
    offset: u32,
    lines: u32,
    height: f32,
    after: u32,
};

/// How tall a section was when somebody asked the last time.
pub const Measured = struct {
    /// How wide its lines could be, in em.
    limit: f32 = std.math.nan(f32),
    lines: u32 = 0,
    /// In times the height of a usual line.
    height: f32 = 0,
};

/// The sections of one text, from the first one to the last one.
pub const Sections = struct {
    first: u32 = none,
    last: u32 = none,
    /// Of glyphs, in all of them.
    blocks: u32 = 0,
};

/// One that is not kept yet.
pub const New = struct { key: u64, size: u32, glyphs_first: u32, glyphs_count: u32 };

/// The sections of a text that are the same in what is written now.
pub const Kept = struct {
    /// How many at its start and at its end.
    start: u32 = 0,
    end: u32 = 0,
    /// The bytes between them, which need new glyphs.
    from: u32 = 0,
    to: u32,
    /// Of glyphs, in the sections that go.
    blocks_released: u32 = 0,
};

pub const SectionStore = struct {
    items: []Section,
    free: stdx.FreeList(Section, "after") = .{},
    stops: []Stop = &.{},
    stops_free: stdx.FreeList(Stop, "after") = .{},
    stop_distance: u32 = stop_distance_default,

    /// Each section has some glyph, so as many as there are blocks are always enough.
    pub fn init(allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!SectionStore {
        assert(count > 0 and count < none);
        var store: SectionStore = .{ .items = try stdx.reserve(allocator, Section, count) };
        errdefer stdx.release(allocator, store.items);
        try store.stop_each(allocator, stop_distance_default);
        return store;
    }

    /// Before there is any section. As many glyphs as there may be never need more stops.
    pub fn stop_each(
        store: *SectionStore,
        allocator: std.mem.Allocator,
        distance: u32,
    ) std.mem.Allocator.Error!void {
        assert(distance > 0);
        assert(store.free.used == 0);
        const glyphs = store.items.len * text.glyphs_per_block;
        const stops = try stdx.reserve(allocator, Stop, glyphs / distance);
        stdx.release(allocator, store.stops);
        store.stops = stops;
        store.stops_free = .{};
        store.stop_distance = distance;
    }

    pub fn deinit(store: *SectionStore, allocator: std.mem.Allocator) void {
        stdx.release(allocator, store.stops);
        stdx.release(allocator, store.items);
        store.* = undefined;
    }

    /// After the section `before`, or in front of all of them if it is `none`.
    pub fn insert(store: *SectionStore, of: *Sections, before: u32, section: Section) u32 {
        const index = store.free.take(store.items);
        const after = if (before == none) of.first else store.items[before].after;
        store.items[index] = section;
        store.items[index].before = before;
        store.items[index].after = after;
        const count = (section.chain.count - 1) / store.stop_distance;
        store.items[index].stop_first = store.take_stops(count);
        if (before == none) of.first = index else store.items[before].after = index;
        if (after == none) of.last = index else store.items[after].before = index;
        of.blocks += text.blocks_for(section.chain.count);
        return index;
    }

    pub fn remove(store: *SectionStore, of: *Sections, index: u32) void {
        const section = store.items[index];
        if (section.before == none) {
            of.first = section.after;
        } else store.items[section.before].after = section.after;
        if (section.after == none) {
            of.last = section.before;
        } else store.items[section.after].before = section.before;
        of.blocks -= text.blocks_for(section.chain.count);
        store.free.give_back(store.items, index);
        var stop = section.stop_first;
        while (stop != none) {
            const next = store.stops[stop].after;
            store.stops_free.give_back(store.stops, stop);
            stop = next;
        }
    }

    /// The first of them, linked. What they say comes when the section is measured.
    fn take_stops(store: *SectionStore, count: u32) u32 {
        var first: u32 = none;
        for (0..count) |_| {
            const stop = store.stops_free.take(store.stops);
            store.stops[stop].after = first;
            first = stop;
        }
        return first;
    }

    /// Compares from both ends. What somebody writes is in one place, so what is left between them
    /// is small.
    pub fn kept_in(
        store: *const SectionStore,
        of: Sections,
        written: text.Written,
        size_min: u32,
    ) Kept {
        const count: u32 = @intCast(written.bytes.len);
        var kept: Kept = .{ .to = count, .blocks_released = of.blocks };
        var first = of.first;
        // One that is small because it was the only one would not be the only one any more.
        if (first != none and store.items[first].size < size_min) return kept;
        while (first != none) : (first = store.items[first].after) {
            const section = &store.items[first];
            if (section.size > count - kept.from) break;
            const end = kept.from + section.size;
            if (!is_boundary(written.bytes, end)) break;
            if (key_of(written, kept.from, end) != section.key) break;
            kept.from = end;
            kept.start += 1;
            kept.blocks_released -= text.blocks_for(section.chain.count);
        }
        if (first == none and kept.from == count) return kept;
        var last = of.last;
        while (first != none) : (last = store.items[last].before) {
            const section = &store.items[last];
            if (section.size > kept.to - kept.from) break;
            const start = kept.to - section.size;
            if (!is_boundary(written.bytes, start)) break;
            if (key_of(written, start, kept.to) != section.key) break;
            kept.to = start;
            kept.end += 1;
            kept.blocks_released -= text.blocks_for(section.chain.count);
            if (last == first) break;
        }
        const between = kept.to - kept.from;
        if (between == 0 or between >= size_min) return kept;
        // Too few for a section, so they go with the one after them, or with the one before.
        if (kept.end > 0) {
            const next = store.nth_from_end(of, kept.end);
            kept.to += next.size;
            kept.end -= 1;
            kept.blocks_released += text.blocks_for(next.chain.count);
        } else if (kept.start > 0) {
            const previous = store.nth(of, kept.start);
            kept.from -= previous.size;
            kept.start -= 1;
            kept.blocks_released += text.blocks_for(previous.chain.count);
        }
        return kept;
    }

    /// The first one is 1.
    fn nth(store: *const SectionStore, of: Sections, number: u32) *const Section {
        var index = of.first;
        for (1..number) |_| index = store.items[index].after;
        return &store.items[index];
    }

    fn nth_from_end(store: *const SectionStore, of: Sections, number: u32) *const Section {
        var index = of.last;
        for (1..number) |_| index = store.items[index].before;
        return &store.items[index];
    }
};

/// Where the section that starts at `start` ends, when what is new ends at `limit`.
pub fn end_of(bytes: []const u8, start: u32, limit: u32, size_min: u32) u32 {
    assert(start < limit);
    if (limit - start < 2 * size_min) return limit;
    for (start + size_min..limit - size_min + 1) |at| {
        if (is_boundary(bytes, @intCast(at))) return @intCast(at);
    }
    return limit;
}

fn is_boundary(bytes: []const u8, at: u32) bool {
    return at == 0 or at == bytes.len or ends_paragraph(bytes, at);
}

/// Whether what is before `at` ends a paragraph, and always a line too. The separators U+001C to
/// U+001E also end a paragraph, but not its line. All of these are found byte by byte, because in
/// UTF-8 no character is inside another.
pub fn ends_paragraph(bytes: []const u8, at: u32) bool {
    return switch (bytes[at - 1]) {
        '\n' => true,
        // Together with the one after it they are one.
        '\r' => at == bytes.len or bytes[at] != '\n',
        0x85 => at >= 2 and bytes[at - 2] == 0xc2,
        0xa9 => at >= 3 and bytes[at - 2] == 0x80 and bytes[at - 3] == 0xe2,
        else => false,
    };
}

/// What tells apart the glyphs of two sections, wherever they are in their texts.
pub fn key_of(written: text.Written, start: u32, end: u32) u64 {
    var key = std.hash.Wyhash.hash(written.family, written.bytes[start..end]);
    for (spans_in(written.spans, start, end)) |span| {
        const said = [_]u32{
            @max(span.start, start) - start,
            @min(span.end, end) - start,
            span.family,
            @bitCast(span.scale),
        };
        key = std.hash.Wyhash.hash(key, std.mem.asBytes(&said));
    }
    if (written.spacing != 0) {
        key = std.hash.Wyhash.hash(key, std.mem.asBytes(&written.spacing));
    }
    return key;
}

/// The ones that have some byte there. They go in order.
pub fn spans_in(spans: []const text.Span, start: u32, end: u32) []const text.Span {
    const first = std.sort.partitionPoint(text.Span, spans, start, ends_before);
    const after = std.sort.partitionPoint(text.Span, spans, end, starts_before);
    return if (first < after) spans[first..after] else &.{};
}

fn ends_before(start: u32, span: text.Span) bool {
    return span.end <= start;
}

fn starts_before(end: u32, span: text.Span) bool {
    return span.start < end;
}

test "sections: a paragraph ends where Unicode says" {
    const cases = [_]struct { []const u8, u32, bool }{
        .{ "a\nb", 2, true },
        .{ "a\nb", 1, false },
        .{ "a\r\nb", 2, false },
        .{ "a\r\nb", 3, true },
        .{ "a\rb", 2, true },
        .{ "\u{2029}b", 3, true },
        .{ "\u{2028}b", 3, false },
        .{ "\u{85}b", 2, true },
        .{ "\u{c5}b", 2, false },
        .{ "\x85b", 1, false },
        .{ "\x1cb", 1, false },
    };
    for (cases) |case| try std.testing.expectEqual(case[2], is_boundary(case[0], case[1]));
}

test "sections: none is too small, and they are the whole text" {
    const bytes = "one\ntwo\n\n\nthree four\n\n\n\nfive\nsix seven eight\n\nten";
    for (1..40) |size_min| {
        var at: u32 = 0;
        while (at < bytes.len) {
            const end = end_of(bytes, at, bytes.len, @intCast(size_min));
            try std.testing.expect(end - at >= size_min or (at == 0 and end == bytes.len));
            try std.testing.expect(is_boundary(bytes, end));
            at = end;
        }
        try std.testing.expectEqual(bytes.len, at);
    }
}
