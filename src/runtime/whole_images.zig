//! The last size at which all that is seen of each image of a window was there. While the pieces of
//! another size are on their way, those of that one are stretched and take their place. So a photo
//! does not go away while a person pulls the edge of its window.
//!
//! The pieces are in the atlas, and may leave it at any time. Here is only what they are asked for
//! with.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

/// An image as it is painted, in pixels.
pub const Shown = struct {
    name: u32,
    /// What is seen of it.
    size: [2]u32,
    /// All of it. Only one that covers its box is larger than what is seen.
    whole: [2]u32,
    covers: bool,
    /// Of its corners, as they are asked for.
    radii: [4]f32,
    piece_side: u32,
    /// Of one that moves.
    frame: u16,

    fn area(shown: *const Shown) u64 {
        return @as(u64, shown.size[0]) * shown.size[1];
    }

    fn is_round(shown: *const Shown) bool {
        return @max(shown.radii[0], shown.radii[1], shown.radii[2], shown.radii[3]) > 0;
    }
};

/// Where the pixels of one size are in another one, along one side.
pub const Stretch = struct {
    from: f32,
    to: f32,
    /// How long all that was seen is now. Never less than `to`.
    length: f32,

    pub fn init(old: *const Shown, new: *const Shown, side: u1) Stretch {
        const from: f32 = @floatFromInt(old.size[side]);
        const to: f32 = @floatFromInt(new.size[side]);
        var length = to;
        // One that covers its box is cut, and keeps its shape as far as there is enough of it. But
        // its round corners are in the pieces, and have to stay in the corners.
        if (new.covers and !old.is_round() and !new.is_round()) {
            const old_whole: f32 = @floatFromInt(old.whole[side]);
            const new_whole: f32 = @floatFromInt(new.whole[side]);
            length = @max(to, from * new_whole / old_whole);
        }
        return .{ .from = from, .to = to, .length = length };
    }

    /// Whole, so that two pieces that touch still do.
    pub fn at(stretch: Stretch, place: u32) f32 {
        const from_middle = @as(f32, @floatFromInt(place)) - stretch.from / 2;
        return @round(from_middle * stretch.length / stretch.from + stretch.to / 2);
    }
};

pub const WholeImages = struct {
    /// Each image has one place, which it may lose to another one. That one then has no stand-in
    /// until it is whole again.
    entries: []Entry,

    const entries_max = 256;
    /// So many frames after it was used, a piece is free for sure.
    const stuck_max = gpu.frames_in_flight + 1;

    pub const Entry = struct {
        shown: Shown,
        is_used: bool = false,
        /// The last frame that was painted with it.
        frame: u64 = 0,
        /// The last frame in which another size of it was not whole.
        late_frame: u64 = 0,
        /// In how many frames in a row no piece of the new size found room.
        stuck_count: u32 = 0,
        /// Since the old pieces had to go for that, in how many frames nothing arrived either.
        freed_count: u32 = 0,

        /// The old pieces may take all the room that the new ones need. Then they have to go, and
        /// `find` does not give them any more.
        pub fn note_progress(entry: *Entry, has_progress: bool) void {
            assert(entry.stuck_count < stuck_max);
            entry.stuck_count = if (has_progress) 0 else entry.stuck_count + 1;
        }
    };

    pub fn init(
        allocator: std.mem.Allocator,
        shapes_max: u32,
    ) std.mem.Allocator.Error!WholeImages {
        const count = @max(1, @min(shapes_max, entries_max));
        const entries = try stdx.reserve(allocator, Entry, count);
        for (entries) |*entry| entry.is_used = false;
        return .{ .entries = entries };
    }

    pub fn deinit(images: *WholeImages, allocator: std.mem.Allocator) void {
        stdx.release(allocator, images.entries);
        images.* = undefined;
    }

    fn place_of(images: *WholeImages, name: u32) *Entry {
        return &images.entries[name % images.entries.len];
    }

    /// For an image that is not whole in this frame.
    pub fn find(images: *WholeImages, name: u32, frame: u64) ?*Entry {
        const entry = images.place_of(name);
        if (!entry.is_used or entry.shown.name != name) return null;
        // All that is seen of it was whole in the last frame, so there may be room now.
        if (entry.late_frame + 1 < frame) {
            entry.stuck_count = 0;
            entry.freed_count = 0;
        }
        entry.late_frame = frame;
        if (entry.stuck_count == stuck_max) return null;
        entry.frame = frame;
        return entry;
    }

    /// After `find` gave nothing: whether the room of the old pieces may still be on its way, since
    /// the GPU reads them until it ends.
    pub fn is_freeing(images: *WholeImages, name: u32) bool {
        const entry = images.place_of(name);
        if (!entry.is_used or entry.shown.name != name) return false;
        return entry.stuck_count == stuck_max and entry.freed_count < stuck_max;
    }

    pub fn note_freed(images: *WholeImages, name: u32, has_progress: bool) void {
        if (has_progress or !images.is_freeing(name)) return;
        images.place_of(name).freed_count += 1;
    }

    /// All that is seen of it was painted in this frame. When an image is in several places of a
    /// window, the largest one is remembered, because a small one has all its pieces at once.
    pub fn remember(images: *WholeImages, shown: *const Shown, frame: u64) void {
        assert(shown.area() > 0);
        const entry = images.place_of(shown.name);
        const is_same = entry.is_used and entry.shown.name == shown.name;
        const is_in_use = is_same and entry.frame + 1 >= frame;
        if (is_in_use and entry.shown.area() > shown.area()) return;
        if (!is_same) entry.* = .{ .shown = shown.*, .is_used = true };
        // A small one that is whole in each frame says nothing of a large one that finds no room.
        entry.shown = shown.*;
        entry.frame = frame;
    }
};

