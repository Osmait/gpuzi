//! What each shape of a window became when it was painted last, so that one that did not change is
//! not worked out again (ADR 0077). Most of that work was looking for letters in the atlas.
//!
//! A letter is used again only if its place in the atlas still has it. So nothing here has to hear
//! that a letter had to leave or that the graphics card was lost.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const LetterSizes = @import("letter_sizes.zig").LetterSizes;
const WholeImages = @import("whole_images.zig").WholeImages;
const assert = stdx.assert;

pub const Letter = struct { glyph: scene.Glyph, use: gpu.GlyphUse };

/// What a painter answers about a letter that it may have already.
pub const KnownLetter = enum {
    /// It has to be asked for with `glyph`.
    unknown,
    /// As a space, or out of its clip.
    nothing,
    /// It is written in its places.
    letter,

    /// Where a letter goes: it is shown now, and kept for the next frames.
    pub const Places = struct {
        shown: *scene.Primitive,
        kept: *scene.Primitive,
        use: *gpu.GlyphUse,

        pub inline fn write(
            to: Places,
            letter: scene.Glyph,
            clip: scene.Clip,
            use: gpu.GlyphUse,
        ) KnownLetter {
            const painted = scene.letter_in(letter, clip) orelse return .nothing;
            // Twice from here, and not one from the other: to read what was just written in
            // smaller pieces takes longer than all the rest.
            to.shown.* = painted;
            to.kept.* = painted;
            to.use.* = use;
            return .letter;
        }
    };
};

/// What a painter answers about a letter.
pub const Found = union(enum) {
    /// As a space. It will be the same the next time.
    nothing,
    /// There was no room for it in this frame.
    missing,
    letter: Letter,
    /// The same letter for another part of a pixel, until there is room for its own.
    borrowed: scene.Glyph,
    /// An emoji that goes in several pieces, or a letter that is painted as a drawing. It is what
    /// `large_glyph` paints.
    large,
};

const State = enum(u8) {
    /// Nobody knows what was there.
    unknown,
    /// Depends on more than itself, or did not arrive.
    always_again,
    nothing,
    box,
    letter,
};

