//! Where the letters of a text should be, worked out in the slow way. It shares no code with
//! `src/text/lines.zig`: for each line it tries every place where it could end.
//!
//! The letters are the ones of `core.PlainText`, all equally wide.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const stdx = @import("stdx");
const assert = stdx.assert;

/// They take up to two blocks of glyphs.
pub const samples = [_][]const u8{
    "",          "a",  "ab",       "one two",    "x\ny",              "\n",
    "so-so",     " ",  "gap   in", "end \nnew",  "a b c d e f g h",   "seventeen letter",
    "\n\nthird", "--", "x ",       "sixteen it", "seventeen letters", "four\nshort\nlines\n",
};
pub const letters_max = 18;
const advance = core.PlainText.advance;
const measures = core.PlainText.measures;
/// As in the code: what comes back from the layout may have another rounding.
const tolerance = 0.001;

pub fn random(prng: *stdx.Prng) core.Text {
    const sizes = [_]f32{ 8, 10, 12, 16 };
    const line_heights = [_]f32{ 0.5, 1, 1.25, 1.5 };
    return .{
        .bytes = samples[prng.below(samples.len)],
        .style = .{
            .family = @intCast(prng.below(2)),
            .size = sizes[prng.below(sizes.len)],
            .line_height = line_heights[prng.below(line_heights.len)],
            .color = .{ .red = @truncate(prng.next()), .green = 0, .blue = 0 },
            .alignment = @fromBackingInt(@as(u2, @intCast(prng.below(3)))),
            .wraps = prng.chance(75),
        },
    };
}

/// From the first letter to the end of the last one that can be seen.
pub const Line = struct {
    first: u32,
    end: u32,

    fn width(line: Line) f32 {
        return @as(f32, @floatFromInt(line.end - line.first)) * advance;
    }
};

pub const Lines = struct {
    list: [letters_max]Line = undefined,
    count: u32 = 0,

    pub fn slice(lines: *const Lines) []const Line {
        return lines.list[0..lines.count];
    }
};

pub fn lines_of(text: core.Text, width: f32) Lines {
    const bytes = text.bytes;
    const limit = if (text.style.wraps) width / text.style.size else std.math.floatMax(f32);
    var lines: Lines = .{};
    var first: u32 = 0;
    while (first < bytes.len) {
        // The shortest line that could be, and then any longer one that still fits.
        var best: ?u32 = null;
        for (first + 1..bytes.len + 1) |end| {
            const is_last = end == bytes.len or bytes[end - 1] == '\n';
            if (!is_last and bytes[end - 1] != ' ' and bytes[end - 1] != '-') continue;
            const line = trimmed(bytes, first, @intCast(end));
            const fits = line.width() <= limit + tolerance;
            // More spaces after a word that does not fit change nothing: they go with it.
            const is_same = best != null and trimmed(bytes, first, best.?).end == line.end;
            if (best == null or fits or is_same) best = @intCast(end);
            if (is_last) break;
        }
        lines.list[lines.count] = trimmed(bytes, first, best.?);
        lines.count += 1;
        first = best.?;
    }
    return lines;
}

fn trimmed(bytes: []const u8, first: u32, end: u32) Line {
    var last = end;
    while (last > first and (bytes[last - 1] == ' ' or bytes[last - 1] == '\n')) last -= 1;
    return .{ .first = first, .end = last };
}

pub fn widths(text: core.Text) layout.Range {
    var unlimited = text;
    unlimited.style.wraps = false;
    const widest = widest_of(lines_of(unlimited, 0)) * text.style.size;
    if (!text.style.wraps) return .{ .min = widest, .max = widest };
    return .{ .min = widest_of(lines_of(text, 0)) * text.style.size, .max = widest };
}

fn widest_of(lines: Lines) f32 {
    var widest: f32 = 0;
    for (lines.slice()) |line| widest = @max(widest, line.width());
    return widest;
}

pub fn height(text: core.Text, width: f32) f32 {
    const count: f32 = @floatFromInt(lines_of(text, width).count);
    return count * (text.style.line_height * text.style.size);
}

pub const Place = struct { x: f32, baseline: f32, top: f32 };

/// Where the first letter of a line goes, in a box that starts at `x` and `y`.
pub fn place(text: core.Text, line: Line, index: usize, box: [3]f32) Place {
    const size = text.style.size;
    const line_height = text.style.line_height * size;
    var top = box[1];
    // Added one by one, as whoever goes down line by line does: a product rounds in another way.
    for (0..index) |_| top += line_height;
    const free = box[2] - line.width() * size;
    const x = switch (text.style.alignment) {
        .start => box[0] + free * 0,
        .center => box[0] + free * 0.5,
        .end => box[0] + free * 1,
    };
    const letters = (measures.ascent + measures.descent) * size;
    const baseline = top + (line_height - letters) / 2 + measures.ascent * size;
    return .{ .x = x, .baseline = baseline, .top = top };
}

test "text model: lines as a person would break them" {
    for (samples) |sample| assert(sample.len <= letters_max);
    const text: core.Text = .{ .bytes = "one two", .style = .{ .size = 10 } };
    const cases = [_]struct { width: f32, ends: []const u32 }{
        .{ .width = 35, .ends = &.{7} },
        .{ .width = 34, .ends = &.{ 3, 7 } },
        .{ .width = 0, .ends = &.{ 3, 7 } },
    };
    const spaces: core.Text = .{ .bytes = "gap   in", .style = .{ .size = 10 } };
    try std.testing.expectEqual(2, lines_of(spaces, 5).count);
    for (cases) |case| {
        const lines = lines_of(text, case.width);
        try std.testing.expectEqual(case.ends.len, lines.count);
        for (case.ends, lines.slice()) |end, line| try std.testing.expectEqual(end, line.end);
    }
}
