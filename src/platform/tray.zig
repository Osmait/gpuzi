//! What the app shows in the tray, and what is heard of it. The same on every system, which only
//! has to show it and to say what the person did. All its room is reserved at the start.
//!
//! Whoever shows it reads `shown`, says with `say_place` whether there is a tray, and with `press`
//! and `choose` what the person did.

const std = @import("std");
const stdx = @import("stdx");
const Item = stdx.AppMenuItem;
const TrayNews = stdx.TrayNews;
const assert = stdx.assert;

/// What the person did that the app has not heard yet. Nobody does more between two turns of the
/// loop, and what does not fit in an app that is stuck is let go.
const done_max = 8;

pub const TrayBooks = struct {
    entries: []Item,
    /// How many of them are in what is shown, whatever menu they are in.
    entry_count: u32 = 0,
    texts: []u8,
    pixels: []u8,
    /// What the app wants there, all of it in the room above. Null while it wants nothing.
    shown: ?stdx.Tray = null,
    /// Null until it is known.
    has_place: ?bool = null,
    place_is_news: bool = false,
    done: [done_max]TrayNews = undefined,
    done_count: u8 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        options: stdx.TrayOptions,
    ) error{OutOfMemory}!TrayBooks {
        assert(options.side_max >= 1 and options.side_max <= stdx.WindowIcon.side_max);
        const entries = try stdx.reserve(allocator, Item, options.entries_max);
        errdefer stdx.release(allocator, entries);
        const texts = try stdx.reserve(allocator, u8, options.text_bytes_max);
        errdefer stdx.release(allocator, texts);
        const side: usize = options.side_max;
        return .{
            .entries = entries,
            .texts = texts,
            .pixels = try stdx.reserve(allocator, u8, side * side * 4),
        };
    }

    pub fn deinit(books: *TrayBooks, allocator: std.mem.Allocator) void {
        stdx.release(allocator, books.pixels);
        stdx.release(allocator, books.texts);
        stdx.release(allocator, books.entries);
        books.* = undefined;
    }

    /// Keeps a copy. When it does not fit, what was there stays as it was. With null there is none
    /// any more, and nothing else is heard of it.
    pub fn fill(books: *TrayBooks, wanted: ?stdx.Tray) error{TrayFull}!void {
        const tray = wanted orelse {
            books.shown = null;
            books.entry_count = 0;
            books.has_place = null;
            books.place_is_news = false;
            books.done_count = 0;
            return;
        };
        // A picture that is not what it says is a mistake of the app.
        assert((stdx.WindowIcon{ .pixels = tray.picture }).is_right());
        const need = try measure(tray.menu);
        if (need.entries > books.entries.len) return error.TrayFull;
        if (need.bytes + tray.title.len > books.texts.len) return error.TrayFull;
        if (tray.picture.bytes.len > books.pixels.len) return error.TrayFull;
        books.shown = books.copy(tray);
    }

    fn copy(books: *TrayBooks, tray: stdx.Tray) stdx.Tray {
        var copied = tray;
        const pixels = books.pixels[0..tray.picture.bytes.len];
        @memcpy(pixels, tray.picture.bytes);
        copied.picture.bytes = pixels;
        @memcpy(books.texts[0..tray.title.len], tray.title);
        copied.title = books.texts[0..tray.title.len];
        var size = tray.title.len;
        var count = books.keep(0, tray.menu);
        copied.menu = books.entries[0..count];
        // The entries of a menu go after all that there is when it is found, so one walk finds
        // the ones inside of others too.
        var index: usize = 0;
        while (index < count) : (index += 1) switch (books.entries[index]) {
            .line => {},
            .system => unreachable,
            .action => |*action| action.title = books.keep_text(&size, action.title),
            .menu => |*menu| {
                menu.title = books.keep_text(&size, menu.title);
                const inside = books.keep(count, menu.items);
                menu.items = books.entries[count..][0..inside];
                count += inside;
            },
        };
        books.entry_count = @intCast(count);
        return copied;
    }

    /// Returns how many there were. The ones of the system are only in the menus of a Mac.
    fn keep(books: *TrayBooks, start: usize, items: []const Item) usize {
        var count: usize = 0;
        for (items) |item| {
            if (item == .system) continue;
            books.entries[start + count] = item;
            count += 1;
        }
        return count;
    }

    fn keep_text(books: *TrayBooks, size: *usize, text: [:0]const u8) [:0]const u8 {
        const room = books.texts[size.*..][0 .. text.len + 1];
        @memcpy(room, text[0 .. text.len + 1]);
        size.* += room.len;
        return room[0..text.len :0];
    }

    // What the desktop says.

    /// Whether there is a tray, and the icon is in it. The same again is no news.
    pub fn say_place(books: *TrayBooks, has_place: bool) void {
        assert(books.shown != null);
        if (books.has_place == has_place) return;
        books.has_place = has_place;
        books.place_is_news = true;
    }

    /// The person clicked on it.
    pub fn press(books: *TrayBooks) void {
        books.add(.of(.pressed));
    }

    /// The person chose an entry.
    pub fn choose(books: *TrayBooks, action: stdx.Action) void {
        books.add(.choice(action));
    }

    fn add(books: *TrayBooks, news: TrayNews) void {
        if (books.shown == null or books.done_count == done_max) return;
        books.done[books.done_count] = news;
        books.done_count += 1;
    }

    // What the app hears.

    pub fn next(books: *const TrayBooks) ?TrayNews {
        if (books.place_is_news) return .of(if (books.has_place.?) .shown else .missing);
        return if (books.done_count > 0) books.done[0] else null;
    }

    /// The app is about to hear this. False for what is old, and for what makes no sense in a
    /// script: a choice that the menu does not offer, or anything without an icon.
    pub fn hears(books: *TrayBooks, news: TrayNews, is_scripted: bool) bool {
        if (books.shown == null) return false;
        switch (news.what) {
            .shown, .missing => {
                // It was said of an icon that was taken away. Nobody knows yet about this one.
                if (books.has_place == null and !is_scripted) return false;
                const has_place = news.what == .shown;
                if (is_scripted) books.has_place = has_place;
                // It may have changed again since.
                if (books.has_place == has_place) books.place_is_news = false;
                return true;
            },
            .pressed, .chosen => {},
        }
        if (is_scripted) {
            if (books.has_place != true) return false;
            return news.what == .pressed or books.offers(news);
        }
        if (books.done_count == 0) return false;
        books.done_count -= 1;
        std.mem.copyForwards(TrayNews, &books.done, books.done[1..]);
        return true;
    }

    /// What is shown, the entries of a menu after the menu itself.
    pub fn shown_entries(books: *const TrayBooks) []const Item {
        return books.entries[0..books.entry_count];
    }

    fn offers(books: *const TrayBooks, news: TrayNews) bool {
        for (books.shown_entries()) |entry| switch (entry) {
            .line, .system, .menu => {},
            .action => |action| {
                if (!action.is_disabled and news == TrayNews.choice(action.action)) return true;
            },
        };
        return false;
    }
};

