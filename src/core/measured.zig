//! A list whose rows have any height (ADR 0059). Only the rows that are described are measured, and
//! nothing is kept of the others. So its places are not counted from its first row, which nobody
//! knows how far is, but from some place that stays the same while the list exists.

const std = @import("std");
const layout = @import("layout");
const stdx = @import("stdx");
const assert = stdx.assert;

const none = std.math.maxInt(u32);

/// What a list does when it opens and when it grows.
pub const Stays = enum(u8) {
    at_its_start,
    /// As a chat: it opens at its end, and goes on there if that is what was seen.
    at_its_end,
};

/// Less than this is only what a layout rounds.
const rounding = 0.5;

/// What is described beyond what is asked for, because places are rounded on their way.
const rounded_most = 2;

/// How much a list that opens describes above its first row, at most. No screen is taller, and an
/// app may ask for any place.
const above_max = 4_096;

/// Rows are described in groups, so that most steps of a wheel describe nothing.
pub const group = 8;

/// A row that is seen, which does not move when what is around it changes.
pub const Anchor = struct {
    /// Counted from `numbered_from`, so it is the same row after others came before it.
    number: i64 = 0,
    top: f64 = 0,
    /// Null when its top is seen or is near. Otherwise it is so tall that it is all that is seen,
    /// and this is where it ends. If it shrinks to less than that, the same part of it is seen.
    covers_until: ?f64 = null,
};

/// Where somebody was in a list, to go back there when it opens again (ADR 0078).
pub const RowPlace = struct {
    /// The first row that is seen, counted from `numbered_from`.
    number: i64 = 0,
    /// How much of that row is above what is seen, in points. Less than zero right after a scroll,
    /// when the ones before it are seen too and nobody measured them yet.
    hidden: f64 = 0,
    /// Nothing is below what is seen. A list that stays at its end opens there again, with what
    /// came since.
    is_at_end: bool = false,

    /// An app may read it from a file. What could not be is as if nothing of the row was hidden.
    fn as_it_can_be(place: RowPlace) RowPlace {
        var result = place;
        // Also when it is not a number.
        if (!(@abs(place.hidden) <= layout.extent_max)) result.hidden = 0;
        return result;
    }
};

/// Where the list should be, when that is a place that was not measured.
pub const Aim = union(enum) {
    end,
    /// From 0 to 1. Of the rows that are not seen, this part is before the ones that are.
    part: f64,
    /// The row with this number is the first one or the last one that is seen.
    first: i64,
    last: i64,
    at: RowPlace,
};

/// What an app says of its list, and what follows from where it was.
pub const Own = struct {
    numbered_from: i64 = 0,
    stays: Stays = .at_its_start,
    anchor: ?Anchor = null,
    aim: ?Aim = null,
    opens_at: ?RowPlace = null,
};

pub const Asked = struct {
    count: u32,
    /// Lower rows are made as tall as this. The closer it is to the truth, the fewer rows are
    /// described in vain.
    least_height: f32,
    /// The number of the first row. An app that puts 50 rows before the others takes 50 away from
    /// it, and what is seen stays where it is.
    numbered_from: i64 = 0,
    stays: Stays = .at_its_start,
    /// Where it opens, from `Context.row_place` of the last time that it was seen. It counts only
    /// until the list is shown with rows, which may come long after it.
    opens_at: ?RowPlace = null,

    /// The closest one there is, if that one is not in the list any more.
    fn index_of(asked: Asked, number: i64) u32 {
        assert(asked.count > 0);
        return @intCast(std.math.clamp(number -| asked.numbered_from, 0, asked.count - 1));
    }

    /// Rows that take at least this much, and a little more for what is rounded.
    fn enough(asked: Asked, distance: f64) u32 {
        return whole(@ceil((distance + rounded_most) / asked.least_height));
    }
};

/// What is seen of a list.
pub const View = struct { offset: f64, height: f32 };

pub const Chosen = struct { first: u32, end: u32, own: Own };

/// The rows that the last layout measured, for a list where only the place changed since then.
pub const Here = struct { first: u32, end: u32 };

