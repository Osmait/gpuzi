//! The images of a window that shows the ones of its own (ADR 0149): which one a frame draws in,
//! what it lacks of what is seen now, and which ones give their memory back while nobody draws. It
//! only keeps the books, so it is tested without a screen.
//!
//! Each image keeps what was drawn in it. So a frame only paints what changed since that image was
//! used, which is what changed in all the frames that went to the others too.

const std = @import("std");
const stdx = @import("stdx");
const Damage = @import("damage.zig").Damage;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const assert = stdx.assert;

/// One that is seen, one that the screen has not let go of yet, and one to draw in.
pub const images_max = 3;

pub const ImageBits = std.StaticBitSet(images_max);

pub const ImageSet = struct {
    images: [images_max]Image = @splat(.{}),
    /// The last one that was given to the screen. It stays there until the next one.
    shown: ?u32 = null,
    /// Frames in a row that found no image.
    refused_count: u32 = 0,
    /// How many times somebody tried to let the ones that are not seen rest, since the last frame.
    rest_count: u32 = 0,

    /// Frames ask about each millisecond. A screen takes much less to let go of an image, and one
    /// that never does must not stop the window.
    const refused_max = 200;
    /// Who asks does it ten times a second.
    const rest_max = 20;

    const Image = struct {
        state: enum { missing, ready, resting } = .missing,
        /// The frame that the graphics card draws in it.
        slot: ?u32 = null,
        behind: Damage = .everything,
    };

    pub const Choice = struct {
        index: u32,
        what: enum {
            /// It is there, and nobody uses it.
            use,
            /// It rests. Whoever wakes it up says with `lost_pixels` whether it is empty now.
            wake,
            /// It has to be created. The one that was there, if any, is only let go of: the screen
            /// may have it still.
            create,
        },
    };

    /// Where the next frame goes. `in_use` are those that the screen still has. Null when it has to
    /// wait for one of them.
    pub fn choose(set: *ImageSet, in_use: ImageBits) ?Choice {
        const choice = set.free_one(in_use) orelse {
            set.refused_count += 1;
            if (set.refused_count < refused_max) return null;
            const index = set.stuck_one() orelse return null;
            set.images[index] = .{};
            set.refused_count = 0;
            return .{ .index = index, .what = .create };
        };
        set.refused_count = 0;
        return choice;
    }

    fn free_one(set: *const ImageSet, in_use: ImageBits) ?Choice {
        // One that has its memory, then one that may have it, and only then another one.
        for ([_]@FieldType(Image, "state"){ .ready, .resting, .missing }) |state| {
            for (&set.images, 0..) |*image, place| {
                const index: u32 = @intCast(place);
                if (image.state != state or !set.is_free(index, in_use)) continue;
                return .{ .index = index, .what = switch (state) {
                    .ready => .use,
                    .resting => .wake,
                    .missing => .create,
                } };
            }
        }
        return null;
    }

    fn is_free(set: *const ImageSet, index: u32, in_use: ImageBits) bool {
        const image = &set.images[index];
        if (image.state == .missing) return true;
        return set.shown != index and image.slot == null and !in_use.isSet(index);
    }

    fn stuck_one(set: *const ImageSet) ?u32 {
        for (&set.images, 0..) |*image, place| {
            const index: u32 = @intCast(place);
            if (set.shown != index and image.slot == null) return index;
        }
        return null;
    }

    /// The memory of one that rested was used for something else.
    pub fn lost_pixels(set: *ImageSet, index: u32) void {
        set.images[index].behind = .everything;
    }

    /// A frame is drawn in it, and is what is seen next. `change` is what is different from the
    /// frame before, wherever that one was. Returns what has to be painted here.
    pub fn draw(set: *ImageSet, index: u32, slot: u32, change: Damage) Damage {
        assert(slot < frames_in_flight);
        assert(set.shown != index);
        const own = &set.images[index];
        assert(own.slot == null);
        for (&set.images) |*image| image.behind = image.behind.joined(change);
        const result = own.behind;
        own.* = .{ .state = .ready, .slot = slot, .behind = .nothing };
        set.shown = index;
        set.rest_count = 0;
        return result;
    }

    /// The graphics card finished the frame of a slot.
    pub fn rendered(set: *ImageSet, slot: u32) void {
        for (&set.images) |*image| if (image.slot == slot) {
            image.slot = null;
        };
    }

    /// Whether somebody has to come back to let one rest.
    pub fn is_restless(set: *const ImageSet) bool {
        if (set.rest_count >= rest_max) return false;
        for (&set.images, 0..) |*image, index| {
            if (image.state == .ready and set.shown != @as(u32, @intCast(index))) return true;
        }
        return false;
    }

    /// Nobody draws. Returns those whose memory may be used for something else from now on, until
    /// a frame needs them.
    pub fn rest(set: *ImageSet, in_use: ImageBits) ImageBits {
        var result: ImageBits = .empty;
        set.rest_count +|= 1;
        for (&set.images, 0..) |*image, place| {
            const index: u32 = @intCast(place);
            if (image.state != .ready or !set.is_free(index, in_use)) continue;
            image.state = .resting;
            result.set(index);
        }
        return result;
    }

    /// They have another size, or the device is gone. The screen keeps what it shows.
    pub fn forget_all(set: *ImageSet) void {
        set.* = .{};
    }
};

