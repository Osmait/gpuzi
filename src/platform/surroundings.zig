//! What is around the windows of the app: the screens of the computer, and the layout that the
//! keyboard writes with (ADR 0110). The app hears it as news of the desktop, one at a time.

const std = @import("std");
const stdx = @import("stdx");
const DesktopNews = @import("desktop.zig").DesktopNews;
const EventQueue = @import("event.zig").EventQueue;
const displays_max = stdx.displays_max;
const assert = stdx.assert;

pub const Surroundings = struct {
    layout: stdx.ShortName = .{},
    layout_is_news: bool = false,
    displays: [displays_max]?stdx.Display = @splat(null),
    displays_are_news: [displays_max]bool = @splat(false),
    /// What the last one that was delivered says.
    told: [stdx.Display.bytes_max]u8 = undefined,

    pub fn set_layout(around: *Surroundings, name: []const u8) void {
        const layout: stdx.ShortName = .of(name);
        if (std.meta.eql(layout, around.layout)) return;
        around.layout = layout;
        around.layout_is_news = true;
    }

    /// Null when that screen is not there any more.
    pub fn set_display(around: *Surroundings, index: usize, display: ?stdx.Display) void {
        assert(index < displays_max);
        if (std.meta.eql(display, around.displays[index])) return;
        around.displays[index] = display;
        around.displays_are_news[index] = true;
    }

    /// One at a time, and in the place of the ones of `Desktop`: the next one waits here until the
    /// app heard it.
    pub fn deliver(around: *Surroundings, time_ns: u64, queue: *EventQueue) void {
        if (!queue.wanted.desktop or queue.has_desktop()) return;
        queue.push(time_ns, .{ .desktop = around.take() orelse return });
    }

    fn take(around: *Surroundings) ?DesktopNews {
        if (around.layout_is_news) {
            around.layout_is_news = false;
            const name = around.layout.slice();
            @memcpy(around.told[0..name.len], name);
            return .{ .keyboard_layout = around.told[0..name.len] };
        }
        const index = std.mem.findScalar(bool, &around.displays_are_news, true) orelse return null;
        around.displays_are_news[index] = false;
        const told = if (around.displays[index]) |*display| display.write(&around.told) else "";
        return .{ .display = .{ .number = @intCast(index), .told = told } };
    }
};

test "surroundings: only what changed is told, one at a time" {
    var around: Surroundings = .{};
    try std.testing.expectEqual(null, around.take());
    around.set_layout("English (US)");
    around.set_display(2, .{ .size = .{ .width = 1920, .height = 1080 } });
    try std.testing.expectEqualStrings("English (US)", around.take().?.keyboard_layout);
    const news = around.take().?.display;
    try std.testing.expectEqual(2, news.number);
    const now = stdx.Display.parse(news.told).?;
    try std.testing.expectEqual(1080, now.size.height);
    try std.testing.expectEqual(null, around.take());
    around.set_layout("English (US)");
    around.set_display(2, now);
    try std.testing.expectEqual(null, around.take());
    around.set_display(2, null);
    try std.testing.expectEqualStrings("", around.take().?.display.told);
}