/// The rows as the last layout left them, one after the other from `first`.
pub const Block = struct {
    first: u32,
    end: u32,
    count: u32,
    child: u32,
    /// Of what is around them. They are inside of it.
    padding_top: f32,
    gap: f32,
    next_siblings: []const u32,
    rects: []const layout.Rect,

    const Row = struct {
        index: u32,
        /// From the start of the first one here.
        top: f64,
        bottom: f64,

        fn height(row: Row) f64 {
            return row.bottom - row.top;
        }
    };

    const Walk = struct {
        block: *const Block,
        index: u32,
        child: u32,

        fn next(walk: *Walk) ?Row {
            if (walk.index == walk.block.end) return null;
            const block = walk.block;
            if (walk.child == none) @panic("a list has fewer rows than it was asked for");
            const rect = block.rects[walk.child];
            const after = block.next_siblings[walk.child];
            defer walk.index += 1;
            defer walk.child = after;
            const is_last = walk.index + 1 == block.end;
            if (is_last and after != none) @panic("a list has more rows than it was asked for");
            // What separates two rows belongs to the first one.
            const bottom = if (!is_last and after != none)
                block.rects[after].y
            else
                rect.y + rect.height + if (block.end < block.count) block.gap else 0;
            const top = rect.y - block.padding_top;
            return .{
                .index = walk.index,
                .top = top,
                .bottom = @max(top, bottom - block.padding_top),
            };
        }
    };

    fn rows(block: *const Block) Walk {
        return .{ .block = block, .index = block.first, .child = block.child };
    }

    pub fn row_at(block: *const Block, index: u32) ?Row {
        if (index < block.first or index >= block.end) return null;
        var walk = block.rows();
        while (walk.next()) |row| if (row.index == index) return row;
        unreachable;
    }

    /// How many rows are before what is seen and how many after it, counting parts of a row.
    fn around(block: *const Block, from: f64, viewport: f64) [2]f64 {
        const to = from + viewport;
        var above: f64 = @floatFromInt(block.first);
        var below: f64 = @floatFromInt(block.count - block.end);
        var walk = block.rows();
        while (walk.next()) |row| {
            if (row.height() == 0) continue;
            above += std.math.clamp((from - row.top) / row.height(), 0, 1);
            below += std.math.clamp((row.bottom - to) / row.height(), 0, 1);
        }
        return .{ above, below };
    }

    /// How far from the first row here what is seen has to start for the bar to be there.
    fn place_of_part(block: *const Block, part: f64, height: f64, viewport: f64) f64 {
        var low: f64 = 0;
        var high = @max(0, height - viewport);
        for (0..halvings) |_| {
            const middle = (low + high) / 2;
            const above, const below = block.around(middle, viewport);
            if (above * (1 - part) < below * part) low = middle else high = middle;
        }
        return high;
    }
};

/// How many times to halve a distance to know it better than anybody can see.
const halvings = 40;

