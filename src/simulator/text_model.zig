//! Where the letters of a text should be, worked out in the slow way. It shares no code with
//! `src/text/lines.zig`: for each line it tries every place where it could end.
//!
//! The letters are the ones of `core.PlainText`, all equally wide.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

/// They take up to two blocks of glyphs.
pub const samples = [_][]const u8{
    "",          "a",  "ab",       "one two",    "x\ny",              "\n",
    "so-so",     " ",  "gap   in", "end \nnew",  "a b c d e f g h",   "seventeen letter",
    "\n\nthird", "--", "x ",       "sixteen it", "seventeen letters", "four\nshort\nlines\n",
};
pub const letters_max = 18;
pub const parts_max = 3;
const advance = core.PlainText.advance;
const measures = core.PlainText.measures;
/// As in the code: what comes back from the layout may have another rounding.
const tolerance = 0.001;

/// Changes of look for each sample. They live as long as the program, as the bytes do.
const parts_of_samples = blk: {
    @setEvalBranchQuota(200_000);
    var prng = stdx.Prng.init(12);
    var lists: [samples.len][8][parts_max]core.Text.Part = undefined;
    for (samples, &lists) |sample, *of_sample| for (of_sample) |*list| {
        for (list, 0..) |*part, index| {
            // Each one inside its share of the letters, and often next to the one before it.
            const share = @max(1, sample.len / parts_max);
            const start: u32 = @intCast(index * share);
            part.* = random_part(&prng, start, @intCast(prng.between(start + 1, start + share)));
        }
    };
    break :blk lists;
};

fn random_part(prng: *stdx.Prng, start: u32, end: u32) core.Text.Part {
    const scales = [_]f32{ 1, 1, 0.5, 1.5, 2 };
    const color: scene.Color = .{ .red = @truncate(prng.next()), .green = 1, .blue = 0 };
    const other: scene.Color = .{ .red = 1, .green = 2, .blue = 3, .alpha = 100 };
    return .{
        .start = start,
        .end = end,
        .family = if (prng.chance(30)) @intCast(prng.below(3)) else null,
        .scale = scales[prng.below(scales.len)],
        .color = if (prng.chance(50)) color else null,
        .fill = if (prng.chance(30)) color else .transparent,
        .is_underlined = prng.chance(30),
        .is_struck = prng.chance(20),
        // From what is drawn already, as below.
        .under = switch (color.red % 8) {
            1 => .{ .is_wavy = true },
            2 => .{ .is_wavy = true, .thickness = 0.75, .color = other },
            3 => .{ .thickness = 3 },
            else => .{},
        },
        .through = switch (color.red % 16) {
            4 => .{ .color = other },
            5 => .{ .thickness = 0.5, .is_wavy = true },
            else => .{},
        },
        .opacity = if (color.red % 16 >= 13) 0.5 else 1,
        .on_click = if (prng.chance(40)) .{
            .function = @fromBackingInt(1),
            .entity = .{ .index = 0, .generation = 1 },
            .argument = 5_000 + start,
        } else null,
    };
}

pub fn random(prng: *stdx.Prng) core.Text {
    const sizes = [_]f32{ 8, 10, 12, 16 };
    const line_heights = [_]f32{ 0.5, 1, 1.25, 1.5 };
    const sample = prng.below(samples.len);
    const list = &parts_of_samples[sample][prng.below(8)];
    const parts_count = if (samples[sample].len < parts_max) 0 else prng.below(parts_max + 1);
    var random_text: core.Text = .{
        .bytes = samples[sample],
        .parts = if (prng.chance(50)) list[0..parts_count] else &.{},
        .style = .{
            .family = @intCast(prng.below(2)),
            .size = sizes[prng.below(sizes.len)],
            .line_height = line_heights[prng.below(line_heights.len)],
            .color = .{ .red = @truncate(prng.next()), .green = 0, .blue = 0 },
            .alignment = @fromBackingInt(@as(u2, @intCast(prng.below(3)))),
            .wraps = prng.chance(75),
            .has_ellipsis = prng.chance(50),
        },
    };
    // From what is drawn already, so that the texts of an old seed are the same.
    const red = random_text.style.color.red;
    if (red % 4 == 0) random_text.marks = &.{ .breaks_words = true };
    if (red % 8 == 6) random_text.marks = &.{ .lines_max = 1 };
    if (red % 8 == 7) random_text.marks = &.{ .lines_max = 2 };
    if (red % 16 == 8) random_text.marks = &.{ .breaks_words = true, .lines_max = 1 };
    if (red % 16 == 3) random_text.marks = &.{ .cuts_middle = true };
    if (red % 16 == 5) random_text.marks = &.{ .cuts_middle = true, .lines_max = 1 };
    if (red % 16 == 9) random_text.marks = &.{ .keeps_line = true };
    if (red % 16 == 1) random_text.marks = &.{ .cuts_start = true };
    if (red % 16 == 2) random_text.marks = &.{ .cuts_start = true, .lines_max = 1 };
    // A part of an em that has no rounding.
    if (red % 32 == 10) random_text.style.letter_spacing = random_text.style.size / 8;
    if (red % 32 == 11) random_text.style.letter_spacing = -random_text.style.size / 8;
    return random_text;
}

