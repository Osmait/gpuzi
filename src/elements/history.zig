//! What was done to a text, to undo it and to do it again. It has a fixed size: when it is full
//! the oldest steps are forgotten.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Some bytes that were in one place, and the ones that are there instead.
pub const Step = struct {
    start: u32,
    removed_size: u32,
    inserted_size: u32,
    /// Where the cursor was before it, and the other end of what was selected.
    cursor: u32,
    anchor: u32,
    /// The same after it, when it is not the end of what was inserted.
    cursor_after: u32 = none,
    anchor_after: u32 = none,

    pub const none = std.math.maxInt(u32);
};

pub const History = struct {
    steps: []Step = &.{},
    /// For each step what it removed, and then what it inserted.
    bytes: []u8 = &.{},
    step_count: u32 = 0,
    byte_count: u32 = 0,
    /// The ones after these were undone, and can be done again.
    done_count: u32 = 0,
    done_bytes: u32 = 0,
    /// The next letter belongs to the same step as the last one.
    is_open: bool = false,
    /// What was erased backwards since the last step opened, at the end of `bytes`, so that each
    /// letter goes before the others without moving them. It is not in the step yet.
    back_size: u32 = 0,
    /// Which of its states it is in. Each change is another one, and a number is never used again.
    newest: u64 = 0,
    /// The state that the text is in. An older one when the text went back to what somebody kept of
    /// it: then nothing here is about it, unless it comes to the newest one again.
    revision: u64 = 0,
    /// How many bytes changed place to make room for others, for tests.
    moved_size: u64 = 0,

    pub const steps_max = 64;

    /// Enough for any change of a text of this size.
    pub fn init(
        allocator: std.mem.Allocator,
        text_size_max: u32,
    ) std.mem.Allocator.Error!History {
        const steps = try stdx.reserve(allocator, Step, steps_max);
        errdefer stdx.release(allocator, steps);
        return .{ .steps = steps, .bytes = try stdx.reserve(allocator, u8, text_size_max * 2) };
    }

    pub fn deinit(history: *History, allocator: std.mem.Allocator) void {
        stdx.release(allocator, history.bytes);
        stdx.release(allocator, history.steps);
        history.* = undefined;
    }

    /// Nothing that was done can be undone.
    pub fn clear(history: *History) void {
        const newest = @max(history.newest, history.revision) + 1;
        history.* = .{
            .steps = history.steps,
            .bytes = history.bytes,
            .newest = newest,
            .revision = newest,
        };
    }

    /// Before anything is done with the steps: those of another text are forgotten.
    fn settle(history: *History) void {
        if (history.revision != history.newest) history.clear();
    }

    fn count_change(history: *History) void {
        assert(history.revision == history.newest);
        history.newest += 1;
        history.revision = history.newest;
    }

    /// What comes next is another step, also if it is right after.
    pub fn close(history: *History) void {
        history.is_open = false;
        const size = history.back_size;
        if (size == 0) return;
        history.back_size = 0;
        assert(history.step_count > 0);
        assert(history.byte_count + size <= history.bytes.len);
        const last = &history.steps[history.step_count - 1];
        assert(last.inserted_size == 0);
        const kept = history.bytes[history.byte_count - last.removed_size ..];
        const after = last.removed_size;
        @memmove(kept[after..][0..size], history.bytes[history.bytes.len - size ..]);
        // What was erased backwards goes first, and there may be no more room to do it with.
        if (after > 0) std.mem.rotate(u8, kept[0 .. after + size], after);
        last.removed_size += size;
        history.byte_count += size;
        history.done_bytes = history.byte_count;
    }

    /// After a change that leaves something selected, or the cursor inside of it, for when it is
    /// done again.
    pub fn keep_selection(history: *History, cursor: u32, anchor: u32) void {
        assert(!history.is_open);
        // For a text that nobody wants to undo.
        if (history.done_count == 0) return;
        const last = &history.steps[history.done_count - 1];
        last.cursor_after = cursor;
        last.anchor_after = anchor;
    }

    /// Before the text changes. Returns the room for the bytes that are inserted, which are copied
    /// there once they are known.
    pub fn add(history: *History, step: Step, removed: []const u8) []u8 {
        assert(removed.len == step.removed_size);
        // For a text that nobody wants to undo.
        if (history.steps.len == 0) return &.{};
        history.settle();
        history.count_change();
        history.step_count = history.done_count;
        history.byte_count = history.done_bytes;
        const size = step.removed_size + step.inserted_size;
        assert(size > 0);
        assert(size <= history.bytes.len);
        if (history.byte_count + history.back_size + size <= history.bytes.len) {
            if (history.join(step, removed)) |room| return room;
        }
        history.close();
        history.forget_for(size);
        history.steps[history.step_count] = step;
        history.step_count += 1;
        const room = history.bytes[history.byte_count..][0..size];
        @memcpy(room[0..removed.len], removed);
        history.grow(size);
        return room[removed.len..];
    }

    /// Letters one after another are one step, and so are the ones that are erased one by one. Null
    /// for another step.
    fn join(history: *History, step: Step, removed: []const u8) ?[]u8 {
        if (!history.is_open or history.step_count == 0) return null;
        const last = &history.steps[history.step_count - 1];
        if (step.removed_size == 0) {
            if (step.start != last.start + last.inserted_size) return null;
            // Erasing and writing are two steps, unless the letter came instead of a selection.
            if (last.inserted_size == 0) return null;
            last.inserted_size += step.inserted_size;
            const room = history.bytes[history.byte_count..][0..step.inserted_size];
            history.grow(step.inserted_size);
            return room;
        }
        if (step.inserted_size > 0 or last.inserted_size > 0) return null;
        if (step.start + step.removed_size == last.start) {
            history.back_size += step.removed_size;
            const place = history.bytes.len - history.back_size;
            @memcpy(history.bytes[place..][0..removed.len], removed);
            last.start = step.start;
            return &.{};
        }
        if (step.start != last.start) return null;
        @memcpy(history.bytes[history.byte_count..][0..removed.len], removed);
        last.removed_size += step.removed_size;
        history.grow(step.removed_size);
        return &.{};
    }

    fn grow(history: *History, size: u32) void {
        history.byte_count += size;
        history.done_count = history.step_count;
        history.done_bytes = history.byte_count;
        history.is_open = true;
    }

    /// Makes room for one step more, of this size. What stays moves once, however many go.
    fn forget_for(history: *History, size_wanted: u32) void {
        assert(history.step_count == history.done_count);
        assert(size_wanted <= history.bytes.len);
        var count: u32 = 0;
        var size: u32 = 0;
        while (history.step_count - count == history.steps.len or
            history.byte_count - size + size_wanted > history.bytes.len) : (count += 1)
        {
            const step = history.steps[count];
            size += step.removed_size + step.inserted_size;
        }
        if (count == 0) return;
        const rest = history.bytes[size..history.byte_count];
        @memmove(history.bytes[0..rest.len], rest);
        history.moved_size += rest.len;
        const steps = history.steps[count..history.step_count];
        @memmove(history.steps[0..steps.len], steps);
        history.step_count -= count;
        history.byte_count -= size;
        history.done_count = history.step_count;
        history.done_bytes = history.byte_count;
    }

    pub const Change = struct { step: Step, removed: []const u8, inserted: []const u8 };

    /// The last one that is done. Whoever asks puts `removed` where `inserted` is.
    pub fn undo(history: *History) ?Change {
        history.settle();
        if (history.done_count == 0) return null;
        history.count_change();
        history.close();
        history.done_count -= 1;
        const step = history.steps[history.done_count];
        history.done_bytes -= step.removed_size + step.inserted_size;
        return history.change(step);
    }

    /// The last one that was undone. Whoever asks puts `inserted` where `removed` is.
    pub fn redo(history: *History) ?Change {
        history.settle();
        if (history.done_count == history.step_count) return null;
        history.count_change();
        history.is_open = false;
        const step = history.steps[history.done_count];
        const found = history.change(step);
        history.done_count += 1;
        history.done_bytes += step.removed_size + step.inserted_size;
        return found;
    }

    fn change(history: *const History, step: Step) Change {
        const bytes = history.bytes[history.done_bytes..];
        return .{
            .step = step,
            .removed = bytes[0..step.removed_size],
            .inserted = bytes[step.removed_size..][0..step.inserted_size],
        };
    }
};