pub const Measured = struct {
    /// Null while it has no rows.
    anchor: ?Anchor = null,
    aim: ?Aim = null,
    /// A row that is to be seen, among the ones that the next description says. Only then does
    /// anybody know its number.
    wish: ?u32 = null,
    /// A list that nobody has seen yet is there, for the ones that open at their end.
    is_at_end: bool = true,
    has_opened: bool = false,
    /// Where the rows that are described start, and how much they take.
    block_top: f64 = 0,
    block_height: f64 = 0,
    /// Of the rows that were seen, to guess the others.
    mean: Mean = .{},
    /// For the bar, when not all the rows are described: where it is and how long, from 0 to 1.
    done: f64 = 0,
    seen: f64 = 1,

    /// The rows to describe. They cover `tallest` whatever their heights are, since none is lower
    /// than what the app said, and what is above them in the padding of the list. Nothing changes
    /// here: the description may be refused.
    pub fn choose(
        measured: *const Measured,
        asked: Asked,
        offset: f64,
        tallest: f32,
        padding_top: f32,
        here: ?Here,
    ) Chosen {
        const chosen = measured.choose_for(measured.aim, asked, offset, tallest, padding_top, here);
        const row = measured.wished(asked.count) orelse return chosen;
        // It is measured where it is, and the list moves as little as possible.
        if (row >= chosen.first and row < chosen.end) return chosen;
        // Nobody looked yet at whether all of them have a number.
        const number = asked.numbered_from +| row;
        const aim: Aim = if (row < chosen.first) .{ .first = number } else .{ .last = number };
        return measured.choose_for(aim, asked, offset, tallest, padding_top, here);
    }

    /// The last row, if there are not so many. Null while there are none.
    pub fn wished(measured: *const Measured, count: u32) ?u32 {
        const row = measured.wish orelse return null;
        return if (count == 0) null else @min(row, count - 1);
    }

    fn choose_for(
        measured: *const Measured,
        aim_first: ?Aim,
        asked: Asked,
        offset: f64,
        tallest: f32,
        padding_top: f32,
        here: ?Here,
    ) Chosen {
        assert(asked.least_height > 0);
        var own: Own = .{
            .numbered_from = asked.numbered_from,
            .stays = asked.stays,
            .anchor = measured.anchor,
            .aim = aim_first,
            .opens_at = asked.opens_at,
        };
        if (asked.count == 0) {
            own.anchor = null;
            own.aim = null;
            return .{ .first = 0, .end = 0, .own = own };
        }
        if (own.aim == null) own.aim = measured.own_aim(&own);
        const start: Anchor = .{ .number = asked.numbered_from, .top = offset };
        const known = own.anchor orelse start;
        // It may not be in the list any more. What is there now is seen instead.
        const anchor = if (known.number < asked.numbered_from) start else known;
        own.anchor = anchor;
        const is_gone = anchor.number -| asked.numbered_from >= asked.count;
        if (own.aim == null and is_gone) own.aim = .end;
        // What takes room from there on. A row that covers everything may be lower now, and what is
        // after it counts at once if a row is to be seen.
        const from = if (anchor.covers_until) |bottom|
            if (measured.wish == null) bottom else offset
        else
            anchor.top;
        const wanted: Wanted = if (own.aim) |aim| .of(aim, asked, tallest) else .{
            .row = asked.index_of(anchor.number),
            .above = @max(0, anchor.top - offset),
            .below = offset + tallest - from,
        };
        var first = wanted.row -| asked.enough(wanted.above + padding_top);
        var end = wanted.row +| 1 +| asked.enough(@max(0, wanted.below));
        if (here) |rows| if (own.aim == null and measured.knows(rows, wanted.row, anchor, offset)) {
            const above = measured.block_top + padding_top - offset;
            const below = offset + tallest - measured.block_top - measured.block_height;
            first = @max(first, rows.first -| asked.enough(@max(-rounded_most, above)));
            end = @min(end, rows.end +| asked.enough(@max(-rounded_most, below)));
            // It may be the next one, which is not among the ones that are here.
            end = @max(end, wanted.row +| 1);
        };
        // At one of its ends the list goes back to fill what is seen.
        const window = asked.enough(tallest);
        if (end >= asked.count) first = @min(first, asked.count -| window);
        if (first == 0) end = @max(end, window);
        first = first / group * group;
        end = @min(end, asked.count);
        end = @min(std.mem.alignForward(u64, end, group), asked.count);
        assert(first <= wanted.row and wanted.row < end);
        return .{ .first = first, .end = end, .own = own };
    }

    /// Whether the rows that are here go on from where they are, so that only what is before them
    /// and after them has to be guessed.
    fn knows(measured: *const Measured, rows: Here, row: u32, anchor: Anchor, offset: f64) bool {
        // One that is to be seen moves the list, and what is around it is seen too.
        if (measured.wish != null) return false;
        // All of them move when the list is before its first row.
        if (rows.first == 0 and offset < measured.block_top) return false;
        const is_next = row == rows.end and
            anchor.top == measured.block_top + measured.block_height;
        return is_next or (row >= rows.first and row < rows.end);
    }

    /// A row that has to be there, and how much around it.
    const Wanted = struct {
        row: u32,
        above: f64 = 0,
        below: f64,

        fn of(aim: Aim, asked: Asked, tallest: f32) Wanted {
            return switch (aim) {
                .end => .{ .row = asked.count - 1, .above = tallest, .below = tallest },
                .part => |part| .{
                    .row = row_of_part(part, asked.count).index,
                    .above = part * tallest,
                    .below = tallest,
                },
                .first => |number| .{ .row = asked.index_of(number), .below = tallest },
                // All of that row is here, however much of it is above.
                .at => |at| .{
                    .row = asked.index_of(at.number),
                    // It was read in a window that may have been taller than this one.
                    .above = std.math.clamp(-at.hidden, 0, @max(tallest, above_max)),
                    .below = tallest,
                },
                .last => |number| .{
                    .row = asked.index_of(number),
                    .above = tallest,
                    .below = tallest,
                },
            };
        }
    };

    /// What a list wants by itself: to open where it was left, or to stay at its end.
    fn own_aim(measured: *const Measured, own: *const Own) ?Aim {
        const is_for_end = own.stays == .at_its_end;
        if (!measured.has_opened) if (own.opens_at) |place_left| {
            return if (is_for_end and place_left.is_at_end) .end else .{
                .at = place_left.as_it_can_be(),
            };
        };
        return if (is_for_end and measured.is_at_end) .end else null;
    }

    /// The first row that is seen, for `Asked.opens_at`. Null without rows. After a jump that no
    /// layout has seen yet, it is where that goes, as well as it is known.
    pub fn place_seen(
        measured: *const Measured,
        block: *const Block,
        own: Own,
        offset: f64,
    ) ?RowPlace {
        if (block.count == 0) return null;
        const last = own.numbered_from + (block.count - 1);
        if (measured.aim) |aim| return switch (aim) {
            .end => .{ .number = last, .is_at_end = true },
            .part => |part| .{ .number = own.numbered_from + row_of_part(part, block.count).index },
            .first, .last => |number| .{ .number = number },
            .at => |at| at,
        };
        const from = offset - measured.block_top;
        var walk = block.rows();
        if (from >= 0) while (walk.next()) |row| if (row.bottom > from + rounding) return .{
            .number = own.numbered_from + row.index,
            .hidden = @max(0, from - row.top),
            .is_at_end = measured.is_at_end,
        };
        const anchor = measured.anchor orelse return null;
        return .{ .number = anchor.number, .hidden = offset - anchor.top };
    }

    /// After the layout: where the rows are now, which is where the anchor was or where the aim
    /// says. False when the aim is of rows that are not here.
    pub fn place(
        measured: *Measured,
        block: *const Block,
        own: Own,
        offset: f64,
        viewport: f32,
    ) bool {
        var height: f64 = 0;
        var walk = block.rows();
        while (walk.next()) |row| height = row.bottom;
        measured.block_height = height;
        const aim = measured.aim orelse measured.own_aim(&own);
        if (block.count == 0) {
            measured.block_top = offset;
        } else if (aim) |wanted| {
            const at = aimed(block, own, wanted, height, viewport) orelse return false;
            measured.block_top = offset - at;
            if (wanted == .at) measured.is_at_end = false;
        } else {
            const anchor = measured.anchor orelse return false;
            const index = anchor.number -| own.numbered_from;
            if (index < 0 or index >= block.count) return false;
            const row = block.row_at(@intCast(index)) orelse return false;
            measured.block_top = anchor.top - row.top;
            const is_all = offset + viewport <= anchor.top + row.height() + rounding;
            if (anchor.covers_until) |bottom| if (!is_all) {
                const part = (offset - anchor.top) / (bottom - anchor.top);
                measured.block_top = offset - row.top - part * row.height();
            };
        }
        measured.aim = null;
        // Rows that come later open where it was left, too.
        if (block.count > 0) measured.has_opened = true;
        return true;
    }

    /// How far from the first row here the top of what is seen should be.
    fn aimed(block: *const Block, own: Own, aim: Aim, height: f64, viewport: f32) ?f64 {
        switch (aim) {
            .end => return if (block.end == block.count) height - viewport else null,
            .part => |part| {
                if (block.row_at(row_of_part(part, block.count).index) == null) return null;
                return block.place_of_part(part, height, viewport);
            },
            .at => |at| {
                const row = block.row_at(row_numbered(block, own, at.number)) orelse return null;
                // Another one, if that one is gone.
                if (own.numbered_from + row.index != at.number) return row.top;
                return row.top + @min(at.hidden, row.height());
            },
            .first, .last => |number| {
                const row = block.row_at(row_numbered(block, own, number)) orelse return null;
                // If not all of it fits, its start is what matters.
                if (aim == .first or row.height() > viewport) return row.top;
                return row.bottom - viewport;
            },
        }
    }

    /// Once it is known where the list is: holds on to a row that is seen.
    pub fn hold(
        measured: *Measured,
        block: *const Block,
        numbered_from: i64,
        offset: f64,
        tallest: f32,
        viewport: f32,
    ) void {
        assert(measured.aim == null);
        if (measured.nearest(block, numbered_from, offset, tallest)) |anchor| {
            measured.anchor = anchor;
            return;
        }
        measured.anchor = null;
        const from = offset - measured.block_top;
        var held: ?Block.Row = null;
        var walk = block.rows();
        while (walk.next()) |row| {
            // The first one with its top in sight, or so near that nobody would tell: if the one
            // above it grows, it grows upwards.
            if (row.top >= from + viewport - rounding and held != null) break;
            held = row;
            if (row.top >= from - rounding) break;
        }
        const row = held orelse return;
        // One that ends where the window does also is, whatever was rounded.
        const is_all = row.top < from - rounding and row.bottom >= from + viewport - rounding;
        const is_last_here = row.index + 1 == block.end and block.end < block.count;
        if (row.top < from - rounding and !is_all and is_last_here) {
            // The next one is in sight, although it is not here.
            measured.anchor = .{
                .number = numbered_from + block.end,
                .top = measured.block_top + row.bottom,
            };
            return;
        }
        measured.anchor = .{
            .number = numbered_from + row.index,
            .top = measured.block_top + row.top,
            .covers_until = if (is_all) measured.block_top + row.bottom else null,
        };
    }

    /// For a place outside of the rows that are here. Up to one window further it is exact.
    /// Further than that nobody can tell, and the mean says which row is there.
    fn nearest(
        measured: *const Measured,
        block: *const Block,
        numbered_from: i64,
        offset: f64,
        tallest: f32,
    ) ?Anchor {
        if (block.count == 0) return null;
        const bottom = measured.block_top + measured.block_height;
        const mean = measured.mean.height();
        if (offset < measured.block_top) {
            const missing = measured.block_top - offset;
            // Nothing is before its first row.
            const is_start = block.first == 0;
            if (missing <= tallest and !is_start) return .{
                .number = numbered_from + block.first,
                .top = measured.block_top,
            };
            const row = if (is_start) 0 else block.first - 1 -| whole(missing / mean);
            return .{ .number = numbered_from + row, .top = offset };
        }
        if (offset >= bottom) {
            const missing = offset - bottom;
            const is_end = block.end == block.count;
            if (missing <= tallest and !is_end) return .{
                .number = numbered_from + block.end,
                .top = bottom,
            };
            const row = @min(block.end +| whole(missing / mean), block.count - 1);
            return .{ .number = numbered_from + row, .top = offset };
        }
        return null;
    }

    /// Goes where the aim says as if every row that is not here were as the mean, so that it can
    /// be moved from there before the next layout.
    fn guess(measured: *Measured, block: *const Block, own: Own, aim: Aim, view: View) void {
        assert(block.count > 0);
        const mean = measured.mean.height();
        const number, const top = switch (aim) {
            .end => .{ own.numbered_from + (block.count - 1), view.offset + view.height - mean },
            .part => |part| guessed: {
                const wanted = row_of_part(part, block.count);
                const top = view.offset + part * view.height - wanted.inside * mean;
                break :guessed .{ own.numbered_from + wanted.index, top };
            },
            .first => |number| .{ number, view.offset },
            .last => |number| .{ number, view.offset + view.height - mean },
            .at => |at| .{ at.number, view.offset - at.hidden },
        };
        const index = row_numbered(block, own, number);
        measured.block_top = if (block.row_at(index)) |row|
            top - row.top
        else if (index < block.first)
            top + mean * @as(f64, @floatFromInt(block.first - index))
        else
            top - measured.block_height - mean * @as(f64, @floatFromInt(index - block.end));
    }

    /// The rows that it will show may not be here, so the next layout says where they are.
    pub fn aim_at(measured: *Measured, block: *const Block, own: Own, aim: Aim, view: View) void {
        measured.guess(block, own, aim, view);
        measured.aim = aim;
        measured.is_at_end = false;
    }

    /// For the bar. It goes from one end to the other as the rows do, whatever their heights.
    /// True when it changed.
    pub fn tell(measured: *Measured, block: *const Block, view: View) bool {
        const above, const below = block.around(view.offset - measured.block_top, view.height);
        const done = if (above + below > 0) above / (above + below) else 0;
        const count: f64 = @floatFromInt(@max(1, block.count));
        const seen = @min(1, view.height / (measured.mean.height() * count));
        defer measured.done = done;
        defer measured.seen = seen;
        return done != measured.done or seen != measured.seen;
    }

    pub fn learn(measured: *Measured, block: *const Block, own: Own, least: f32, width: f32) void {
        const mean = &measured.mean;
        // Texts take other lines now.
        if (mean.width != width) mean.* = .{ .width = width };
        mean.least = least;
        var walk = block.rows();
        while (walk.next()) |row| {
            const number = own.numbered_from + row.index;
            if (number >= mean.first and number < mean.end) continue;
            mean.total += row.height();
            mean.count += 1;
        }
        mean.first = own.numbered_from + block.first;
        mean.end = own.numbered_from + block.end;
    }
};