fn sample(name: u32, width: u32, height: u32) Shown {
    return .{
        .name = name,
        .size = .{ width, height },
        .whole = .{ width, height },
        .covers = false,
        .radii = @splat(0),
        .piece_side = 128,
        .frame = 0,
    };
}

test "whole images: the largest one is remembered while it is seen, and then the other one" {
    const allocator = std.testing.allocator;
    var images: WholeImages = try .init(allocator, 4);
    defer images.deinit(allocator);
    try std.testing.expectEqual(null, images.find(1, 1));
    images.remember(&sample(1, 100, 100), 1);
    images.remember(&sample(1, 900, 600), 1);
    images.remember(&sample(1, 100, 100), 2);
    try std.testing.expectEqual(900, images.find(1, 2).?.shown.size[0]);
    images.remember(&sample(1, 100, 100), 3);
    try std.testing.expectEqual(900, images.entries[1].shown.size[0]);
    // Two frames without the large one.
    images.remember(&sample(1, 100, 100), 4);
    try std.testing.expectEqual(100, images.find(1, 4).?.shown.size[0]);
    // Another image in the same place, and one that finds no room.
    try std.testing.expectEqual(null, images.find(5, 4));
    const entry = images.find(1, 5).?;
    for ([_]bool{ false, false, true, false, false }) |has| entry.note_progress(has);
    try std.testing.expect(images.find(1, 6) != null);
    entry.note_progress(false);
    try std.testing.expectEqual(null, images.find(1, 7));
    // Its room comes back in as many frames, and one that never finds it does not wait for ever.
    for (0..WholeImages.stuck_max) |_| {
        try std.testing.expect(images.is_freeing(1));
        images.note_freed(1, true);
        images.note_freed(1, false);
    }
    try std.testing.expect(!images.is_freeing(1));
    try std.testing.expect(!images.is_freeing(2));
    // A small one that is there in each frame does not bring it back, until the other one is whole.
    for (7..12) |frame| {
        images.remember(&sample(1, 100, 100), frame);
        images.remember(&sample(1, 80, 80), frame);
        try std.testing.expectEqual(null, images.find(1, frame));
    }
    images.remember(&sample(1, 100, 100), 12);
    try std.testing.expectEqual(100, images.find(1, 13).?.shown.size[0]);
}

test "whole images: one that is stretched fills its box, and one that covers it keeps its shape" {
    var old = sample(1, 100, 50);
    var new = sample(1, 151, 50);
    var stretch: Stretch = .init(&old, &new, 0);
    try std.testing.expectEqual(0, stretch.at(0));
    try std.testing.expectEqual(151, stretch.at(100));
    // Of a square, the box shows another part.
    old.covers = true;
    old.whole = .{ 100, 100 };
    new.covers = true;
    new.whole = .{ 151, 151 };
    stretch = .init(&old, &new, 1);
    try std.testing.expectEqual(75.5, stretch.length);
    try std.testing.expectEqual(-13, stretch.at(0));
    new.radii[2] = 1;
    stretch = .init(&old, &new, 1);
    try std.testing.expectEqual(0, stretch.at(0));
    try std.testing.expectEqual(50, stretch.at(50));
}