const Need = struct { entries: u64 = 0, bytes: u64 = 0 };

/// Nothing is written before it is known that all of it fits.
fn measure(items: []const Item) error{TrayFull}!Need {
    var need: Need = .{};
    var levels: [stdx.menu_depth_max][]const Item = undefined;
    levels[0] = items;
    var depth: usize = 1;
    while (depth > 0) {
        const level = &levels[depth - 1];
        if (level.len == 0) {
            depth -= 1;
            continue;
        }
        const item = &level.*[0];
        level.* = level.*[1..];
        switch (item.*) {
            .system => continue,
            .line => {},
            .action => |action| need.bytes += action.title.len + 1,
            .menu => |menu| {
                if (depth == levels.len) return error.TrayFull;
                need.bytes += menu.title.len + 1;
                levels[depth] = menu.items;
                depth += 1;
            },
        }
        need.entries += 1;
    }
    return need;
}

const Entry = enum { show, sound, quit };
const pixel = [4]u8{ 1, 2, 3, 4 };
const sample: stdx.Tray = .{
    .title = "Notes",
    .picture = .{ .side = 1, .bytes = &pixel },
    .menu = &.{
        .of("Show", Entry.show),
        .{ .menu = .{ .title = "More", .items = &.{
            .{ .system = .{ .title = "About", .does = .about } },
            .{ .action = .{
                .title = "Sound",
                .action = .of(Entry.sound),
                .is_checked = true,
                .is_disabled = true,
            } },
        } } },
        .line,
        .of("Quit", Entry.quit),
    },
};

test "tray: it keeps its own copy, also of the menus inside of others" {
    const allocator = std.testing.allocator;
    // Not one byte nor one entry more than what it takes.
    var books: TrayBooks = try .init(allocator, .{
        .entries_max = 5,
        .text_bytes_max = "Notes".len + "Show_More_Sound_Quit_".len,
        .side_max = 1,
    });
    defer books.deinit(allocator);
    var title = "Notes".*;
    var pixels = pixel;
    var tray = sample;
    tray.title = &title;
    tray.picture.bytes = &pixels;
    try books.fill(tray);
    @memset(&title, 'x');
    @memset(&pixels, 0);
    const shown = books.shown.?;
    try std.testing.expectEqualStrings("Notes", shown.title);
    try std.testing.expectEqualSlices(u8, &pixel, shown.picture.bytes);
    try std.testing.expectEqual(4, shown.menu.len);
    try std.testing.expectEqualStrings("Quit", shown.menu[3].action.title);
    try std.testing.expectEqual(.line, std.meta.activeTag(shown.menu[2]));
    // What only a Mac does is not there on any of them.
    const more = shown.menu[1].menu;
    try std.testing.expectEqual(1, more.items.len);
    try std.testing.expectEqualStrings("Sound", more.items[0].action.title);
    try std.testing.expect(more.items[0].action.is_checked and more.items[0].action.is_disabled);
}

