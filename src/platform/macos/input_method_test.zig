//! Speaks to a view as the system does when somebody composes, through its protocol. The window is
//! never shown and no key is read, so the keyboard of the person does not matter.

const std = @import("std");
const stdx = @import("stdx");
const Event = @import("../event.zig").Event;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const InputMethod = @import("input_method.zig").InputMethod;
const MacWindow = @import("window.zig").MacWindow;
const Range = @import("input_method.zig").Range;
const Writing = @import("../writing.zig").Writing;
const objc = stdx.objc;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const Case = struct {
    queue: EventQueue,
    window: MacWindow,

    fn init(case: *Case, writing: Writing) !void {
        const allocator = std.testing.allocator;
        case.queue = try .init(allocator, EventQueue.events_min);
        errdefer case.queue.deinit(allocator);
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
        case.window = .{
            .application = application,
            .queue = &case.queue,
            .input_method = .{ .queue = &case.queue },
        };
        try case.window.open(.main, .{
            .title = "test",
            .app_id = "test",
            .size = .{ .width = 300, .height = 200 },
        });
        send(void, case.view(), "windowDidBecomeKey:", .{@as(Id, null)});
        case.window.tell_writing(writing);
        while (case.queue.pop()) |_| {}
    }

    fn deinit(case: *Case) void {
        case.window.surfaces[0].?.deinit();
        case.queue.deinit(std.testing.allocator);
    }

    fn view(case: *Case) Id {
        return case.window.surfaces[0].?.view;
    }

    fn method(case: *Case) *InputMethod {
        return &case.window.input_method;
    }

    fn compose(case: *Case, text: [*:0]const u8, start: usize, size: usize) void {
        send(void, case.view(), "setMarkedText:selectedRange:replacementRange:", .{
            objc.string(text), Range{ .location = start, .length = size }, Range.none,
        });
    }

    fn insert(case: *Case, text: Id) void {
        send(void, case.view(), "insertText:replacementRange:", .{ text, Range.none });
    }

    fn command(case: *Case, comptime name: [:0]const u8) void {
        send(void, case.view(), "doCommandBySelector:", .{objc.selector(name)});
    }

    fn has_marked(case: *Case) bool {
        return objc.is_yes(send(objc.Bool, case.view(), "hasMarkedText", .{}));
    }

    fn next(case: *Case) !Event {
        return (case.queue.pop() orelse return error.NothingArrived).event;
    }

    fn expect_written(case: *Case, text: []const u8) !void {
        const event = try case.next();
        try expect_text(text, event.input.text_written.slice());
    }

    fn expect_composed(case: *Case, text: []const u8, start: u32, end: u32) !void {
        const composed = (try case.next()).composed;
        try expect_text(text, composed.text);
        try expect_equal(stdx.Composed.Range{ .start = start, .end = end }, composed.caret.?);
    }

    fn expect_nothing(case: *Case) !void {
        try expect_equal(null, case.queue.pop());
    }
};

const usual: Writing = .{
    .session = 1,
    .place = .{ .x = 20, .y = 30, .width = 2, .height = 10 },
};
const private: Writing = .{ .session = 1, .place = usual.place, .is_private = true };

test "input method: a dead key shows its accent, and then the letter is written" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    // AppKit gives an input context only to who says that it knows how to write.
    try expect(send(Id, case.view(), "inputContext", .{}) != null);
    try expect(!case.has_marked());
    case.method().start_key("");
    case.compose("´", 1, 0);
    try expect_equal(.none, case.method().end_key(true));
    try case.expect_composed("´", 2, 2);
    try expect(case.has_marked());
    try expect_equal(Range{ .location = 0, .length = 1 }, send(
        Range,
        case.view(),
        "markedRange",
        .{},
    ));
    case.method().start_key("a");
    case.insert(objc.string("á"));
    try expect_equal(.none, case.method().end_key(true));
    try case.expect_written("á");
    try case.expect_composed("", 0, 0);
    try expect(!case.has_marked());
    try expect_equal(Range.none, send(Range, case.view(), "markedRange", .{}));
    try case.expect_nothing();
}

test "input method: a key that nobody composes with is a key like any other" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    const method = case.method();
    method.start_key("a");
    case.insert(objc.string("a"));
    try expect_equal(.whole, method.end_key(true));
    method.start_key("");
    case.command("moveLeft:");
    try expect_equal(.whole, method.end_key(true));
    // Nobody knew it, as the ones of function.
    method.start_key("");
    try expect_equal(.whole, method.end_key(false));
    // It went to another word of the list, and nobody else has to move.
    method.start_key("");
    try expect_equal(.none, method.end_key(true));
    try case.expect_nothing();
    // An accent, and then an arrow: the accent stays, and the caret moves.
    case.compose("´", 1, 0);
    try case.expect_composed("´", 2, 2);
    method.start_key("");
    case.insert(objc.string("´"));
    case.command("moveLeft:");
    try expect_equal(.without_text, method.end_key(true));
    try case.expect_written("´");
    try case.expect_composed("", 0, 0);
    // Commands are for the app, but control chooses words while there are some.
    try expect(method.wants(.{ .shift = true, .alt = true }));
    try expect(!method.wants(.{ .ctrl = true }));
    case.compose("か", 0, 1);
    try expect(method.wants(.{ .ctrl = true }));
    try expect(!method.wants(.{ .super = true }));
}