const testing = std.testing;

/// Erases a piece of `written` and says it to `history`.
fn erase(history: *History, written: []u8, size: *u32, start: u32, count: u32) void {
    _ = history.add(.{
        .start = start,
        .removed_size = count,
        .inserted_size = 0,
        .cursor = start + count,
        .anchor = start + count,
    }, written[start..][0..count]);
    @memmove(written[start .. size.* - count], written[start + count .. size.*]);
    size.* -= count;
}

test "history: what is erased backwards and forwards is one step, whatever room is left" {
    const text = "0123456789abcdefghij";
    // With room for all of it twice, and with room for exactly what is erased.
    for ([_]usize{ 2 * text.len, text.len }) |room_size| {
        for (0..1 << 12) |seed| {
            var steps: [4]Step = undefined;
            var room: [2 * text.len]u8 = undefined;
            var history: History = .{ .steps = &steps, .bytes = room[0..room_size] };
            var written: [text.len]u8 = text.*;
            var size: u32 = text.len;
            var at: u32 = 10;
            for (0..12) |bit| {
                const is_back = seed >> @intCast(bit) & 1 == 0;
                const count: u32 = if (bit % 3 == 0) 2 else 1;
                if (is_back) {
                    if (at < count) continue;
                    at -= count;
                } else if (size - at < count) continue;
                erase(&history, &written, &size, at, count);
            }
            const change = history.undo().?;
            try testing.expectEqual(null, history.undo());
            try testing.expectEqual(at, change.step.start);
            try testing.expectEqual(text.len - size, change.step.removed_size);
            try testing.expectEqualStrings(text[at..][0..change.removed.len], change.removed);
        }
    }
}

