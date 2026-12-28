//! Turns the tags of an SVG into the shapes that `svg_draw.zig` draws, in the order in which they
//! are drawn, with every style, reference and gradient already worked out.
//!
//! What it writes, in words of 32 bits: the width and the height, and then one after the other
//! - `group`, its opacity, whether shapes that cut it follow until `clipped`, where what it shows
//!   starts and ends from the top to the bottom, and how many words follow until after its `close`;
//! - `shape`, how many words it takes, its bounds, its matrix, its flags, its outline with how many
//!   words that takes, what fills it, and what draws its line with how the line is;
//! - `close`, for the last group that is open, and `end`.
//! Every place is a part of the box of the drawing, whose sides are one.

const std = @import("std");
const stdx = @import("stdx");
const arc_edges = @import("edges.zig").arc_edges;
const path = @import("svg_path.zig");
const style_zig = @import("svg_style.zig");
const text = @import("svg_text.zig");
const assert = stdx.assert;
const Matrix = path.Matrix;
const Outline = path.Outline;
const Point = path.Point;
const Style = style_zig.Style;
const Tag = text.Tag;

pub const Error = error{
    /// Its first tag is not `svg`.
    NotSvg,
    Damaged,
    /// It asks for something that is not drawn here, such as text, filters or masks.
    Unsupported,
    /// Too deep, with too many tags, or with points too far away.
    TooLarge,
    /// The place for the shapes is not enough.
    NoRoom,
};

pub const Operation = enum(u32) { group, clipped, close, shape, end };
pub const PaintKind = enum(u32) { none, color, linear, radial };
pub const Spread = enum(u32) { pad, reflect, repeat };

pub const Flags = packed struct(u32) {
    rule: enum(u1) { nonzero, evenodd } = .nonzero,
    stroke_is_first: bool = false,
    rest: u30 = 0,
};

/// Groups inside groups, each one with a layer of its own.
pub const layers_max = 4;
pub const dashes_max = 32;
pub const Size = struct { width: f32, height: f32 };

/// The longest side that a drawing may say.
const side_max = 65_536;
const depth_max = 64;
/// With those that `use` draws again, so that a small file cannot ask for endless work.
const tags_max = 16_384;
/// How many times a line may be cut into dashes.
const cuts_max = 10_000;
const chain_max = 8;
/// How many bytes may be read again, besides once the whole file: to find what `use` and paints
/// name, and what is inside of it.
const search_max = 8 << 20;
/// A stop of a gradient takes as long as passing over this many bytes.
const bytes_per_stop = 32;
/// Whoever reads a tag looks for some twenty attributes in it, one after the other. A few of them
/// are nothing, and each one of the rest takes as long as passing over this many bytes.
const attributes_usual = 64;
const bytes_per_attribute = 256;
/// How much a drawing may take to draw, in times that all of it is painted once. Drawing cannot
/// fail, so what would take too long is refused here.
const work_max = 128;
/// Out of the pixels, a shape also takes as much as this part of the width.
const work_of_shape = 1.0 / 32.0;
/// A layer is cleared, and put over what is under it, as far as what the group shows.
const work_of_group = 0.25;
/// How many edges, from the top to the bottom, take as much as painting everything once.
const edges_per_work = 1_600;
/// The least of the height that a shape takes: drawing goes over all of its edges for each strip
/// that it is in, and it is in one at least.
const strip_part: f32 = 4.0 / @as(f32, Outline.counted_side);
/// In how many edges a side counts that is as long as the whole drawing, and that passes through
/// each of its pixels.
const edges_per_side = 16;
/// Reading the style of a tag again takes as long as passing over this many bytes.
const bytes_per_style = 64;
/// Of a line: two sides, and what joins them to the ones before.
const edges_per_piece = 4;

/// `words` keeps the shapes, and `words.used` says how many it took.
pub fn read(bytes: []const u8, words: *path.Words) Error!Size {
    if (bytes.len > std.math.maxInt(u32)) return error.TooLarge;
    var reader: Reader = .{
        .tags = .{ .bytes = bytes },
        .words = words,
        .walk = .{ .tags = .{ .bytes = bytes } },
        .search_left = search_max + bytes.len,
    };
    const root = try reader.first_tag();
    try reader.collect_sheets();
    reader.tags.at = root.end;
    const size = try reader.open_root(root);
    // Nothing is open when all of it is hidden.
    if (root.is_empty and reader.level_count > 0) try reader.leave();
    while (reader.level_count > 0) {
        switch (try reader.next_token(&reader.tags) orelse return error.Damaged) {
            .open => |tag| {
                var wanted: ?Tag = tag;
                while (wanted) |now| wanted = try reader.open(now);
            },
            .close => |name| {
                const level = reader.top();
                if (level.is_use or !std.mem.eql(u8, level.name, name)) return error.Damaged;
                try reader.leave();
            },
        }
    }
    try words.put(@backingInt(Operation.end));
    return size;
}