test "tray: what does not fit changes nothing" {
    const allocator = std.testing.allocator;
    var books: TrayBooks = try .init(allocator, .{
        .entries_max = 5,
        .text_bytes_max = "Notes".len + "Show_More_Sound_Quit_".len,
        .side_max = 1,
    });
    defer books.deinit(allocator);
    try books.fill(sample);
    var other = sample;
    other.title = "Notes!";
    try std.testing.expectError(error.TrayFull, books.fill(other));
    other = sample;
    const lines: [6]Item = @splat(.line);
    other.menu = &lines;
    try std.testing.expectError(error.TrayFull, books.fill(other));
    other = sample;
    const larger: [4][4]u8 = @splat(pixel);
    other.picture = .{ .side = 2, .bytes = std.mem.asBytes(&larger) };
    try std.testing.expectError(error.TrayFull, books.fill(other));
    try std.testing.expectEqualStrings("Notes", books.shown.?.title);
    try std.testing.expectEqualStrings("Show", books.shown.?.menu[0].action.title);
    // As deep as the menus of the bar, and no more.
    var levels: [stdx.menu_depth_max][1]Item = undefined;
    levels[0][0] = .line;
    for (levels[1..], levels[0 .. levels.len - 1]) |*level, *inside| {
        level[0] = .{ .menu = .{ .title = "", .items = inside } };
    }
    try std.testing.expectEqual(levels.len, (try measure(&levels[levels.len - 1])).entries);
    const one_more = [_]Item{.{ .menu = .{ .title = "", .items = &levels[levels.len - 1] } }};
    try std.testing.expectError(error.TrayFull, measure(&one_more));
}

test "tray: what the person did waits in its order, after whether there is a tray" {
    const allocator = std.testing.allocator;
    var books: TrayBooks = try .init(allocator, .{});
    defer books.deinit(allocator);
    // Nobody can press what is not there.
    books.press();
    try std.testing.expectEqual(null, books.next());
    try books.fill(sample);
    books.press();
    books.choose(.of(Entry.quit));
    books.say_place(true);
    for ([_]TrayNews{ .of(.shown), .of(.pressed), .choice(.of(Entry.quit)) }) |expected| {
        try std.testing.expectEqual(expected, books.next().?);
        try std.testing.expect(books.hears(expected, false));
    }
    try std.testing.expectEqual(null, books.next());
    // The same again is no news, and it may go away and come back.
    books.say_place(true);
    try std.testing.expectEqual(null, books.next());
    books.say_place(false);
    try std.testing.expectEqual(TrayNews.of(.missing), books.next().?);
    // It came back before the app heard the last one, which is still told what is so now.
    const old = books.next().?;
    books.say_place(true);
    try std.testing.expect(books.hears(old, false));
    try std.testing.expectEqual(TrayNews.of(.shown), books.next().?);
    // An app that is stuck loses the last ones, and not its memory.
    for (0..2 * done_max) |_| books.press();
    try std.testing.expectEqual(done_max, books.done_count);
    // Nothing is heard of one that is gone, nor of what was done there.
    try books.fill(null);
    try std.testing.expectEqual(null, books.next());
    try std.testing.expect(!books.hears(.of(.pressed), false));
    try books.fill(sample);
    try std.testing.expect(!books.hears(.of(.pressed), false));
}

test "tray: whether the last icon was seen is not told of the next one" {
    const allocator = std.testing.allocator;
    var books: TrayBooks = try .init(allocator, .{});
    defer books.deinit(allocator);
    try books.fill(sample);
    books.say_place(true);
    const waits = books.next().?;
    try books.fill(null);
    try books.fill(sample);
    try std.testing.expect(!books.hears(waits, false));
    books.say_place(false);
    try std.testing.expect(books.hears(books.next().?, false));
    try std.testing.expectEqual(null, books.next());
}

test "tray: a script only does what the person could" {
    const allocator = std.testing.allocator;
    var books: TrayBooks = try .init(allocator, .{});
    defer books.deinit(allocator);
    try std.testing.expect(!books.hears(.of(.shown), true));
    try books.fill(sample);
    try std.testing.expect(!books.hears(.of(.pressed), true));
    try std.testing.expect(books.hears(.of(.missing), true));
    try std.testing.expect(!books.hears(.choice(.of(Entry.quit)), true));
    try std.testing.expect(books.hears(.of(.shown), true));
    try std.testing.expect(books.hears(.of(.pressed), true));
    try std.testing.expect(books.hears(.choice(.of(Entry.quit)), true));
    // This one is gray, and the other enum is not in the menu.
    try std.testing.expect(!books.hears(.choice(.of(Entry.sound)), true));
    try std.testing.expect(!books.hears(.choice(.of(enum { show }.show)), true));
    var other = sample;
    other.menu = &.{.{ .menu = .{ .title = "More", .items = &.{.of("Sound", Entry.sound)} } }};
    try books.fill(other);
    try std.testing.expect(books.hears(.choice(.of(Entry.sound)), true));
}
