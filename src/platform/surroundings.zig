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
    /// What was chosen in a menu that the system shows.
    menu: ?stdx.Action = null,
    /// What the system gave to open since the last ones that were delivered, which stay in
    /// `links_told`.
    links: [links_bytes_max]u8 = undefined,
    links_size: u32 = 0,
    links_told: [links_bytes_max]u8 = undefined,

    const links_bytes_max = 8 << 10;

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

    /// What was chosen last, if the app has not heard of another yet.
    pub fn set_menu(around: *Surroundings, action: stdx.Action) void {
        around.menu = action;
    }

    /// Those that do not fit are not opened. Only a person who chooses hundreds gets there.
    pub fn add_link(around: *Surroundings, link: []const u8) void {
        if (link.len == 0 or std.mem.findScalar(u8, link, 0) != null) return;
        const room = around.links[around.links_size..];
        if (link.len + 1 > room.len) return;
        @memcpy(room[0..link.len], link);
        room[link.len] = 0;
        around.links_size += @intCast(link.len + 1);
    }

    fn take(around: *Surroundings) ?DesktopNews {
        if (around.menu) |action| {
            around.menu = null;
            return .{ .menu = action };
        }
        if (around.links_size > 0) {
            const size = around.links_size;
            around.links_size = 0;
            @memcpy(around.links_told[0..size], around.links[0..size]);
            return .{ .links = around.links_told[0..size] };
        }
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

test "surroundings: the next news waits until the app heard the one before" {
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    queue.want(.{ .desktop = true });
    var around: Surroundings = .{};
    for ([_]u32{ 100, 200 }, 0..) |side, index| {
        around.set_display(index, .{ .size = .{ .width = side, .height = side } });
    }
    for ([_]u32{ 100, 200 }, 0..) |side, index| {
        // The second time in the same turn, the bytes of the first one are still to be read.
        for (0..2) |_| around.deliver(1, &queue);
        const news = queue.pop().?.event.desktop.display;
        try std.testing.expectEqual(index, news.number);
        try std.testing.expectEqual(side, stdx.Display.parse(news.told).?.size.width);
        try std.testing.expectEqual(null, queue.pop());
    }
}

test "surroundings: links that arrive together are told together, and a menu first" {
    const Sample = enum { open };
    var around: Surroundings = .{};
    around.add_link("notes://one");
    around.add_link("");
    around.add_link("file:///tmp/two");
    around.set_menu(.of(Sample.open));
    try std.testing.expectEqual(.open, around.take().?.menu.as(Sample).?);
    const links = around.take().?.links;
    around.add_link("notes://three");
    try std.testing.expectEqualStrings("notes://one\x00file:///tmp/two\x00", links);
    try std.testing.expectEqualStrings("notes://three\x00", around.take().?.links);
    // One that does not fit is not told by half.
    around.add_link(&@as([Surroundings.links_bytes_max]u8, @splat('a')));
    try std.testing.expectEqual(null, around.take());
}
