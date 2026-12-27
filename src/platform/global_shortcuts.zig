//! The shortcuts that the app wants to hear in any app, and what is heard of them. The same on
//! every system, which only has to ask for them. All their room is reserved at the start.
//!
//! Whoever asks for them reads `asked`, answers each one with `answer`, also when the person
//! changes it later, and says with `press` that somebody pressed it.

const std = @import("std");
const stdx = @import("stdx");
const GlobalShortcut = stdx.GlobalShortcut;
const GlobalShortcutNews = stdx.GlobalShortcutNews;
const assert = stdx.assert;

pub const ShortcutBooks = struct {
    /// Its texts are in `kept`.
    all: []GlobalShortcut,
    kept: []Kept,
    count: u8 = 0,

    pub const News = struct { news: GlobalShortcutNews, keys: []const u8 = "" };

    const Kept = struct {
        name: [GlobalShortcut.name_max]u8 = undefined,
        description: stdx.WindowTitle = .{},
        /// Null until it is known.
        state: ?GlobalShortcutNews.What = null,
        state_is_news: bool = false,
        /// As the desktop writes them, when it is ready.
        keys: stdx.WindowTitle = .{},
        /// How many times it was pressed that the app has not heard yet.
        presses: u8 = 0,
    };

    pub fn init(allocator: std.mem.Allocator, count_max: u8) error{OutOfMemory}!ShortcutBooks {
        assert(count_max <= GlobalShortcut.count_max);
        const all = try stdx.reserve(allocator, GlobalShortcut, count_max);
        errdefer stdx.release(allocator, all);
        return .{ .all = all, .kept = try stdx.reserve(allocator, Kept, count_max) };
    }

    pub fn deinit(books: *ShortcutBooks, allocator: std.mem.Allocator) void {
        stdx.release(allocator, books.kept);
        stdx.release(allocator, books.all);
        books.* = undefined;
    }

    /// These, instead of the ones that there were, of which nothing else is heard. When they are
    /// too many, the ones that there were stay.
    pub fn fill(
        books: *ShortcutBooks,
        wanted: []const GlobalShortcut,
    ) error{ShortcutsFull}!void {
        if (wanted.len > books.all.len) return error.ShortcutsFull;
        for (wanted, 0..) |*one, index| {
            assert(one.name.len >= 1 and one.name.len <= GlobalShortcut.name_max);
            // Nobody could tell which one was pressed.
            for (wanted[0..index]) |*other| {
                assert(!std.mem.eql(u8, one.name, other.name));
                assert(!std.meta.eql(one.action, other.action));
            }
        }
        for (books.all[0..wanted.len], books.kept[0..wanted.len], wanted) |*one, *kept, given| {
            kept.* = .{ .description = .of(given.description) };
            const name = kept.name[0..given.name.len];
            @memcpy(name, given.name);
            one.* = given;
            one.name = name;
            one.description = kept.description.slice();
        }
        books.count = @intCast(wanted.len);
    }

    /// What the app asked for last.
    pub fn asked(books: *const ShortcutBooks) []const GlobalShortcut {
        return books.all[0..books.count];
    }

    // What the desktop says.

    /// It is heard, with these keys, or it is not. The same again is no news.
    pub fn answer(
        books: *ShortcutBooks,
        index: usize,
        state: GlobalShortcutNews.What,
        keys: []const u8,
    ) void {
        assert(state != .pressed);
        assert(keys.len == 0 or state == .ready);
        const kept = &books.kept[0..books.count][index];
        const written: stdx.WindowTitle = .of(keys);
        const is_same = std.mem.eql(u8, written.slice(), kept.keys.slice());
        if (kept.state == state and is_same) return;
        kept.state = state;
        kept.keys = written;
        kept.state_is_news = true;
    }

    pub fn answer_all(books: *ShortcutBooks, state: GlobalShortcutNews.What) void {
        for (0..books.count) |index| books.answer(index, state, "");
    }

    pub fn is_ready(books: *const ShortcutBooks, index: usize) bool {
        return books.kept[0..books.count][index].state == .ready;
    }

    /// Somebody pressed it, whatever app has the focus.
    pub fn press(books: *ShortcutBooks, index: usize) void {
        const kept = &books.kept[0..books.count][index];
        kept.presses +|= 1;
    }

    // What the app hears.

    pub fn next(books: *const ShortcutBooks) ?News {
        for (books.asked(), books.kept[0..books.count]) |one, *kept| {
            if (kept.state_is_news) return .{
                .news = .of(kept.state.?, one.action),
                .keys = kept.keys.slice(),
            };
            if (kept.presses > 0) return .{ .news = .of(.pressed, one.action) };
        }
        return null;
    }

    /// The app is about to hear this. False for what is old, and for what makes no sense in a
    /// script: one that nobody asked for, or a press of one that is not heard.
    pub fn hears(books: *ShortcutBooks, said: News, is_scripted: bool) bool {
        const news = said.news;
        const kept = for (books.asked(), books.kept[0..books.count]) |one, *kept| {
            if (news == GlobalShortcutNews.of(news.what, one.action)) break kept;
        } else return false;
        if (news.what == .pressed) {
            if (is_scripted) return kept.state == .ready;
            if (kept.presses == 0) return false;
            kept.presses -= 1;
            return true;
        }
        if (is_scripted) {
            kept.state = news.what;
            kept.keys = .of(said.keys);
        }
        // It was said of those that were asked for before. These have no answer yet.
        if (kept.state == null) return false;
        // It may have changed again since.
        const is_same = std.mem.eql(u8, said.keys, kept.keys.slice());
        if (kept.state == news.what and is_same) kept.state_is_news = false;
        return true;
    }
};