/// Where each name is, by its hash. A page of a document may have thousands of them.
const Names = struct {
    places: [4_096]Place = @splat(.{}),

    const Place = struct {
        hash: u32 = 0,
        /// One more than where its tag starts. Zero when nobody is here.
        start: u32 = 0,
    };
    /// How many places a name may take, from its own one on.
    const tries_max = 16;

    /// They come in the order of the file, so the first tag of each name is the one that stays.
    fn add(names: *Names, name: []const u8, start: u32) void {
        const hash = std.hash.Fnv1a_32.hash(name);
        for (0..tries_max) |step| {
            const spot = &names.places[(hash +% step) % names.places.len];
            if (spot.start != 0 and spot.hash != hash) continue;
            if (spot.start == 0) spot.* = .{ .hash = hash, .start = start + 1 };
            return;
        }
    }

    /// Where to start looking for its tag. Null when no tag has it.
    fn start_of(names: *const Names, name: []const u8) ?u32 {
        const hash = std.hash.Fnv1a_32.hash(name);
        var last: u32 = 0;
        for (0..tries_max) |step| {
            const spot = names.places[(hash +% step) % names.places.len];
            if (spot.start == 0) return null;
            if (spot.hash == hash) return spot.start - 1;
            last = @max(last, spot.start - 1);
        }
        // There was no place left for it, so it comes after all of those.
        return last;
    }
};

/// Before what is inside of a group.
pub const group_words = 6;

const Kind = enum { group, use, shape, gradient, beyond };

const kinds: std.StaticStringMap(Kind) = .initComptime(.{
    .{ "g", .group },                 .{ "a", .group },
    .{ "use", .use },                 .{ "path", .shape },
    .{ "rect", .shape },              .{ "circle", .shape },
    .{ "ellipse", .shape },           .{ "line", .shape },
    .{ "polyline", .shape },          .{ "polygon", .shape },
    .{ "text", .beyond },             .{ "image", .beyond },
    .{ "switch", .beyond },           .{ "svg", .beyond },
    .{ "symbol", .beyond },           .{ "foreignObject", .beyond },
    .{ "linearGradient", .gradient }, .{ "radialGradient", .gradient },
});

const Shape = enum { path, rect, circle, ellipse, line, polyline, polygon };

const Level = struct {
    name: []const u8,
    style: Style,
    matrix: Matrix,
    has_group: bool,
    is_use: bool = false,
    /// Where the tags go on after a `use`, which has no content of its own.
    after: u32 = 0,
};

/// From the top to the bottom, as parts of the drawing. Without anything, it ends before it starts.
const Rise = struct {
    top: f32 = std.math.inf(f32),
    bottom: f32 = -std.math.inf(f32),

    fn add(rise: *Rise, other: Rise) void {
        rise.top = @min(rise.top, other.top);
        rise.bottom = @max(rise.bottom, other.bottom);
    }

    /// How much of the drawing it takes.
    fn seen(rise: Rise) f32 {
        return @max(0, @min(1, rise.bottom) - @max(0, rise.top));
    }
};

/// A group that is being read.
const Group = struct {
    /// Where its words start.
    at: u32,
    has_clip: bool,
    shown: Rise = .{},
    /// Of the shapes that cut it.
    clip: Rise = .{},
};