/// From the first letter to the end of the last one that can be seen.
pub const Line = struct {
    first: u32,
    end: u32,
    /// Where the next one starts.
    next: u32 = 0,

    fn width(line: Line, text: core.Text) f32 {
        return width_between(text, line.first, line.end);
    }

    /// Of its largest letter, with the ones that are not seen.
    pub fn scale(line: Line, text: core.Text) f32 {
        var largest: f32 = 0;
        for (line.first..line.next) |at| largest = @max(largest, scale_at(text, at));
        return largest;
    }
};

pub const Lines = struct {
    list: [letters_max]Line = undefined,
    count: u32 = 0,
    /// There are more of them, which are not seen.
    has_more: bool = false,

    pub fn slice(lines: *const Lines) []const Line {
        return lines.list[0..lines.count];
    }
};

pub fn part_at(text: core.Text, at: usize) ?*const core.Text.Part {
    return for (text.parts) |*part| {
        if (at >= part.start and at < part.end) break part;
    } else null;
}

fn scale_at(text: core.Text, at: usize) f32 {
    return if (part_at(text, at)) |part| part.scale else 1;
}

pub fn width_between(text: core.Text, first: usize, end: usize) f32 {
    var width: f32 = 0;
    const spacing = text.style.letter_spacing / text.style.size;
    for (first..end) |at| width += advance * scale_at(text, at) + spacing;
    return width;
}

/// What is left of a line, and on which side the "…" goes.
const Cut = struct {
    first: u32,
    end: u32,
    is_before: bool,
    /// What is seen after the "…", when it is in the middle.
    rest: Line = .{ .first = 0, .end = 0 },
};

/// Where a line that does not fit, or the last one that is seen, is cut. Null when nothing is.
fn cut_of(text: core.Text, line: Line, width: f32, is_last_seen: bool) ?Cut {
    const size = text.style.size;
    if (!text.style.has_ellipsis) return null;
    const has_room = text.style.wraps or line.width(text) * size <= width + 0.01;
    if (has_room and !is_last_seen) return null;
    const room = @max(0, width / size - advance) + tolerance;
    const cuts_start = if (text.marks) |marks| marks.cuts_start else false;
    if (cuts_start and !has_room) {
        var first = line.first;
        while (width_between(text, first, line.end) > room) first += 1;
        while (first < line.end and text.bytes[first] == ' ') first += 1;
        return .{ .first = first, .end = line.end, .is_before = true };
    }
    const is_middle = if (text.marks) |marks| marks.cuts_middle and !has_room else false;
    const half = if (is_middle) (room - tolerance) / 2 + tolerance else room;
    var end = line.end;
    while (width_between(text, line.first, end) > half) end -= 1;
    end = trimmed(text.bytes, line.first, end).end;
    if (!is_middle) return .{ .first = line.first, .end = end, .is_before = false };
    const left = @max(tolerance, room - width_between(text, line.first, end));
    var rest = line.first;
    while (width_between(text, rest, line.end) > left) rest += 1;
    while (rest < line.end and text.bytes[rest] == ' ') rest += 1;
    return .{
        .first = line.first,
        .end = end,
        .is_before = false,
        .rest = .{ .first = rest, .end = line.end },
    };
}

/// The ones that are seen.
pub fn lines_of(text: core.Text, width: f32) Lines {
    var lines = all_lines_of(text, width);
    const lines_max = if (text.marks) |marks| marks.lines_max else 0;
    if (lines_max > 0 and lines.count > lines_max) {
        lines.count = lines_max;
        lines.has_more = true;
    }
    return lines;
}

fn all_lines_of(text: core.Text, width: f32) Lines {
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
            const fits = line.width(text) <= limit + tolerance;
            // More spaces after a word that does not fit change nothing: they go with it.
            const is_same = best != null and trimmed(bytes, first, best.?).end == line.end;
            if (best == null or fits or is_same) best = @intCast(end);
            if (is_last) break;
        }
        const breaks_words = if (text.marks) |marks| marks.breaks_words else false;
        if (breaks_words) best = broken(text, first, best.?, limit + tolerance);
        lines.list[lines.count] = trimmed(bytes, first, best.?);
        lines.list[lines.count].next = best.?;
        lines.count += 1;
        first = best.?;
    }
    return lines;
}