fn row_numbered(block: *const Block, own: Own, number: i64) u32 {
    const asked: Asked = .{
        .count = block.count,
        .least_height = 1,
        .numbered_from = own.numbered_from,
    };
    return asked.index_of(number);
}

/// How tall a row is in the middle case.
const Mean = struct {
    total: f64 = 0,
    count: u64 = 0,
    least: f32 = 1,
    /// The numbers of the rows that were here the last time, which already count.
    first: i64 = 0,
    end: i64 = 0,
    width: f32 = 0,

    fn height(mean: *const Mean) f64 {
        if (mean.count == 0) return mean.least;
        return @max(mean.least, mean.total / @as(f64, @floatFromInt(mean.count)));
    }
};

fn row_of_part(part: f64, count: u32) struct { index: u32, inside: f64 } {
    assert(part >= 0 and part <= 1 and count > 0);
    const place = part * @as(f64, @floatFromInt(count));
    const index: u32 = @min(@as(u32, @intFromFloat(@floor(place))), count - 1);
    return .{ .index = index, .inside = place - @as(f64, @floatFromInt(index)) };
}

fn whole(amount: f64) u32 {
    return @intFromFloat(@min(@floor(amount), std.math.maxInt(u32) - 1));
}

test "measured: the row to see is described also where a step is lost in a number so large" {
    // One that was something else before may have been scrolled that far, and there adding the
    // height of the window changes nothing.
    const far = 1e20;
    const measured: Measured = .{
        .anchor = .{ .number = 32, .top = far },
        .block_top = far,
        .block_height = 600,
    };
    const asked: Asked = .{ .count = 1_000, .least_height = 10 };
    const chosen = measured.choose(asked, far, 300, 0, .{ .first = 0, .end = 32 });
    try std.testing.expect(chosen.first <= 32 and chosen.end > 32);
}