const Reader = struct {
    tags: text.Tags,
    words: *path.Words,
    sheet: style_zig.Sheet = .{},
    view: style_zig.View = .{ .width = 0, .height = 0 },
    levels: [depth_max]Level = undefined,
    level_count: u32 = 0,
    groups: [layers_max]Group = undefined,
    layer_count: u32 = 0,
    /// The shapes of now cut the last group.
    is_clipping: bool = false,
    /// What was found around the last tags that are not drawn where they are written. A clip may be
    /// used a thousand times.
    around: [around_max]Around = @splat(.{}),
    around_next: u32 = 0,
    walk: Walk,
    tag_count: u32 = 0,
    names: Names = .{},
    search_left: u64,
    work_left: f32 = work_max,

    const around_max = 8;

    const Around = struct {
        /// Of the tag. No tag ends at zero.
        end: u32 = 0,
        style: Style = .{},
    };

    /// Reads the file to know what is around a tag. It goes on where it was, because a file may
    /// have thousands of clips, and most of them are used in the order in which they are written.
    const Walk = struct {
        tags: text.Tags,
        /// Of each tag that is open, below the one of nobody.
        styles: [depth_max + 1]Style = undefined,
        depth: u32 = 0,
    };

    fn top(reader: *Reader) *Level {
        assert(reader.level_count > 0);
        return &reader.levels[reader.level_count - 1];
    }

    fn first_tag(reader: *Reader) Error!Tag {
        // Whatever is wrong before the first tag, it is not a drawing.
        var tags: text.Tags = .{ .bytes = reader.tags.bytes, .prefix = "" };
        const token = tags.next() catch return error.NotSvg;
        const found = token orelse return error.NotSvg;
        if (found != .open) return error.NotSvg;
        var root = found.open;
        const prefix = root.prefix_of_file() orelse return error.NotSvg;
        root.name = "svg";
        reader.tags.prefix = prefix;
        reader.walk.tags.prefix = prefix;
        return root;
    }

    /// The tags of the file from there on.
    fn tags_from(reader: *const Reader, at: u32) text.Tags {
        return .{ .bytes = reader.tags.bytes, .at = at, .prefix = reader.tags.prefix };
    }

    /// A sheet may come after what it speaks of. This also finds every tag that is not right.
    fn collect_sheets(reader: *Reader) Error!void {
        var tags = reader.tags_from(0);
        while (true) {
            const start = tags.at;
            const token = try tags.next() orelse return;
            if (token != .open) continue;
            // Once each tag may be read, as each byte.
            reader.search_left += work_of_attributes(token.open);
            if (token.open.get("id")) |name| {
                reader.names.add(name, start);
            }
            if (token.open.has_own_reference()) return error.Unsupported;
            if (std.mem.eql(u8, token.open.name, "style")) try reader.sheet.add(&tags, token.open);
        }
    }

    fn open_root(reader: *Reader, root: Tag) Error!Size {
        const box = view_box(root.get("viewBox"));
        const whole: f32 = if (box) |found| found[2] else 0;
        const tall: f32 = if (box) |found| found[3] else 0;
        const width = text.length_of(root.get("width"), whole);
        const height = text.length_of(root.get("height"), tall);
        const has_ratio = whole > 0 and tall > 0;
        const size: Size = .{
            .width = width orelse if (height != null and has_ratio)
                height.? * whole / tall
            else
                whole,
            .height = height orelse if (width != null and has_ratio)
                width.? * tall / whole
            else
                tall,
        };
        // Without any size the browsers take whatever room there is, and here there is none.
        if (!(size.width > 0 and size.height > 0)) return error.Unsupported;
        if (!(size.width <= side_max and size.height <= side_max)) return error.TooLarge;
        const inner = box orelse [4]f32{ 0, 0, size.width, size.height };
        if (inner[2] == 0 or inner[3] == 0) return error.Unsupported;
        reader.view = .{
            .width = inner[2],
            .height = inner[3],
            .has_names = style_zig.has_names(reader.tags.bytes),
        };
        const placed = place(inner, size, root.get("preserveAspectRatio") orelse "");
        const unit: Matrix = .{ .a = 1 / size.width, .d = 1 / size.height };
        try reader.words.put_floats(&.{ size.width, size.height });
        const style: Style = try .of(root, &.{}, &reader.sheet, reader.view);
        if (!style.own.is_shown) return size;
        if (style.own.is_beyond()) return error.Unsupported;
        // It turns around the middle of the drawing, and all of the others around their start.
        if (style.own.origin == .start and transform_of(root, &style) != null) {
            return error.Unsupported;
        }
        const middle: Matrix = .{ .e = size.width / 2, .f = size.height / 2 };
        const back: Matrix = .{ .e = -size.width / 2, .f = -size.height / 2 };
        const moved = (try place_of(root, &style, unit.over(middle))).over(back);
        const matrix = moved.over(placed);
        if (!matrix.is_finite()) return error.TooLarge;
        try reader.enter(root, style, matrix, .{});
        return size;
    }

    /// Reads one tag, with all that is inside unless it is a group. When it is a `use`, returns
    /// the tag that goes in its place.
    fn open(reader: *Reader, tag: Tag) Error!?Tag {
        reader.tag_count += 1;
        if (reader.tag_count > tags_max) return error.TooLarge;
        const kind = kinds.get(tag.name) orelse return reader.pass(tag);
        // Read where something asks for it.
        if (kind == .gradient) return reader.pass(tag);
        const outer = reader.top();
        const style: Style = try .of(tag, &outer.style, &reader.sheet, reader.view);
        if (!style.own.is_shown) return reader.pass(tag);
        if (kind == .beyond or style.own.is_beyond()) return error.Unsupported;
        const matrix = try place_of(tag, &style, outer.matrix);
        switch (kind) {
            .group => {
                try reader.enter(tag, style, matrix, .{});
                if (tag.is_empty) try reader.leave();
                return null;
            },
            .use => return reader.open_use(tag, style, matrix),
            .shape => {
                try reader.shape_with_group(tag, &style, matrix);
                return reader.pass(tag);
            },
            .gradient, .beyond => unreachable,
        }
    }

    /// The next one of these tags. What is passed over counts, because it may be read many times.
    fn next_token(reader: *Reader, tags: *text.Tags) Error!?text.Token {
        const start = tags.at;
        const token = try tags.next();
        try reader.search(tags.at - start);
        if (token) |found| if (found == .open) try reader.search(work_of_attributes(found.open));
        return token;
    }

    fn work_of_attributes(tag: Tag) u32 {
        return (tag.attribute_count -| attributes_usual) *| bytes_per_attribute;
    }

    fn skip(reader: *Reader, tags: *text.Tags, tag: Tag) Error!void {
        const start = tags.at;
        try tags.skip(tag);
        try reader.search(tags.at -| start);
    }

    fn search(reader: *Reader, bytes: u32) Error!void {
        if (bytes > reader.search_left) return error.TooLarge;
        reader.search_left -= bytes;
    }

    fn pass(reader: *Reader, tag: Tag) Error!?Tag {
        try reader.skip(&reader.tags, tag);
        try reader.leave_uses();
        return null;
    }

    fn open_use(reader: *Reader, tag: Tag, style: Style, matrix: Matrix) Error!?Tag {
        const name = tag.target() orelse return reader.pass(tag);
        const target = try reader.find(name) orelse return reader.pass(tag);
        try reader.skip(&reader.tags, tag);
        const moved = matrix.over(reader.offset_of(tag));
        try reader.enter(tag, style, moved, .{ .is_use = true, .after = reader.tags.at });
        reader.tags.at = target.end;
        return target;
    }

    fn offset_of(reader: *const Reader, use: Tag) Matrix {
        return .{
            .e = text.length_of(use.get("x"), reader.view.width) orelse 0,
            .f = text.length_of(use.get("y"), reader.view.height) orelse 0,
        };
    }

    const Entry = struct { is_use: bool = false, after: u32 = 0 };

    fn enter(
        reader: *Reader,
        tag: Tag,
        style: Style,
        matrix: Matrix,
        entry: Entry,
    ) Error!void {
        // Also how a `use` that draws itself ends.
        if (reader.level_count == depth_max) return error.TooLarge;
        const has_group = try reader.begin_group(&style, matrix, style.own.opacity);
        reader.levels[reader.level_count] = .{
            .name = tag.name,
            .style = style,
            .matrix = matrix,
            .has_group = has_group,
            .is_use = entry.is_use,
            .after = entry.after,
        };
        reader.level_count += 1;
    }

    fn leave(reader: *Reader) Error!void {
        const level = reader.top();
        if (level.has_group) try reader.end_group();
        if (level.is_use) reader.tags.at = level.after;
        reader.level_count -= 1;
        try reader.leave_uses();
    }

    /// The only thing inside of a `use` was read, so it is over.
    fn leave_uses(reader: *Reader) Error!void {
        while (reader.level_count > 0 and reader.top().is_use) {
            const level = reader.top();
            if (level.has_group) try reader.end_group();
            reader.tags.at = level.after;
            reader.level_count -= 1;
        }
    }

    /// Only when it is needed: a layer costs as much as the whole drawing. True when it is.
    fn begin_group(reader: *Reader, style: *const Style, matrix: Matrix, opacity: f32) Error!bool {
        // One that asks for what does not exist is not cut.
        const clip = if (style.own.clip) |name|
            try reader.find_named(name, "clipPath")
        else
            null;
        if (clip == null and opacity == 1) return false;
        if (reader.layer_count == layers_max) return error.TooLarge;
        reader.groups[reader.layer_count] = .{ .at = reader.words.used, .has_clip = clip != null };
        reader.layer_count += 1;
        try reader.words.put(@backingInt(Operation.group));
        try reader.words.put_float(opacity);
        try reader.words.put(@intFromBool(clip != null));
        // Known when it ends.
        for (0..3) |_| try reader.words.put(0);
        if (clip) |tag| {
            reader.is_clipping = true;
            try reader.clip_shapes(tag, matrix);
            reader.is_clipping = false;
            try reader.words.put(@backingInt(Operation.clipped));
        }
        return true;
    }

    fn end_group(reader: *Reader) Error!void {
        assert(reader.layer_count > 0);
        reader.layer_count -= 1;
        try reader.words.put(@backingInt(Operation.close));
        const group = &reader.groups[reader.layer_count];
        var shown = group.shown;
        if (group.has_clip) shown = .{
            .top = @max(shown.top, group.clip.top),
            .bottom = @min(shown.bottom, group.clip.bottom),
        };
        const words = reader.words;
        words.all[group.at + 3] = @bitCast(shown.top);
        words.all[group.at + 4] = @bitCast(shown.bottom);
        words.all[group.at + 5] = words.used - (group.at + group_words);
        try reader.spend(shown.seen() * work_of_group);
        reader.show(shown);
    }

    /// Something of the group that is open, or of what cuts it, is there.
    fn show(reader: *Reader, rise: Rise) void {
        if (reader.layer_count == 0 or rise.seen() == 0) return;
        const group = &reader.groups[reader.layer_count - 1];
        if (reader.is_clipping) group.clip.add(rise) else group.shown.add(rise);
    }

    fn clip_shapes(reader: *Reader, clip: Tag, matrix: Matrix) Error!void {
        const units = clip.get("clipPathUnits") orelse "userSpaceOnUse";
        if (!std.mem.eql(u8, units, "userSpaceOnUse")) return error.Unsupported;
        const around = try reader.style_around(clip);
        const outer: Style = try .of(clip, &around, &reader.sheet, reader.view);
        if (outer.own.clip != null or outer.own.is_beyond()) return error.Unsupported;
        const placed = try place_of(clip, &outer, matrix);
        if (clip.is_empty) return;
        var tags = reader.tags_from(clip.end);
        while (try reader.next_token(&tags)) |token| {
            if (token == .close) return;
            reader.tag_count += 1;
            if (reader.tag_count > tags_max) return error.TooLarge;
            try reader.clip_shape(token.open, &outer, placed);
            try reader.skip(&tags, token.open);
        }
        return error.Damaged;
    }

    fn clip_shape(reader: *Reader, tag: Tag, outer: *const Style, matrix: Matrix) Error!void {
        const kind = kinds.get(tag.name) orelse return;
        var style: Style = try .of(tag, outer, &reader.sheet, reader.view);
        if (!style.own.is_shown) return;
        if (style.own.clip != null or style.own.is_beyond()) return error.Unsupported;
        var placed = try place_of(tag, &style, matrix);
        var shape = tag;
        if (kind == .use) {
            shape = try reader.find(tag.target() orelse return) orelse return;
            style = try .of(shape, &style, &reader.sheet, reader.view);
            placed = try place_of(shape, &style, placed.over(reader.offset_of(tag)));
            if (!style.own.is_shown) return;
            if (style.own.clip != null or style.own.is_beyond()) return error.Unsupported;
        }
        if (kinds.get(shape.name) != .shape) return error.Unsupported;
        if (!style.is_visible) return;
        style.fill = .{ .color = style_zig.black };
        style.fill_opacity = 1;
        style.fill_rule = style.clip_rule;
        style.stroke = .none;
        try reader.put_shape(shape, &style, placed, 1);
    }

    fn find(reader: *Reader, name: []const u8) Error!?Tag {
        // It may come from a tag around the one that asks, so it is read for each one.
        try reader.search(@intCast(name.len));
        // The first one with this hash, which is nearly always the one.
        const first = reader.names.start_of(name) orelse return null;
        var tags = reader.tags_from(first);
        while (true) {
            const token = try reader.next_token(&tags) orelse return null;
            if (token != .open) continue;
            if (std.mem.eql(u8, token.open.get("id") orelse continue, name)) return token.open;
        }
    }

    fn spend(reader: *Reader, work: f32) Error!void {
        reader.work_left -= work;
        if (!(reader.work_left >= 0)) return error.TooLarge;
    }

    fn find_named(reader: *Reader, name: []const u8, kind: []const u8) Error!?Tag {
        const found = try reader.find(name) orelse return null;
        return if (std.mem.eql(u8, found.name, kind)) found else null;
    }

    fn shape_with_group(
        reader: *Reader,
        tag: Tag,
        style: *const Style,
        matrix: Matrix,
    ) Error!void {
        if (!style.is_visible) return;
        if (style.has_markers()) return error.Unsupported;
        const has_both = style.fill != .none and style.stroke != .none;
        // With only one thing to draw, its opacity is the one of its paint.
        const opacity = if (has_both) style.own.opacity else 1;
        const has_group = try reader.begin_group(style, matrix, opacity);
        try reader.put_shape(tag, style, matrix, if (has_both) 1 else style.own.opacity);
        if (has_group) try reader.end_group();
    }

    fn put_shape(
        reader: *Reader,
        tag: Tag,
        style: *const Style,
        matrix: Matrix,
        opacity: f32,
    ) Error!void {
        // Everything on one line: nothing to see.
        if (matrix.inverse() == null) return;
        const is_painted = style.fill != .none or style.stroke != .none;
        const is_sized = style.own.sizes.intersectWith(sizes_of(tag)).count() > 0;
        if (is_painted and is_sized) return error.Unsupported;
        const words = reader.words;
        const start = words.used;
        try words.put(@backingInt(Operation.shape));
        for (0..5) |_| try words.put(0);
        try words.put_floats(&matrix.numbers());
        try words.put(@bitCast(Flags{
            .rule = if (style.fill_rule == .evenodd) .evenodd else .nonzero,
            .stroke_is_first = style.stroke_is_first,
        }));
        const outline_start = words.used;
        try words.put(0);
        var outline: Outline = .{ .words = words, .matrix = matrix };
        try reader.outline_of(tag, &outline);
        if (outline.exact.is_empty()) {
            words.used = start;
            return;
        }
        const outline_size = words.used - outline_start - 1;
        words.all[outline_start] = outline_size;
        try reader.put_paint(style.fill, style, style.fill_opacity * opacity, &outline);
        const line = try reader.put_line(tag, style, opacity, &outline);
        const across, const down = line.margin;
        words.all[start + 1] = words.used - start - 2;
        const reach = outline.reach;
        for ([4]f32{
            reach.left - across,  reach.top - down,
            reach.right + across, reach.bottom + down,
        }, start + 2..) |side, at| words.all[at] = @bitCast(side);
        // What is out of the drawing is passed over.
        const wide = @min(1, reach.right + across) - @max(0, reach.left - across);
        const rise: Rise = .{ .top = reach.top - down, .bottom = reach.bottom + down };
        const tall = rise.seen();
        if (!(wide > 0 and tall > 0)) return;
        reader.show(rise);
        const both: f32 = if (style.fill != .none and line.is_seen) 2 else 1;
        try reader.spend(tall * both * (wide + work_of_shape));
        const fill_edges = if (style.fill != .none) outline.edges else 0;
        const strips = @min(1, tall + strip_part);
        try reader.spend(strips * (fill_edges + line.edges) / edges_per_work);
    }

    fn outline_of(reader: *const Reader, tag: Tag, outline: *Outline) Error!void {
        const wide = reader.view.width;
        const tall = reader.view.height;
        const center: Point = .{ .x = number(tag, "cx", wide), .y = number(tag, "cy", tall) };
        switch (std.meta.stringToEnum(Shape, tag.name).?) {
            .path => try outline.parse(tag.get("d") orelse return),
            .rect => {
                const corner: Point = .{ .x = number(tag, "x", wide), .y = number(tag, "y", tall) };
                const size: Point = .{
                    .x = number(tag, "width", wide),
                    .y = number(tag, "height", tall),
                };
                if (size.x <= 0 or size.y <= 0) return;
                const rx = radius_of(tag, "rx", wide);
                const ry = radius_of(tag, "ry", tall);
                try outline.rectangle(corner, size, rx orelse ry orelse 0, ry orelse rx orelse 0);
            },
            .circle => {
                const radius = number(tag, "r", reader.view.diagonal());
                if (radius > 0) try outline.ellipse(center, radius, radius);
            },
            .ellipse => {
                const rx = radius_of(tag, "rx", wide);
                const ry = radius_of(tag, "ry", tall);
                const x = rx orelse ry orelse 0;
                const y = ry orelse rx orelse 0;
                if (x > 0 and y > 0) try outline.ellipse(center, x, y);
            },
            .line => {
                try outline.move(.{ .x = number(tag, "x1", wide), .y = number(tag, "y1", tall) });
                try outline.line(.{ .x = number(tag, "x2", wide), .y = number(tag, "y2", tall) });
            },
            .polyline => try outline.polygon(tag.get("points") orelse return, false),
            .polygon => try outline.polygon(tag.get("points") orelse return, true),
        }
    }

    const Line = struct {
        is_seen: bool = false,
        /// How far from its outline it may reach, across and down.
        margin: [2]f32 = .{ 0, 0 },
        /// In how many it is drawn, or somewhat more.
        edges: f32 = 0,
    };

    fn put_line(
        reader: *Reader,
        tag: Tag,
        style: *const Style,
        opacity: f32,
        outline: *const Outline,
    ) Error!Line {
        const words = reader.words;
        const kind_at = words.used;
        const paint: style_zig.Paint = if (style.stroke_width == 0) .none else style.stroke;
        try reader.put_paint(paint, style, style.stroke_opacity * opacity, outline);
        if (words.all[kind_at] == @backingInt(PaintKind.none)) return .{};
        try words.put_float(style.stroke_width);
        try words.put(@backingInt(style.cap));
        try words.put(@backingInt(style.join));
        try words.put_float(style.miter);
        try words.put_float(style.dash_offset);
        const dashes = try reader.put_dashes(tag, style, outline.length);
        const radius = style.stroke_width / 2 * outline.matrix.stretch();
        const half_turn = arc_edges(radius, Outline.counted_tolerance, std.math.pi);
        const ends: f32 = if (style.cap == .round) 2 * half_turn else 0;
        const edges = edges_per_piece * outline.edges + half_turn * outline.turns +
            (edges_per_piece + ends + edges_per_side * @min(1, 2 * radius)) * dashes;
        const miter = if (style.join == .miter) style.miter else 1;
        const corner = @max(miter, std.math.sqrt2);
        var margin = outline.matrix.stretches();
        for (&margin) |*side| {
            side.* *= style.stroke_width / 2 * corner;
            if (!(side.* <= Outline.far)) return error.TooLarge;
        }
        return .{ .is_seen = true, .margin = margin, .edges = edges };
    }

    /// Returns how many times they cut a line of this length, or more.
    fn put_dashes(reader: *Reader, tag: Tag, style: *const Style, length: f32) Error!f32 {
        const words = reader.words;
        const count_at = words.used;
        try words.put(0);
        // It may come from a tag around this one, so it is read for each shape.
        try reader.search(@intCast(style.dash.len));
        var scanner: text.Scanner = .{ .bytes = style.dash };
        var count: u32 = 0;
        var sum: f32 = 0;
        var gaps: f32 = 0;
        while (!scanner.is_done()) {
            const dash = scanner.length(reader.view.diagonal()) orelse break;
            if (!(dash >= 0 and dash <= 1e9)) break;
            if (count == dashes_max) return error.TooLarge;
            try words.put_float(dash);
            count += 1;
            sum += dash;
            if (count % 2 == 0) gaps += dash;
            scanner.skip_comma();
        }
        // With an odd count they are read twice, so each one is also a gap.
        if (count % 2 == 1) gaps = sum;
        // One that is not right, or without any gap, is a whole line.
        if (!scanner.is_done() or gaps == 0) {
            words.used = count_at + 1;
            return 0;
        }
        if (tag.get("pathLength") != null) return error.Unsupported;
        const cuts = length / sum * @as(f32, @floatFromInt(count));
        if (cuts > cuts_max) return error.TooLarge;
        if (count % 2 == 1) {
            if (2 * count > dashes_max) return error.TooLarge;
            for (0..count) |index| try words.put(words.all[count_at + 1 + index]);
            count *= 2;
        }
        words.all[count_at] = count;
        return cuts;
    }

    fn put_paint(
        reader: *Reader,
        paint: style_zig.Paint,
        style: *const Style,
        opacity: f32,
        outline: *const Outline,
    ) Error!void {
        if (paint == .server) {
            if (try reader.find(paint.server.name)) |tag| {
                if (kinds.get(tag.name) == .gradient) {
                    return reader.put_gradient(tag, style.color_of(paint), opacity, outline);
                }
                // A pattern, or a kind of paint that is newer than this.
                return error.Unsupported;
            }
        }
        return reader.put_color(style.color_of(paint), opacity);
    }

    fn put_color(reader: *Reader, color: ?style_zig.Color, opacity: f32) Error!void {
        const found = color orelse return reader.words.put(@backingInt(PaintKind.none));
        try reader.words.put(@backingInt(PaintKind.color));
        try reader.words.put(@bitCast(faded(found, opacity)));
    }

    /// A gradient takes what it does not say from the one that it names, and so on.
    const Chain = struct {
        tags: [chain_max]Tag = undefined,
        count: u32 = 0,

        fn get(chain: *const Chain, name: []const u8) ?[]const u8 {
            for (chain.tags[0..chain.count]) |tag| if (tag.get(name)) |value| return value;
            return null;
        }

        fn length(chain: *const Chain, name: []const u8, per_cent: f32) ?f32 {
            return text.length_of(chain.get(name), per_cent);
        }
    };

    fn chain_of(reader: *Reader, first: Tag) Error!Chain {
        var chain: Chain = .{};
        var next: ?Tag = first;
        while (next) |tag| {
            if (kinds.get(tag.name) != .gradient) break;
            // One that names itself, also through others, takes nothing more.
            for (chain.tags[0..chain.count]) |known| if (known.end == tag.end) return chain;
            if (chain.count == chain_max) return error.TooLarge;
            chain.tags[chain.count] = tag;
            chain.count += 1;
            next = try reader.find(tag.target() orelse break);
        }
        return chain;
    }

    /// `otherwise` is the color for when there is nothing to turn into a gradient.
    fn put_gradient(
        reader: *Reader,
        tag: Tag,
        otherwise: ?style_zig.Color,
        opacity: f32,
        outline: *const Outline,
    ) Error!void {
        const chain = try reader.chain_of(tag);
        const words = reader.words;
        const start = words.used;
        const units = chain.get("gradientUnits") orelse "objectBoundingBox";
        const is_own = !std.mem.eql(u8, units, "userSpaceOnUse");
        const view: style_zig.View = if (is_own) .{ .width = 1, .height = 1 } else reader.view;
        var matrix = outline.matrix;
        if (is_own) {
            const box = outline.exact;
            const size: Point = .{ .x = box.right - box.left, .y = box.bottom - box.top };
            matrix = matrix.over(.{ .a = size.x, .d = size.y, .e = box.left, .f = box.top });
        }
        if (chain.get("gradientTransform")) |value| {
            matrix = matrix.over(path.parse_transform(value) orelse .{});
        }
        // A box without width or height has no gradient.
        const back = matrix.inverse() orelse return reader.put_color(otherwise, opacity);
        const is_flat = if (std.mem.eql(u8, tag.name, "linearGradient"))
            try reader.put_linear(&chain, view, back)
        else
            try reader.put_radial(&chain, view, back);
        const last = try reader.put_stops(&chain, opacity);
        if (last.count >= 2 and !is_flat) return;
        // All of one color.
        words.used = start;
        return reader.put_color(if (last.count == 0) null else last.color, 1);
    }

    fn put_spread(reader: *Reader, chain: *const Chain) Error!void {
        const value = chain.get("spreadMethod") orelse "pad";
        const spread = std.meta.stringToEnum(Spread, value) orelse .pad;
        try reader.words.put(@backingInt(spread));
    }

    /// Three numbers that make a place into how far along the gradient it is. True when it starts
    /// where it ends.
    fn put_linear(
        reader: *Reader,
        chain: *const Chain,
        view: style_zig.View,
        back: Matrix,
    ) Error!bool {
        const x1 = chain.length("x1", view.width) orelse 0;
        const y1 = chain.length("y1", view.height) orelse 0;
        const x = (chain.length("x2", view.width) orelse view.width) - x1;
        const y = (chain.length("y2", view.height) orelse 0) - y1;
        const size = x * x + y * y;
        try reader.words.put(@backingInt(PaintKind.linear));
        try reader.put_spread(chain);
        const along = [3]f32{
            (back.a * x + back.b * y) / size,
            (back.c * x + back.d * y) / size,
            ((back.e - x1) * x + (back.f - y1) * y) / size,
        };
        for (along) |part| if (!std.math.isFinite(part)) return true;
        try reader.words.put_floats(&along);
        return false;
    }

    /// A matrix to where the outer circle is the one of radius one, and there the inner circle.
    fn put_radial(
        reader: *Reader,
        chain: *const Chain,
        view: style_zig.View,
        back: Matrix,
    ) Error!bool {
        const cx = chain.length("cx", view.width) orelse view.width / 2;
        const cy = chain.length("cy", view.height) orelse view.height / 2;
        const r = chain.length("r", view.diagonal()) orelse view.diagonal() / 2;
        try reader.words.put(@backingInt(PaintKind.radial));
        try reader.put_spread(chain);
        const unit: Matrix = .{ .a = 1 / r, .d = 1 / r, .e = -cx / r, .f = -cy / r };
        const matrix = unit.over(back);
        if (r <= 0 or !matrix.is_finite()) return true;
        const focus = unit.apply(.{
            .x = chain.length("fx", view.width) orelse cx,
            .y = chain.length("fy", view.height) orelse cy,
        });
        const inner = std.math.clamp((chain.length("fr", view.diagonal()) orelse 0) / r, 0, 1);
        if (!std.math.isFinite(focus.x) or !std.math.isFinite(focus.y)) return true;
        try reader.words.put_floats(&matrix.numbers());
        try reader.words.put_floats(&.{ focus.x, focus.y, inner });
        return false;
    }

    const Stops = struct { count: u32, color: style_zig.Color };

    /// Of the first one of the chain that has any. Returns how many and the last color.
    fn put_stops(reader: *Reader, chain: *const Chain, opacity: f32) Error!Stops {
        const words = reader.words;
        const count_at = words.used;
        try words.put(0);
        var found: Stops = .{ .count = 0, .color = style_zig.black };
        for (chain.tags[0..chain.count]) |gradient| {
            if (gradient.is_empty) continue;
            const outer: Style = try .of(gradient, &.{}, &reader.sheet, reader.view);
            var tags = reader.tags_from(gradient.end);
            var offset: f32 = 0;
            while (try reader.next_token(&tags)) |token| {
                if (token == .close) break;
                const tag = token.open;
                try reader.skip(&tags, tag);
                try reader.search(bytes_per_stop);
                if (!std.mem.eql(u8, tag.name, "stop")) continue;
                var style: Style = try .of(tag, &outer, &reader.sheet, reader.view);
                if (style.own.beyond.variable) return error.Unsupported;
                if (style.own.stop_color == .current) {
                    const around = try reader.style_around(gradient);
                    const inner: Style = try .of(gradient, &around, &reader.sheet, reader.view);
                    style = try .of(tag, &inner, &reader.sheet, reader.view);
                }
                const said = text.length_of(tag.get("offset"), 1) orelse 0;
                offset = std.math.clamp(said, offset, 1);
                const color = style.color_of(style.own.stop_color) orelse style_zig.black;
                found.color = faded(color, style.own.stop_opacity * opacity);
                found.count += 1;
                try words.put_float(offset);
                try words.put(@bitCast(found.color));
            }
            if (found.count > 0) break;
        }
        words.all[count_at] = found.count;
        return found;
    }

    /// What a tag has from the ones around it where it is written, which is not where it is used.
    fn style_around(reader: *Reader, wanted: Tag) Error!Style {
        for (&reader.around) |*each| if (each.end == wanted.end) return each.style;
        const style = try reader.find_around(wanted);
        reader.around[reader.around_next] = .{ .end = wanted.end, .style = style };
        reader.around_next = (reader.around_next + 1) % around_max;
        return style;
    }

    fn find_around(reader: *Reader, wanted: Tag) Error!Style {
        const walk = &reader.walk;
        if (walk.tags.at == 0 or walk.tags.at >= wanted.end) {
            walk.tags.at = 0;
            walk.styles[0] = .{};
            walk.depth = 0;
        }
        while (true) {
            const start = walk.tags.at;
            const token = try reader.next_token(&walk.tags) orelse return error.Damaged;
            if (token == .close) {
                if (walk.depth == 0) return error.Damaged;
                walk.depth -= 1;
                continue;
            }
            const tag = token.open;
            const outer = &walk.styles[walk.depth];
            if (tag.end == wanted.end) {
                // The next one may be inside of it.
                walk.tags.at = start;
                return outer.*;
            }
            if (tag.is_empty) continue;
            if (walk.depth == depth_max) return error.TooLarge;
            try reader.search(bytes_per_style);
            const style: Style = try .of(tag, outer, &reader.sheet, reader.view);
            walk.depth += 1;
            walk.styles[walk.depth] = style;
        }
    }
};

