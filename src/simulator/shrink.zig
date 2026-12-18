//! Removes events, and then simplifies the ones left, while the failure stays the same.
//! Deterministic: the same input always gives the same result.

const std = @import("std");
const assert = @import("stdx").assert;

const attempts_max = 10_000;

/// `simpler` proposes the next simpler form of an event, or null when there is none. It must reach
/// null in a bounded number of steps. `still_fails` decides whether a candidate is good.
pub fn Shrinker(
    comptime Event: type,
    comptime Context: type,
    comptime simpler: fn (Event) ?Event,
    comptime still_fails: fn (Context, []const Event) anyerror!bool,
) type {
    return struct {
        const Self = @This();

        context: Context,
        events: []Event,
        scratch: []Event,
        count: u32,
        attempts: u32 = 0,

        /// Returns the part of `events` that is left, rewritten in place.
        pub fn shrink(context: Context, events: []Event, scratch: []Event) ![]Event {
            assert(events.len > 0);
            assert(scratch.len >= events.len);
            var shrinker: Self = .{
                .context = context,
                .events = events,
                .scratch = scratch,
                .count = @intCast(events.len),
            };
            // Each round that changes something uses attempts, which are limited.
            while (shrinker.attempts < attempts_max) {
                const removed = try shrinker.remove_chunks();
                const simplified = try shrinker.simplify_events();
                if (!removed and !simplified) break;
            }
            assert(shrinker.count > 0);
            return events[0..shrinker.count];
        }

        fn remove_chunks(shrinker: *Self) !bool {
            var removed_any = false;
            var chunk: u32 = @max(1, shrinker.count / 2);
            while (true) {
                const removed = try shrinker.remove_chunks_of(chunk);
                removed_any = removed_any or removed;
                if (shrinker.attempts >= attempts_max) return removed_any;
                if (removed) continue;
                if (chunk == 1) return removed_any;
                chunk /= 2;
            }
        }

        fn remove_chunks_of(shrinker: *Self, chunk: u32) !bool {
            assert(chunk > 0);
            var removed = false;
            var start: u32 = 0;
            while (start < shrinker.count and shrinker.attempts < attempts_max) {
                const end = @min(start + chunk, shrinker.count);
                const left = start + shrinker.count - end;
                @memcpy(shrinker.scratch[0..start], shrinker.events[0..start]);
                @memcpy(shrinker.scratch[start..left], shrinker.events[end..shrinker.count]);
                if (left > 0 and try shrinker.accept(left)) removed = true else start = end;
            }
            return removed;
        }

        fn simplify_events(shrinker: *Self) !bool {
            var simplified = false;
            for (0..shrinker.count) |index| {
                while (simpler(shrinker.events[index])) |event| {
                    if (shrinker.attempts >= attempts_max) return simplified;
                    const count = shrinker.count;
                    @memcpy(shrinker.scratch[0..count], shrinker.events[0..count]);
                    shrinker.scratch[index] = event;
                    if (!try shrinker.accept(shrinker.count)) break;
                    simplified = true;
                }
            }
            return simplified;
        }

        /// Keeps the candidate in `scratch` when it still fails.
        fn accept(shrinker: *Self, count: u32) !bool {
            shrinker.attempts += 1;
            const candidate = shrinker.scratch[0..count];
            if (!try still_fails(shrinker.context, candidate)) return false;
            @memcpy(shrinker.events[0..count], candidate);
            shrinker.count = count;
            return true;
        }
    };
}

test "shrink: keeps only the events that matter, in order and simplified" {
    const Check = struct {
        /// Fails when something above 2 comes before something above 6.
        fn still_fails(_: void, events: []const u8) anyerror!bool {
            for (events, 0..) |event, index| {
                if (event <= 2) continue;
                for (events[index + 1 ..]) |later| if (later > 6) return true;
            }
            return false;
        }

        fn simpler(event: u8) ?u8 {
            return if (event == 0) null else event - 1;
        }
    };
    var events = [_]u8{ 1, 2, 1, 3, 4, 5, 3, 6, 9, 8, 9, 7, 1 };
    var scratch: [events.len]u8 = undefined;
    const Subject = Shrinker(u8, void, Check.simpler, Check.still_fails);
    try std.testing.expectEqualSlices(u8, &.{ 3, 7 }, try Subject.shrink({}, &events, &scratch));
}
