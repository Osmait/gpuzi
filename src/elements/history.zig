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

    pub const steps_max = 64;

    /// Enough for any change of a text of this size.
    pub fn init(
        allocator: std.mem.Allocator,
        text_size_max: u32,
    ) std.mem.Allocator.Error!History {
        const steps = try allocator.alloc(Step, steps_max);
        errdefer allocator.free(steps);
        return .{ .steps = steps, .bytes = try allocator.alloc(u8, text_size_max * 2) };
    }

    pub fn deinit(history: *History, allocator: std.mem.Allocator) void {
        allocator.free(history.bytes);
        allocator.free(history.steps);
        history.* = undefined;
    }

    /// Nothing that was done can be undone.
    pub fn clear(history: *History) void {
        history.* = .{ .steps = history.steps, .bytes = history.bytes };
    }

    /// What comes next is another step, also if it is right after.
    pub fn close(history: *History) void {
        history.is_open = false;
    }

    /// Before the text changes. Returns the room for the bytes that are inserted, which are copied
    /// there once they are known.
    pub fn add(history: *History, step: Step, removed: []const u8) []u8 {
        assert(removed.len == step.removed_size);
        // For a text that nobody wants to undo.
        if (history.steps.len == 0) return &.{};
        history.step_count = history.done_count;
        history.byte_count = history.done_bytes;
        const size = step.removed_size + step.inserted_size;
        assert(size > 0);
        assert(size <= history.bytes.len);
        if (history.byte_count + size <= history.bytes.len) {
            if (history.join(step, removed)) |room| return room;
        }
        while (history.step_count == history.steps.len or
            history.byte_count + size > history.bytes.len) history.forget_first();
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
        const kept = history.bytes[history.byte_count - last.removed_size ..];
        if (step.start + step.removed_size == last.start) {
            @memmove(kept[removed.len..][0..last.removed_size], kept[0..last.removed_size]);
            @memcpy(kept[0..removed.len], removed);
            last.start = step.start;
        } else if (step.start == last.start) {
            @memcpy(kept[last.removed_size..][0..removed.len], removed);
        } else return null;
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

    fn forget_first(history: *History) void {
        assert(history.step_count > 0);
        assert(history.step_count == history.done_count);
        const first = history.steps[0];
        const size = first.removed_size + first.inserted_size;
        const rest = history.bytes[size..history.byte_count];
        @memmove(history.bytes[0..rest.len], rest);
        @memmove(history.steps[0 .. history.step_count - 1], history.steps[1..history.step_count]);
        history.step_count -= 1;
        history.byte_count -= size;
        history.done_count = history.step_count;
        history.done_bytes = history.byte_count;
    }

    pub const Change = struct { step: Step, removed: []const u8, inserted: []const u8 };

    /// The last one that is done. Whoever asks puts `removed` where `inserted` is.
    pub fn undo(history: *History) ?Change {
        if (history.done_count == 0) return null;
        history.is_open = false;
        history.done_count -= 1;
        const step = history.steps[history.done_count];
        history.done_bytes -= step.removed_size + step.inserted_size;
        return history.change(step);
    }

    /// The last one that was undone. Whoever asks puts `inserted` where `removed` is.
    pub fn redo(history: *History) ?Change {
        if (history.done_count == history.step_count) return null;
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