fn faded(color: style_zig.Color, opacity: f32) style_zig.Color {
    assert(opacity >= 0 and opacity <= 1);
    const alpha: f32 = @floatFromInt(color[3]);
    return .{ color[0], color[1], color[2], @intFromFloat(@round(alpha * opacity)) };
}

/// Nothing when it is not said, or not right.
fn number(tag: Tag, name: []const u8, per_cent: f32) f32 {
    return text.length_of(tag.get(name), per_cent) orelse 0;
}

/// Below nothing it is not right, and then it is as the other one.
fn radius_of(tag: Tag, name: []const u8, per_cent: f32) ?f32 {
    const radius = text.length_of(tag.get(name), per_cent) orelse return null;
    return if (radius >= 0) radius else null;
}

/// Those that change this shape.
fn sizes_of(shape: Tag) Style.Sizes {
    return switch (std.meta.stringToEnum(Shape, shape.name).?) {
        .path => .init(.{ .d = true }),
        .rect => .init(.{
            .x = true,
            .y = true,
            .width = true,
            .height = true,
            .rx = true,
            .ry = true,
        }),
        .circle => .init(.{ .cx = true, .cy = true, .r = true }),
        .ellipse => .init(.{ .cx = true, .cy = true, .rx = true, .ry = true }),
        .line, .polyline, .polygon => .empty,
    };
}