test "measured: the rows that are here say where others are only while they go on from them" {
    var measured: Measured = .{ .block_top = 100, .block_height = 50 };
    const inside: Anchor = .{ .top = 120 };
    const at_end: Anchor = .{ .top = 150 };
    const rows: Here = .{ .first = 4, .end = 7 };
    for ([_]u32{ 3, 4, 6, 7, 8 }, [_]bool{ false, true, true, false, false }) |row, expected| {
        try std.testing.expectEqual(expected, measured.knows(rows, row, inside, 110));
    }
    // The next one, when it starts where the last one ends.
    try std.testing.expect(measured.knows(rows, 7, at_end, 110));
    try std.testing.expect(!measured.knows(rows, 8, at_end, 110));
    try std.testing.expect(!measured.knows(rows, 3, at_end, 110));
    // Before its first row the whole list moves. Before one in the middle it does not.
    const all: Here = .{ .first = 0, .end = 3 };
    try std.testing.expect(measured.knows(all, 1, inside, 100));
    try std.testing.expect(!measured.knows(all, 1, inside, 99));
    try std.testing.expect(measured.knows(rows, 5, inside, 99));
    measured.wish = 5;
    try std.testing.expect(!measured.knows(rows, 5, inside, 110));
}

test "measured: until the next frame, the place of a list is where it goes" {
    // None of its rows is here.
    const block: Block = .{
        .first = 0,
        .end = 0,
        .count = 10,
        .child = none,
        .padding_top = 0,
        .gap = 0,
        .next_siblings = &.{},
        .rects = &.{},
    };
    const own: Own = .{ .numbered_from = -4 };
    var measured: Measured = .{};
    const cases = [_]struct { Aim, RowPlace }{
        .{ .end, .{ .number = 5, .is_at_end = true } },
        .{ .{ .part = 0 }, .{ .number = -4 } },
        .{ .{ .part = 0.35 }, .{ .number = -1 } },
        .{ .{ .part = 1 }, .{ .number = 5 } },
        .{ .{ .first = 2 }, .{ .number = 2 } },
        .{ .{ .last = 3 }, .{ .number = 3 } },
        .{ .{ .at = .{ .number = 1, .hidden = 7 } }, .{ .number = 1, .hidden = 7 } },
    };
    for (cases) |case| {
        measured.aim = case[0];
        try std.testing.expectEqual(case[1], measured.place_seen(&block, own, 0).?);
    }
}