fn boxed(place: f32) Damage {
    return .{ .left = place, .top = place, .right = place + 1, .bottom = place + 1 };
}

test "image set: a still screen gives each image back, and two are enough" {
    var set: ImageSet = .{};
    for (0..20) |frame| {
        var in_use: ImageBits = .empty;
        if (set.shown) |shown| in_use.set(shown);
        const choice = set.choose(in_use).?;
        try std.testing.expectEqual(frame < 2, choice.what == .create);
        const slot: u32 = @intCast(frame % frames_in_flight);
        _ = set.draw(choice.index, slot, .nothing);
        set.rendered(slot);
    }
    try std.testing.expect(set.images[2].state == .missing);
}

test "image set: an image paints all that changed while the frames went to others" {
    var set: ImageSet = .{};
    var in_use: ImageBits = .empty;
    for (0..3) |index| {
        const choice = set.choose(in_use).?;
        try std.testing.expectEqual(index, choice.index);
        // Nothing was ever drawn in it.
        const whole = set.draw(choice.index, 0, boxed(@floatFromInt(index)));
        try std.testing.expectEqual(Damage.everything, whole);
        set.rendered(0);
        in_use.set(choice.index);
    }
    in_use.unset(0);
    // What the second and the third frame changed, and this one.
    const damage = set.draw(set.choose(in_use).?.index, 0, boxed(9));
    try std.testing.expectEqual(boxed(1).joined(boxed(2)).joined(boxed(9)), damage);
    set.rendered(0);
    in_use.set(0);
    in_use.unset(1);
    const next = set.draw(set.choose(in_use).?.index, 0, .nothing);
    try std.testing.expectEqual(boxed(2).joined(boxed(9)), next);
}

test "image set: no frame goes to what is seen, what is drawn or what the screen has" {
    var set: ImageSet = .{};
    _ = set.draw(set.choose(.empty).?.index, 0, .nothing);
    _ = set.draw(set.choose(.empty).?.index, 1, .nothing);
    set.rendered(0);
    var in_use: ImageBits = .empty;
    in_use.set(0);
    _ = set.draw(set.choose(in_use).?.index, 0, .nothing);
    try std.testing.expectEqual(2, set.shown);
    // The first one is on the screen, the second one is drawn, and the third one is the next.
    try std.testing.expectEqual(null, set.choose(in_use));
    set.rendered(1);
    try std.testing.expectEqual(1, set.choose(in_use).?.index);
}

test "image set: what is not seen rests, and is painted whole when its memory was taken" {
    var set: ImageSet = .{};
    for (0..2) |frame| {
        _ = set.draw(set.choose(.empty).?.index, @intCast(frame), .nothing);
    }
    try std.testing.expect(set.is_restless());
    // Both are still being drawn.
    try std.testing.expectEqual(0, set.rest(.empty).count());
    set.rendered(0);
    set.rendered(1);
    var in_use: ImageBits = .empty;
    in_use.set(0);
    try std.testing.expectEqual(0, set.rest(in_use).count());
    const resting = set.rest(.empty);
    try std.testing.expect(resting.isSet(0) and resting.count() == 1);
    try std.testing.expect(!set.is_restless());
    const choice = set.choose(.empty).?;
    try std.testing.expect(choice.what == .wake and choice.index == 0);
    set.lost_pixels(0);
    try std.testing.expectEqual(Damage.everything, set.draw(0, 0, .nothing));
}

test "image set: a screen that never gives an image back does not stop the window" {
    var set: ImageSet = .{};
    var shown_count: u32 = 0;
    for (0..1_000) |_| {
        const choice = set.choose(.full) orelse continue;
        try std.testing.expect(choice.what == .create);
        _ = set.draw(choice.index, 0, .nothing);
        set.rendered(0);
        shown_count += 1;
        // Nor does it wake up the app for ever to try again.
        for (0..ImageSet.rest_max) |_| _ = set.rest(.full);
        try std.testing.expect(!set.is_restless());
    }
    try std.testing.expect(shown_count > 5);
}