/// The free places are together where shapes last came or went, and not at the end. So a letter
/// that is written in the middle of a window moves nothing of what follows it.
pub const KeptInk = struct {
    /// As the interface wanted them, in lists of their own because all of them are read each time.
    sources: []scene.Primitive,
    /// Only of a box and of a letter.
    painted: []scene.Primitive,
    /// Only of a letter.
    uses: []gpu.GlyphUse,
    states: []State,
    /// It outlives `forget`: what it says is good at any scale.
    whole_images: WholeImages,
    /// The same.
    letter_sizes: LetterSizes,
    /// Zero when nothing is known.
    count: u32 = 0,
    /// The first shape that is after the free places.
    gap: u32 = 0,
    scale: f32 = 0,
    /// Whose letters `uses` are. A window that opens again has others.
    glyphs_id: u64 = 0,
    /// Whether those letters have stripes.
    is_striped: bool = false,
    /// `start` saw that the first ones and the last ones did not change.
    head: u32 = 0,
    tail_first: u32 = 0,
    /// `start` saw that nothing changed at all.
    is_all_same: bool = false,
    /// Images and drawings of this frame that became more shapes than there was room for.
    left_out_count: u32 = 0,
    /// Nothing in this frame is a letter, an image or a drawing.
    has_only_boxes: bool = false,

    pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!KeptInk {
        const sources = try stdx.reserve(allocator, scene.Primitive, capacity);
        errdefer stdx.release(allocator, sources);
        const painted = try stdx.reserve(allocator, scene.Primitive, capacity);
        errdefer stdx.release(allocator, painted);
        const uses = try stdx.reserve(allocator, gpu.GlyphUse, capacity);
        errdefer stdx.release(allocator, uses);
        var whole_images: WholeImages = try .init(allocator, capacity);
        errdefer whole_images.deinit(allocator);
        var letter_sizes: LetterSizes = try .init(allocator, capacity);
        errdefer letter_sizes.deinit(allocator);
        return .{
            .sources = sources,
            .painted = painted,
            .uses = uses,
            .states = try stdx.reserve(allocator, State, capacity),
            .whole_images = whole_images,
            .letter_sizes = letter_sizes,
        };
    }

    pub fn deinit(kept: *KeptInk, allocator: std.mem.Allocator) void {
        kept.letter_sizes.deinit(allocator);
        kept.whole_images.deinit(allocator);
        stdx.release(allocator, kept.states);
        stdx.release(allocator, kept.uses);
        stdx.release(allocator, kept.painted);
        stdx.release(allocator, kept.sources);
        kept.* = undefined;
    }

    pub fn forget(kept: *KeptInk) void {
        kept.count = 0;
        kept.gap = 0;
    }

    /// Where a shape is in the lists.
    fn at(kept: *const KeptInk, index: usize) usize {
        return if (index < kept.gap) index else index + (kept.sources.len - kept.count);
    }

    /// Before `paint`, which has to follow for all of `source`, in one or more pieces, unless
    /// `is_all_same`. When shapes
    /// came or went in the middle, those after them keep what is known of them.
    pub fn start(
        kept: *KeptInk,
        glyphs: *const gpu.Glyphs,
        source: []const scene.Primitive,
        scale: f32,
    ) void {
        assert(source.len <= kept.sources.len);
        if (kept.scale != scale) kept.forget();
        kept.scale = scale;
        if (kept.glyphs_id != glyphs.id) kept.forget();
        kept.glyphs_id = glyphs.id;
        // Its letters are others when what is behind the window is seen, or not any more.
        if (kept.is_striped != glyphs.is_striped) kept.forget();
        kept.is_striped = glyphs.is_striped;
        const new: u32 = @intCast(source.len);
        const old = kept.count;
        const most = @min(old, new);
        var head: u32 = 0;
        while (head < most and is_same(&kept.sources[kept.at(head)], &source[head])) head += 1;
        var tail: u32 = 0;
        while (tail < most - head and
            is_same(&kept.sources[kept.at(old - 1 - tail)], &source[new - 1 - tail])) tail += 1;
        kept.head = head;
        kept.tail_first = new - tail;
        kept.left_out_count = 0;
        kept.is_all_same = new == old and head == new and new > 0;
        if (new == old) return;
        kept.move_gap(old - tail);
        kept.gap = new - tail;
        kept.count = new;
        @memset(kept.states[head..kept.gap], .unknown);
    }

    fn move_gap(kept: *KeptInk, gap: u32) void {
        const room = kept.sources.len - kept.count;
        const first = @min(gap, kept.gap);
        const count = @max(gap, kept.gap) - first;
        inline for (.{ kept.sources, kept.painted, kept.uses, kept.states }) |list| {
            const before = list[first..][0..count];
            const after = list[first + room ..][0..count];
            if (gap < kept.gap) @memmove(after, before) else @memmove(before, after);
        }
        kept.gap = gap;
    }

    /// `source` is a piece of what `start` got, and `first` is where it starts there. The painter
    /// has `glyphs`, and says what a letter is with `known_letter` first, and then with `glyph`.
    /// What it adds itself, with `image` and `drawing`, is asked for each time.
    pub fn paint(
        kept: *KeptInk,
        painter: anytype,
        source: []const scene.Primitive,
        first: u32,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        assert(first + source.len <= kept.count);
        assert(painter.glyphs.id == kept.glyphs_id);
        errdefer kept.forget();
        for (source, first..) |*primitive, number| {
            const index = kept.at(number);
            const state = kept.states[index];
            const is_known = switch (state) {
                .unknown, .always_again => false,
                .nothing, .box => kept.is_as_before(number, primitive),
                .letter => kept.is_as_before(number, primitive) and
                    painter.glyphs.use_again(kept.uses[index]),
            };
            if (!is_known) {
                try kept.paint_again(painter, primitive, number, target);
            } else if (state != .nothing) try add(target, &kept.painted[index]);
        }
    }

    fn is_as_before(kept: *const KeptInk, number: usize, primitive: *const scene.Primitive) bool {
        if (number < kept.head or number >= kept.tail_first) return true;
        return is_same(&kept.sources[kept.at(number)], primitive);
    }

    fn paint_again(
        kept: *KeptInk,
        painter: anytype,
        primitive: *const scene.Primitive,
        number: usize,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const index = kept.at(number);
        kept.sources[index] = primitive.*;
        kept.states[index] = .always_again;
        const before = target.count;
        if (primitive.kind == .named_glyph and before < target.primitives.len) {
            const clip = scene.clip_in_pixels(primitive.clip, kept.scale);
            const known = painter.known_letter(primitive, clip, .{
                .shown = &target.primitives[before],
                .kept = &kept.painted[index],
                .use = &kept.uses[index],
            });
            if (known != .unknown) {
                target.count += @intFromBool(known == .letter);
                kept.states[index] = if (known == .letter) .letter else .nothing;
                return;
            }
        }
        const state: State = switch (primitive.kind) {
            .named_image, .named_drawing => {
                return kept.paint_many(painter, primitive, number, target);
            },
            .named_glyph => switch (painter.glyph(primitive.*)) {
                .missing => return,
                .nothing => .nothing,
                .borrowed => |glyph| {
                    const clip = scene.clip_in_pixels(primitive.clip, kept.scale);
                    return target.add_glyph_in(glyph, clip);
                },
                .large => return kept.paint_many(painter, primitive, number, target),
                .letter => |letter| found: {
                    kept.uses[index] = letter.use;
                    const clip = scene.clip_in_pixels(primitive.clip, kept.scale);
                    try target.add_glyph_in(letter.glyph, clip);
                    // It may be out of its clip.
                    break :found if (target.count == before) .nothing else .letter;
                },
            },
            // All the others are ready to be drawn.
            else => box: {
                try target.add_scaled(&.{primitive.*}, kept.scale);
                break :box .box;
            },
        };
        if (state != .nothing) kept.painted[index] = target.primitives[before];
        kept.states[index] = state;
    }

    /// One that becomes as many shapes as this screen asks for. When they do not fit it is left
    /// out, and everything after it keeps its place: one shape for each (ADR 0086).
    fn paint_many(
        kept: *KeptInk,
        painter: anytype,
        primitive: *const scene.Primitive,
        number: usize,
        target: *scene.Scene,
    ) void {
        const room = target.primitives;
        const before = target.count;
        target.primitives = room[0..@max(before, room.len -| (kept.count - 1 - number))];
        defer target.primitives = room;
        const result = switch (primitive.kind) {
            .named_image => painter.image(primitive.*, target),
            .named_drawing => painter.drawing(primitive.*, target),
            else => painter.large_glyph(primitive.*, target),
        };
        result catch |failure| switch (failure) {
            error.SceneFull => {
                target.count = before;
                kept.left_out_count += 1;
            },
        };
    }
};