/// Where a line ends that may be a word that is too wide: after as many of its letters as fit.
fn broken(text: core.Text, first: u32, whole: u32, room: f32) u32 {
    var end = trimmed(text.bytes, first, whole).end;
    if (width_between(text, first, end) <= room) return whole;
    while (end > first + 1 and width_between(text, first, end) > room) end -= 1;
    return if (end == trimmed(text.bytes, first, whole).end) whole else end;
}

fn trimmed(bytes: []const u8, first: u32, end: u32) Line {
    var last = end;
    while (last > first and (bytes[last - 1] == ' ' or bytes[last - 1] == '\n')) last -= 1;
    return .{ .first = first, .end = last };
}

pub fn widths(text: core.Text) layout.Range {
    var unlimited = text;
    unlimited.style.wraps = false;
    const size = text.style.size;
    const widest = widest_of(text, all_lines_of(unlimited, 0)) * size;
    if (!text.style.wraps) return .{
        .min = if (text.style.has_ellipsis) @min(widest, advance * size) else widest,
        .max = widest,
    };
    return .{ .min = widest_of(text, all_lines_of(text, 0)) * size, .max = widest };
}

fn widest_of(text: core.Text, lines: Lines) f32 {
    var widest: f32 = 0;
    for (lines.slice()) |line| widest = @max(widest, line.width(text));
    return widest;
}

pub fn height(text: core.Text, width: f32) f32 {
    const lines = lines_of(text, width);
    const keeps_line = if (text.marks) |marks| marks.keeps_line else false;
    const scales = if (text.bytes.len == 0 and keeps_line) 1 else scales_of(text, lines.slice());
    return scales * (text.style.line_height * text.style.size);
}

/// From the top of the text to where the letters of its first line stand.
pub fn first_baseline(text: core.Text, width: f32) f32 {
    const lines = lines_of(text, width);
    if (lines.count > 0) return place(text, &lines, 0, .{ 0, 0, width }).baseline;
    const size = text.style.size;
    const letters = (measures.ascent + measures.descent) * size;
    return (text.style.line_height * size - letters) / 2 + measures.ascent * size;
}

fn scales_of(text: core.Text, lines: []const Line) f32 {
    var total: f32 = 0;
    for (lines) |line| total += line.scale(text);
    return total;
}

fn height_of(text: core.Text, line: Line) f32 {
    return text.style.line_height * text.style.size * line.scale(text);
}

pub const Place = struct {
    x: f32,
    baseline: f32,
    top: f32,
    height: f32,
    /// The letters that are seen, and where the "…" goes before them or after them.
    first: u32,
    end: u32,
    ellipsis: ?f32 = null,
    /// The ones after it, when it is in the middle, and where they start.
    rest: struct { x: f32 = 0, first: u32 = 0, end: u32 = 0 } = .{},

    pub fn half(its: *const Place, index: u1) struct { x: f32, first: u32, end: u32 } {
        if (index == 0) return .{ .x = its.x, .first = its.first, .end = its.end };
        return .{ .x = its.rest.x, .first = its.rest.first, .end = its.rest.end };
    }
};

/// Where the first letter of a line goes, in a box that starts at `x` and `y`.
pub fn place(text: core.Text, lines: *const Lines, index: usize, box: [3]f32) Place {
    const size = text.style.size;
    const line = lines.list[index];
    const line_height = height_of(text, line);
    // How many usual lines there are above, and only then how tall they are: rounded in the same
    // way whether somebody goes line by line or passes over many of them.
    const top = box[1] + scales_of(text, lines.slice()[0..index]) *
        (text.style.line_height * text.style.size);
    const cut = cut_of(text, line, box[2], lines.has_more and index + 1 == lines.count);
    const seen: Line = if (cut) |its|
        .{ .first = its.first, .end = its.end }
    else
        .{ .first = line.first, .end = line.end };
    const is_before = if (cut) |its| its.is_before else false;
    const rest: Line = if (cut) |its| its.rest else .{ .first = 0, .end = 0 };
    const more: f32 = if (cut != null) advance else 0;
    const whole = seen.width(text) + more + rest.width(text);
    const free = box[2] - whole * size;
    const x = switch (text.style.alignment) {
        .start => box[0] + free * 0,
        .center => box[0] + free * 0.5,
        .end => box[0] + free * 1,
    };
    const largest = size * line.scale(text);
    const letters = (measures.ascent + measures.descent) * largest;
    return .{
        .x = if (is_before) x + advance * size else x,
        .baseline = top + (line_height - letters) / 2 + measures.ascent * largest,
        .top = top,
        .height = line_height,
        .first = seen.first,
        .end = seen.end,
        .ellipsis = if (cut == null)
            null
        else if (is_before) x else x + seen.width(text) * size,
        .rest = .{
            .x = x + (seen.width(text) + advance) * size,
            .first = rest.first,
            .end = rest.end,
        },
    };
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