/// One that is not right moves nothing, as in every other program.
fn transform_of(tag: Tag, style: *const Style) ?Matrix {
    if (style.own.moves == .none) return null;
    return path.parse_transform(tag.get("transform") orelse return null);
}

fn place_of(tag: Tag, style: *const Style, outer: Matrix) Error!Matrix {
    const matrix = outer.over(transform_of(tag, style) orelse return outer);
    if (style.own.origin == .elsewhere) return error.Unsupported;
    return if (matrix.is_finite()) matrix else error.TooLarge;
}

/// Null also when it is not right, which is as if nobody had said it.
fn view_box(value: ?[]const u8) ?[4]f32 {
    var scanner: text.Scanner = .{ .bytes = value orelse return null };
    var box: [4]f32 = undefined;
    for (&box) |*side| {
        scanner.skip_comma();
        side.* = scanner.number() orelse return null;
        if (!std.math.isFinite(side.*)) return null;
    }
    if (!scanner.is_done() or box[2] < 0 or box[3] < 0) return null;
    return box;
}

/// The attribute `preserveAspectRatio`: in the middle, and whole, unless it says something else.
fn place(box: [4]f32, size: Size, value: []const u8) Matrix {
    const wide = size.width / box[2];
    const tall = size.height / box[3];
    var scale: Point = .{ .x = wide, .y = tall };
    if (std.mem.indexOf(u8, value, "none") == null) {
        const is_cut = std.mem.indexOf(u8, value, "slice") != null;
        const side = if (is_cut) @max(wide, tall) else @min(wide, tall);
        scale = .{ .x = side, .y = side };
    }
    const across = part_of(value, "xM");
    const down = part_of(value, "YM");
    return .{
        .a = scale.x,
        .d = scale.y,
        .e = (size.width - box[2] * scale.x) * across - box[0] * scale.x,
        .f = (size.height - box[3] * scale.y) * down - box[1] * scale.y,
    };
}

fn part_of(value: []const u8, before: []const u8) f32 {
    const at = std.mem.indexOf(u8, value, before) orelse return 0.5;
    const rest = value[at + before.len ..];
    if (std.mem.startsWith(u8, rest, "in")) return 0;
    if (std.mem.startsWith(u8, rest, "ax")) return 1;
    return 0.5;
}

test "svg_read: every name is found from its first tag on, also when there is no place for it" {
    var names: Names = .{};
    var room: [8]u8 = undefined;
    const count = 5_000;
    for (0..2) |round| for (0..count) |index| {
        const name = try std.fmt.bufPrint(&room, "c{d}", .{index});
        names.add(name, @intCast(round * count + index));
    };
    var far_count: u32 = 0;
    for (0..count) |index| {
        const name = try std.fmt.bufPrint(&room, "c{d}", .{index});
        const start = names.start_of(name).?;
        try std.testing.expect(start <= index);
        if (start < index) far_count += 1;
    }
    try std.testing.expect(far_count > 0);
    names = .{};
    try std.testing.expectEqual(null, names.start_of("a"));
    // Two names with the same hash.
    names.add("costarring", 7);
    names.add("liquid", 9);
    try std.testing.expectEqual(7, names.start_of("liquid"));
}
