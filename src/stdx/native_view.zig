//! Views of the system inside of a window: an `NSView` of a Mac, such as a page of the web or a
//! map (ADR 0131). gpuzi keeps their place, and the system draws them and gives them their input.

const std = @import("std");
const builtin = @import("builtin");
const objc = @import("objc.zig");
const assert = @import("assert.zig").assert;

/// How many an app has at the same time.
pub const native_views_max = 4;
pub const NativeViewIndex = std.math.IntFittingRange(0, native_views_max - 1);

/// Where one goes in its window, in units of the app from the corner at the top left.
pub const NativePlace = struct {
    /// X, y, width and height.
    bounds: [4]f32,
    /// Left, top, right and bottom of what may be seen of it.
    clip: [4]f32,

    /// X, y, width and height of what is seen. Null when that is nothing.
    pub fn seen(place: NativePlace) ?[4]f32 {
        const left = @max(place.bounds[0], place.clip[0]);
        const top = @max(place.bounds[1], place.clip[1]);
        const right = @min(place.bounds[0] + place.bounds[2], place.clip[2]);
        const bottom = @min(place.bounds[1] + place.bounds[3], place.clip[3]);
        if (right <= left or bottom <= top) return null;
        return .{ left, top, right - left, bottom - top };
    }
};

/// What a window shows of them after a frame.
pub const NativeViewShown = struct { object: *anyopaque, place: NativePlace };
/// One place for each. The ones that are not in the frame are null.
pub const NativeViewsShown = [native_views_max]?NativeViewShown;

/// Keeps the ones that the app gave.
pub const NativeViews = struct {
    objects: [native_views_max]?*anyopaque = @splat(null),

    pub fn show(views: *NativeViews, index: NativeViewIndex, object: ?*anyopaque) void {
        const before = views.objects[index];
        // First, because it may be the same one.
        if (builtin.os.tag == .macos) _ = objc.retain(@ptrCast(object));
        views.objects[index] = object;
        if (builtin.os.tag == .macos) objc.release(@ptrCast(before));
    }

    pub fn deinit(views: *NativeViews) void {
        for (0..native_views_max) |index| views.show(@intCast(index), null);
    }
};

test "native view: what is seen of one is inside of its box and of its clip" {
    const expect_equal = std.testing.expectEqual;
    var place: NativePlace = .{ .bounds = .{ 10, 20, 100, 50 }, .clip = .{ 0, 40, 60, 500 } };
    try expect_equal([4]f32{ 10, 40, 50, 30 }, place.seen().?);
    place.clip = .{ 0, 70, 60, 500 };
    try expect_equal(null, place.seen());
}