/// As it was painted before.
fn add(target: *scene.Scene, painted: *const scene.Primitive) error{SceneFull}!void {
    if (target.count == target.primitives.len) return error.SceneFull;
    target.primitives[target.count] = painted.*;
    target.count += 1;
}

/// Bit by bit, which is faster than field by field and never says that two are the same when they
/// are not.
fn is_same(one: *const scene.Primitive, other: *const scene.Primitive) bool {
    const Words = [@sizeOf(scene.Primitive) / 4]u32;
    const left: @Vector(@typeInfo(Words).array.len, u32) = @as(*const Words, @ptrCast(one)).*;
    const right: @Vector(@typeInfo(Words).array.len, u32) = @as(*const Words, @ptrCast(other)).*;
    return @reduce(.And, left == right);
}

/// Boxes and nothing else. It says which ones were not known.
const NoPainter = struct {
    glyphs: *gpu.Glyphs,

    pub fn glyph(_: *NoPainter, _: scene.Primitive) Found {
        return .missing;
    }

    pub fn known_letter(
        _: *NoPainter,
        _: *const scene.Primitive,
        _: scene.Clip,
        _: KnownLetter.Places,
    ) KnownLetter {
        return .unknown;
    }

    pub fn image(_: *NoPainter, _: scene.Primitive, _: *scene.Scene) error{SceneFull}!void {}
    pub fn drawing(_: *NoPainter, _: scene.Primitive, _: *scene.Scene) error{SceneFull}!void {}
    pub fn large_glyph(_: *NoPainter, _: scene.Primitive, _: *scene.Scene) error{SceneFull}!void {}
};