test "history: a very long text is erased letter by letter as fast as it is written" {
    const size = 1 << 20;
    var history: History = try .init(testing.allocator, size);
    defer history.deinit(testing.allocator);
    var left: u32 = size;
    while (left > 0) : (left -= 1) _ = history.add(.{
        .start = left - 1,
        .removed_size = 1,
        .inserted_size = 0,
        .cursor = left,
        .anchor = left,
    }, &.{@truncate(left - 1)});
    const removed = history.undo().?.removed;
    try testing.expectEqual(size, removed.len);
    for (removed, 0..) |letter, index| try testing.expectEqual(@as(u8, @truncate(index)), letter);
}

test "history: what is forgotten goes at once, and the rest is undone and done again in order" {
    const size_max = 1 << 10;
    // How much room the last step needs says how many of the others go: none, some and all.
    for ([_]u32{ 1, size_max / 2, size_max, 2 * size_max - 40, 2 * size_max }) |wanted| {
        var history: History = try .init(testing.allocator, size_max);
        defer history.deinit(testing.allocator);
        const steps = History.steps_max;
        for (0..steps) |index| {
            const small = 1 + @as(u32, @intCast(index % 7));
            const size = if (index + 1 == steps) size_max else small;
            @memset(history.add(of_size(size), ""), @intCast(index));
            history.close();
        }
        const kept_before = history.byte_count;
        history.moved_size = 0;
        @memset(history.add(of_size(wanted), ""), 0xff);
        try testing.expect(history.moved_size <= kept_before);
        if (wanted == 2 * size_max) try testing.expectEqual(0, history.moved_size);
        try testing.expect(history.step_count < steps + 1);
        const count = history.step_count;
        try testing.expectEqual(0xff, history.undo().?.inserted[0]);
        for (1..count) |back| {
            const change = history.undo().?;
            for (change.inserted) |byte| try testing.expectEqual(steps - back, byte);
        }
        try testing.expectEqual(null, history.undo());
        for (1..count) |_| _ = history.redo().?;
        const last = history.redo().?;
        try testing.expectEqual(wanted, last.inserted.len);
        for (last.inserted) |byte| try testing.expectEqual(0xff, byte);
    }
}

fn of_size(size: u32) Step {
    return .{ .start = 0, .removed_size = 0, .inserted_size = size, .cursor = 0, .anchor = 0 };
}
