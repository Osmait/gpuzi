//! What a window is about to show, and next to it what it shows already. Comparing them says which
//! part changes, and very often that nothing does (ADR 0150).

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Damage = @import("damage.zig").Damage;
const Glyphs = @import("glyphs.zig").Glyphs;
const assert = stdx.assert;

pub const ShownScene = struct {
    /// They take turns, so that nothing is copied.
    scenes: [2]scene.Scene,
    current: u1 = 0,
    /// What the other one had. Null when nobody knows what is on the screen.
    last: ?Shown = null,
    /// What the current one had when it was shown.
    now_shown: ?Shown = null,

    const Shown = struct {
        /// Of the window itself, without what floats in windows of its own.
        count: u32,
        background: scene.Color,
        /// A glyph that leaves the atlas gives its place to another one, and no shape says it.
        evicted_count: u64,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        primitives_max: u32,
    ) std.mem.Allocator.Error!ShownScene {
        var first: scene.Scene = try .init(allocator, primitives_max);
        errdefer first.deinit(allocator);
        return .{ .scenes = .{ first, try .init(allocator, primitives_max) } };
    }

    pub fn deinit(shown: *ShownScene, allocator: std.mem.Allocator) void {
        for (&shown.scenes) |*each| each.deinit(allocator);
        shown.* = undefined;
    }

    /// What the app draws on. It stays as it is until the next `start`.
    pub fn now(shown: *ShownScene) *scene.Scene {
        return &shown.scenes[shown.current];
    }

    /// What the app drew the last time.
    pub fn items(shown: *const ShownScene) []const scene.Primitive {
        return shown.scenes[shown.current].items();
    }

    /// Before each frame. One that was not shown leaves what is on the screen as it was.
    pub fn start(shown: *ShownScene) void {
        if (shown.now_shown) |some| {
            shown.last = some;
            shown.now_shown = null;
            shown.current +%= 1;
        }
        shown.now().clear();
    }

    /// Which part of the screen the first `count` shapes change.
    pub fn change(
        shown: *ShownScene,
        count: u32,
        background: scene.Color,
        glyphs: *const Glyphs,
    ) Damage {
        assert(shown.now_shown == null);
        const last = shown.last orelse return .everything;
        if (!std.meta.eql(last.background, background)) return .everything;
        if (last.evicted_count != glyphs.evicted_count()) return .everything;
        const before = shown.scenes[shown.current +% 1].items()[0..last.count];
        return .between(before, shown.items()[0..count], glyphs.videos != null);
    }

    /// The first `count` shapes are on their way to the screen.
    pub fn keep(
        shown: *ShownScene,
        count: u32,
        background: scene.Color,
        glyphs: *const Glyphs,
    ) void {
        assert(count <= shown.now().count);
        shown.now_shown = .{
            .count = count,
            .background = background,
            .evicted_count = glyphs.evicted_count(),
        };
    }

    /// The app has nothing new, so what it drew last is what is on the screen again.
    pub fn leave(shown: *ShownScene) void {
        assert(shown.now_shown == null);
        shown.now_shown = shown.last.?;
        shown.last = null;
        shown.current +%= 1;
    }

    /// A frame was lost, and with it perhaps what was on the screen.
    pub fn forget(shown: *ShownScene) void {
        shown.last = null;
        shown.now_shown = null;
    }
};

fn add_box(target: *scene.Scene, x: f32) !void {
    try target.add_rectangle(.{
        .bounds = .{ .x = x, .y = 0, .width = 10, .height = 10 },
        .color = .{ .red = 1, .green = 2, .blue = 3 },
    });
}

test "shown scene: a frame is compared with the last one that was shown, and not with the last" {
    const allocator = std.testing.allocator;
    var shown: ShownScene = try .init(allocator, 2);
    defer shown.deinit(allocator);
    var glyphs: Glyphs = try .init(allocator, .smallest);
    defer glyphs.deinit(allocator);
    shown.start();
    try add_box(shown.now(), 0);
    // Nobody knows what was there.
    try std.testing.expectEqual(Damage.everything, shown.change(1, .transparent, &glyphs));
    shown.keep(1, .transparent, &glyphs);
    // One that never reached the screen.
    shown.start();
    try add_box(shown.now(), 50);
    const moved = shown.change(1, .transparent, &glyphs);
    try std.testing.expect(moved.right >= 60 and moved.left <= 0);
    for (0..3) |_| {
        shown.start();
        try add_box(shown.now(), 0);
        try std.testing.expectEqual(Damage.nothing, shown.change(1, .transparent, &glyphs));
    }
    // The app may say so before it draws, also after it drew something else for nobody.
    for (0..3) |_| {
        shown.start();
        shown.leave();
        try std.testing.expectEqual(0, shown.items()[0].bounds[0]);
    }
    shown.start();
    try add_box(shown.now(), 0);
    const other: scene.Color = .{ .red = 9, .green = 9, .blue = 9 };
    try std.testing.expectEqual(Damage.everything, shown.change(1, other, &glyphs));
    shown.forget();
    try std.testing.expectEqual(Damage.everything, shown.change(1, .transparent, &glyphs));
}
