//! Which commands of a slot can be sent again, and for what they were recorded (ADR 0076). Saying
//! the same to the driver in each frame cost more than writing what the frame shows.
//!
//! Only decides. `Renderer` records and sends, and has the commands themselves.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Size = @import("frame_schedule.zig").Size;
const assert = stdx.assert;

/// For each slot. As many as the images of a swapchain, so a window at rest records nothing.
pub const kept_max = 8;

/// All that the commands of a frame say and that may change. How many shapes there are is not
/// here: the GPU reads that from the memory of the frame.
pub const Said = struct {
    /// Handles of Vulkan. The one of an image is used again after the image is gone.
    image: u64,
    view: u64,
    size: Size,
    whole: Size,
    offset: [2]f32,
    background: scene.Color,
    /// Null when the image goes to the screen.
    copy_to: ?u64,
};

pub const KeptCommands = struct {
    said: [kept_max]?Said = @splat(null),
    /// When each one was last sent, to know which one to give up.
    sent: [kept_max]u64 = @splat(0),
    sent_count: u64 = 0,

    /// The commands to use for a frame. They are to be recorded when they do not say this yet.
    pub const Choice = struct { index: u32, is_recorded: bool };

    pub fn choose(kept: *const KeptCommands, wanted: Said) Choice {
        var oldest: u32 = 0;
        for (kept.said, 0..) |maybe, index| {
            const place: u32 = @intCast(index);
            if (maybe) |said| if (said.image == wanted.image) {
                // Of the same image, but perhaps of another size.
                return .{ .index = place, .is_recorded = std.meta.eql(said, wanted) };
            };
            if (kept.sent[place] < kept.sent[oldest]) oldest = place;
        }
        return .{ .index = oldest, .is_recorded = false };
    }

    /// Before recording, which may stop half way.
    pub fn start(kept: *KeptCommands, index: u32) void {
        kept.said[index] = null;
    }

    pub fn finish(kept: *KeptCommands, index: u32, said: Said) void {
        assert(kept.said[index] == null);
        kept.said[index] = said;
    }

    pub fn note_sent(kept: *KeptCommands, index: u32) void {
        assert(kept.said[index] != null);
        kept.sent_count += 1;
        kept.sent[index] = kept.sent_count;
    }

    /// The image is about to be destroyed. Another one may get its handle.
    pub fn forget_image(kept: *KeptCommands, image: u64) void {
        for (&kept.said, &kept.sent) |*maybe, *sent| {
            const said = maybe.* orelse continue;
            if (said.image != image) continue;
            maybe.* = null;
            sent.* = 0;
        }
    }
};

fn said_of(image: u64, width: u32) Said {
    const size: Size = .{ .width = width, .height = 1 };
    return .{
        .image = image,
        .view = image,
        .size = size,
        .whole = size,
        .offset = .{ 0, 0 },
        .background = .transparent,
        .copy_to = null,
    };
}

fn use(kept: *KeptCommands, said: Said) KeptCommands.Choice {
    const choice = kept.choose(said);
    if (!choice.is_recorded) {
        kept.start(choice.index);
        kept.finish(choice.index, said);
    }
    kept.note_sent(choice.index);
    return choice;
}

test "kept commands: exactly full, one too many, and the oldest one goes" {
    const expect = std.testing.expect;
    var kept: KeptCommands = .{};
    for (0..kept_max) |image| try expect(!use(&kept, said_of(image, 1)).is_recorded);
    for (0..kept_max) |image| try expect(use(&kept, said_of(image, 1)).is_recorded);
    // Image 0 was used longest ago.
    try expect(!use(&kept, said_of(kept_max, 1)).is_recorded);
    for (1..kept_max + 1) |image| try expect(use(&kept, said_of(image, 1)).is_recorded);
    try expect(!kept.choose(said_of(0, 1)).is_recorded);
}

test "kept commands: another size records again in the same place, and a stop keeps nothing" {
    const expect = std.testing.expect;
    var kept: KeptCommands = .{};
    const first = use(&kept, said_of(7, 1));
    const other = use(&kept, said_of(7, 2));
    try expect(!other.is_recorded);
    try std.testing.expectEqual(first.index, other.index);
    try expect(kept.choose(said_of(7, 2)).is_recorded);
    kept.start(other.index);
    try expect(!kept.choose(said_of(7, 2)).is_recorded);
}