const Global = enum { show, pause };
const other_group: stdx.Action = .of(enum { show }.show);

fn sample() [2]GlobalShortcut {
    return .{
        .of("Show the notes", Global.show, "f1"),
        .of("Pause", Global.pause, "f2"),
    };
}

fn expect_next(books: *ShortcutBooks, what: GlobalShortcutNews.What, which: Global) !void {
    const news = books.next().?;
    try std.testing.expectEqual(GlobalShortcutNews.of(what, .of(which)), news.news);
    try std.testing.expect(books.hears(news, false));
}

test "global shortcuts: each one is answered, and then pressed as many times as it was" {
    const allocator = std.testing.allocator;
    var books: ShortcutBooks = try .init(allocator, 2);
    defer books.deinit(allocator);
    try books.fill(&sample());
    try std.testing.expectEqualStrings("pause", books.asked()[1].name);
    try std.testing.expectEqualStrings("Show the notes", books.asked()[0].description);
    try std.testing.expectEqual(null, books.next());
    books.answer(0, .ready, "Ctrl+N");
    books.answer(1, .refused, "");
    books.press(0);
    books.press(0);
    try std.testing.expectEqualStrings("Ctrl+N", books.next().?.keys);
    try expect_next(&books, .ready, .show);
    try expect_next(&books, .pressed, .show);
    try expect_next(&books, .pressed, .show);
    try expect_next(&books, .refused, .pause);
    try std.testing.expectEqual(null, books.next());
    // The same again is no news, and other keys are.
    books.answer(0, .ready, "Ctrl+N");
    try std.testing.expectEqual(null, books.next());
    books.answer(0, .ready, "Ctrl+M");
    const old = books.next().?;
    var room: [16]u8 = undefined;
    @memcpy(room[0..old.keys.len], old.keys);
    // They changed once more before the app heard it.
    books.answer(0, .ready, "Ctrl+K");
    try std.testing.expect(books.hears(.{ .news = old.news, .keys = room[0..6] }, false));
    try std.testing.expectEqualStrings("Ctrl+K", books.next().?.keys);
}

test "global shortcuts: nothing is heard of the ones of before" {
    const allocator = std.testing.allocator;
    var books: ShortcutBooks = try .init(allocator, 2);
    defer books.deinit(allocator);
    try books.fill(&sample());
    books.answer(0, .ready, "F1");
    books.answer(1, .ready, "F2");
    books.press(1);
    const too_many = sample() ++ [_]GlobalShortcut{
        .of("One more", enum { third }.third, "f3"),
    };
    try std.testing.expectError(error.ShortcutsFull, books.fill(&too_many));
    try std.testing.expectEqual(2, books.asked().len);
    try books.fill(sample()[0..1]);
    try std.testing.expectEqual(null, books.next());
    try std.testing.expect(!books.hears(.{ .news = .of(.pressed, .of(Global.pause)) }, false));
    try std.testing.expect(!books.hears(.{ .news = .of(.pressed, .of(Global.show)) }, false));
    try books.fill(&.{});
    try std.testing.expectEqual(0, books.asked().len);
}

test "global shortcuts: what was said of the last ones is not told of those asked for later" {
    const allocator = std.testing.allocator;
    var books: ShortcutBooks = try .init(allocator, 2);
    defer books.deinit(allocator);
    try books.fill(&sample());
    books.answer(0, .ready, "F1");
    const waits = books.next().?.news;
    try books.fill(&sample());
    // Its keys are gone, because their room was emptied.
    try std.testing.expect(!books.hears(.{ .news = waits, .keys = "\x00\x00" }, false));
    books.answer(0, .ready, "F1");
    try std.testing.expect(books.hears(books.next().?, false));
    try std.testing.expectEqual(null, books.next());
}

test "global shortcuts: a script only does what the person and the desktop could" {
    const allocator = std.testing.allocator;
    var books: ShortcutBooks = try .init(allocator, 2);
    defer books.deinit(allocator);
    try books.fill(&sample());
    try std.testing.expect(!books.hears(.{ .news = .of(.pressed, .of(Global.show)) }, true));
    const ready: ShortcutBooks.News = .{ .news = .of(.ready, .of(Global.show)), .keys = "F1" };
    try std.testing.expect(books.hears(ready, true));
    try std.testing.expect(books.hears(.{ .news = .of(.pressed, .of(Global.show)) }, true));
    try std.testing.expect(!books.hears(.{ .news = .of(.pressed, .of(Global.pause)) }, true));
    try std.testing.expect(!books.hears(.{ .news = .of(.ready, other_group) }, true));
    try std.testing.expect(books.hears(.{ .news = .of(.refused, .of(Global.show)) }, true));
    try std.testing.expect(!books.hears(.{ .news = .of(.pressed, .of(Global.show)) }, true));
}
