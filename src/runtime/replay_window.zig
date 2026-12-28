//! A window where everything happened already: each turn of the loop gets what the same turn of a
//! recording got, and its frame has the same luck.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const stdx = @import("stdx");
const Loaded = @import("recording.zig").Loaded;
const Reader = @import("recording.zig").Reader;

pub const ReplayWindow = struct {
    queue: *platform.EventQueue,
    target: *gpu.Recorder,
    turns: Reader,
    commit_count: u32 = 0,

    pub fn init(queue: *platform.EventQueue, target: *gpu.Recorder, loaded: Loaded) ReplayWindow {
        return .{ .queue = queue, .target = target, .turns = loaded.turns };
    }

    /// Nobody is asked about timers nor about other programs. What they did is in the recording.
    pub fn wait(window: *ReplayWindow, _: platform.Patience) !void {
        window.target.is_busy = false;
        window.target.trouble_count = 0;
        // It was read whole before, so there is nothing wrong in it.
        while (window.turns.next() catch unreachable) |step| switch (step) {
            .entry => |entry| window.queue.push_in(entry.time_ns, entry.window, entry.event),
            .turn_end => |shown| {
                window.target.is_busy = shown == .nothing;
                // One that has its image is sent, also when it changes nothing.
                window.target.is_image_early = shown != .same;
                window.target.trouble = .window_changes;
                window.target.trouble_count = @intFromBool(shown == .lost);
                return;
            },
        };
        window.queue.push(window.turns.time_last_ns, .quit_requested);
    }

    /// It is always seen.
    pub fn takes_frames(_: *const ReplayWindow, _: stdx.WindowIndex) bool {
        return true;
    }

    pub fn prepare_commit(window: *ReplayWindow, _: stdx.WindowIndex, _: platform.Size) !void {
        window.commit_count += 1;
    }

    pub fn commit(_: *ReplayWindow, _: stdx.WindowIndex) void {}

    /// What the input method answered is in the recording too.
    pub fn tell_writing(_: *ReplayWindow, _: ?platform.Writing) void {}

    pub fn tell_pointer(_: *ReplayWindow, _: stdx.PointerShape) void {}
};