test "input method: words are composed in parts, chosen and written, with attributes or without" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    case.compose("👍にほん", 2, 2);
    // The caret is in units of UTF-16, and the app counts bytes.
    try case.expect_composed("👍にほん", 4, 10);
    try expect_equal(Range{ .location = 2, .length = 2 }, send(
        Range,
        case.view(),
        "selectedRange",
        .{},
    ));
    const dressed = send(Id, objc.class("NSAttributedString"), "alloc", .{});
    const words = send(Id, dressed, "initWithString:", .{objc.string("日本 and some more words")});
    defer objc.release(words);
    case.insert(words);
    var said: [64]u8 = undefined;
    var size: usize = 0;
    // One event has little room, so it comes in pieces.
    while (true) switch (try case.next()) {
        .input => |input| {
            const piece = input.text_written;
            @memcpy(said[size..][0..piece.size], piece.slice());
            size += piece.size;
        },
        .composed => |composed| break try expect_text("", composed.text),
        else => return error.Unexpected,
    };
    try expect_text("日本 and some more words", said[0..size]);
    // Whoever ends it without choosing keeps what is there.
    case.compose("ㅎ", 1, 0);
    try case.expect_composed("ㅎ", 3, 3);
    send(void, case.view(), "unmarkText", .{});
    try case.expect_written("ㅎ");
    try case.expect_composed("", 0, 0);
    // And taking the last letter away leaves nothing.
    case.compose("に", 1, 0);
    case.compose("", 0, 0);
    try case.expect_composed("", 0, 0);
    try expect(!case.has_marked());
}

test "input method: the words to choose from go under the caret, on the screen" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    const window = case.window.surfaces[0].?.object;
    const content = send(objc.Rect, window, "contentRectForFrameRect:", .{
        send(objc.Rect, window, "frame", .{}),
    });
    const place = send(objc.Rect, case.view(), "firstRectForCharacterRange:actualRange:", .{
        Range{ .location = 0, .length = 0 }, @as(?*Range, null),
    });
    try expect_equal(content.origin.x + 20, place.origin.x);
    // AppKit counts from the bottom, and the caret is 30 from the top and 10 tall.
    try expect_equal(content.origin.y + content.size.height - 40, place.origin.y);
    try expect_equal(objc.Size{ .width = 2, .height = 10 }, place.size);
}

test "input method: in a private text nothing composed is told, only what is written" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(private);
    defer case.deinit();
    case.compose("´", 1, 0);
    // The system goes on with it, though nobody sees it.
    try expect(case.has_marked());
    try case.expect_nothing();
    case.insert(objc.string("á"));
    try case.expect_written("á");
    try case.expect_nothing();
    // The ones with words to choose from are not allowed, and are again in another text.
    const context = send(Id, case.view(), "inputContext", .{});
    try expect(send(Id, context, "allowedInputSourceLocales", .{}) != null);
    case.window.tell_writing(.{ .session = 2, .place = usual.place });
    try expect_equal(null, send(Id, context, "allowedInputSourceLocales", .{}));
    // Also when the keyboard goes away from it.
    case.window.tell_writing(private);
    try expect(send(Id, context, "allowedInputSourceLocales", .{}) != null);
    send(void, case.view(), "windowDidResignKey:", .{@as(Id, null)});
    try expect_equal(null, send(Id, context, "allowedInputSourceLocales", .{}));
}

test "input method: it forgets with another text, without the keyboard and where nobody writes" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    case.compose("か", 1, 0);
    try case.expect_composed("か", 3, 3);
    // The caret moved, but it is the same text.
    var moved = usual;
    moved.place.x += 5;
    case.window.tell_writing(moved);
    try expect(case.has_marked());
    // The app said it, so it does not have to hear it.
    moved.session += 1;
    case.window.tell_writing(moved);
    try expect(!case.has_marked());
    try case.expect_nothing();
    case.compose("か", 1, 0);
    try case.expect_composed("か", 3, 3);
    send(void, case.view(), "windowDidResignKey:", .{@as(Id, null)});
    try case.expect_composed("", 0, 0);
    try expect((try case.next()).input == .focus_lost);
    try expect(!case.has_marked());
    send(void, case.view(), "windowDidBecomeKey:", .{@as(Id, null)});
    while (case.queue.pop()) |_| {}
    case.window.tell_writing(null);
    case.compose("か", 1, 0);
    case.insert(objc.string("a"));
    try expect(!case.has_marked());
    try expect(!case.method().wants(.{}));
    try case.expect_nothing();
}