test "kept ink: exactly full, empty, and a shape that comes and goes in the middle" {
    const allocator = std.testing.allocator;
    var kept: KeptInk = try .init(allocator, 4);
    defer kept.deinit(allocator);
    var source: scene.Scene = try .init(allocator, 4);
    defer source.deinit(allocator);
    var target: scene.Scene = try .init(allocator, 4);
    defer target.deinit(allocator);
    for (0..4) |index| try source.add_rectangle(.{
        .bounds = .{ .x = @floatFromInt(index), .y = 0, .width = 1, .height = 1 },
        .color = .transparent,
    });
    const all = source.items();
    const without = [_]scene.Primitive{ all[0], all[2], all[3] };
    var glyphs: gpu.Glyphs = try .init(allocator, .smallest);
    defer glyphs.deinit(allocator);
    var painter: NoPainter = .{ .glyphs = &glyphs };
    for ([_][]const scene.Primitive{ all, &without, all, &.{}, all, &without, &without }) |shown| {
        target.clear();
        kept.start(&glyphs, shown, 1);
        try kept.paint(&painter, shown, 0, &target);
        try std.testing.expectEqualSlices(
            u8,
            std.mem.sliceAsBytes(shown),
            std.mem.sliceAsBytes(target.items()),
        );
    }
    // What follows the one that went was not worked out again.
    kept.start(&glyphs, &without, 1);
    try std.testing.expect(kept.is_all_same);
    kept.start(&glyphs, all, 1);
    try std.testing.expect(!kept.is_all_same);
    try std.testing.expectEqual(1, kept.head);
    try std.testing.expectEqual(2, kept.tail_first);
    try std.testing.expectEqual(.unknown, kept.states[1]);
    try std.testing.expectEqual(.box, kept.states[kept.at(3)]);
}

test "kept ink: without room for the frame nothing is known afterwards" {
    const allocator = std.testing.allocator;
    var kept: KeptInk = try .init(allocator, 2);
    defer kept.deinit(allocator);
    var source: scene.Scene = try .init(allocator, 2);
    defer source.deinit(allocator);
    var target: scene.Scene = try .init(allocator, 1);
    defer target.deinit(allocator);
    for (0..2) |_| try source.add_rectangle(.{
        .bounds = .{ .x = 0, .y = 0, .width = 1, .height = 1 },
        .color = .transparent,
    });
    var glyphs: gpu.Glyphs = try .init(allocator, .smallest);
    defer glyphs.deinit(allocator);
    var painter: NoPainter = .{ .glyphs = &glyphs };
    kept.start(&glyphs, source.items(), 1);
    const result = kept.paint(&painter, source.items(), 0, &target);
    try std.testing.expectError(error.SceneFull, result);
    try std.testing.expectEqual(0, kept.count);
    kept.start(&glyphs, source.items(), 1);
    try std.testing.expect(!kept.is_all_same);
}
