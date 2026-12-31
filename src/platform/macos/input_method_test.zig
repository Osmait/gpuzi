//! Speaks to a view as the system does when somebody composes, through its protocol. The window is
//! never shown and no key is read, so the keyboard of the person does not matter.

const std = @import("std");
const stdx = @import("stdx");
const Event = @import("../event.zig").Event;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const InputMethod = @import("input_method.zig").InputMethod;
const KeyText = @import("../input.zig").KeyText;
const MacWindow = @import("window.zig").MacWindow;
const Range = @import("input_method.zig").Range;
const Writing = @import("../writing.zig").Writing;
const now_ns = @import("../clock.zig").now_ns;
const objc = stdx.objc;
const send = objc.send;
const written_max = @import("../input.zig").written_max;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

/// Also for the longest text, whose pieces wait together.
const events_max = EventQueue.events_min + written_max / KeyText.size_max;

const Case = struct {
    queue: EventQueue,
    window: MacWindow,

    fn init(case: *Case, writing: Writing) !void {
        const allocator = std.testing.allocator;
        case.queue = try .init(allocator, events_max);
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

    fn compose(case: *Case, text: []const u8, start: usize, size: usize) void {
        send(void, case.view(), "setMarkedText:selectedRange:replacementRange:", .{
            objc.text_of(text), Range{ .location = start, .length = size }, Range.none,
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

    /// One event has little room, so a long one comes in pieces. Each says which one it is, because
    /// whoever reads them needs to know when all of it is there.
    fn expect_whole(case: *Case, text: []const u8) !void {
        var rest = text;
        while (rest.len > 0) {
            const piece = (try case.next()).input.text_written;
            try expect(piece.size > 0);
            try expect(std.mem.startsWith(u8, rest, piece.slice()));
            const is_first = rest.len == text.len;
            rest = rest[piece.size..];
            const part: KeyText.Part = if (is_first)
                (if (rest.len == 0) .whole else .first)
            else
                (if (rest.len == 0) .last else .middle);
            try expect_equal(part, piece.part);
        }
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
    try case.expect_whole("日本 and some more words");
    try case.expect_composed("", 0, 0);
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

test "input method: a long text is one text, and one that is too long is left out whole" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    const family = "👨\u{200d}👩\u{200d}👧";
    const longest: [written_max:0]u8 = @splat('a');
    const too_long: [written_max + 1:0]u8 = @splat('a');
    for ([_][:0]const u8{ family, "漢字漢字漢字漢字", "日本語を書いています", "é", &longest }) |text| {
        case.insert(objc.text_of(text));
        try case.expect_whole(text);
        try case.expect_nothing();
    }
    // Half of it would look right and take the place of what was selected. What was being composed
    // ends all the same.
    case.compose("か", 1, 0);
    try case.expect_composed("か", 3, 3);
    case.insert(objc.text_of(&too_long));
    try case.expect_composed("", 0, 0);
    try case.expect_nothing();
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

/// Writes from the run loop, as the panel of emoji and the dictation do: no event of AppKit.
const Panel = struct {
    case: *Case,
    text: [:0]const u8,
    /// Whether the wait was told to end, before the text and after it.
    was_woken: bool = true,
    is_woken: bool = false,

    fn write(object: Id, _: objc.Selector, _: Id) callconv(.c) void {
        const panel = objc.owner_of(Panel, object) orelse return;
        panel.was_woken = panel.case.window.is_woken;
        panel.case.insert(objc.text_of(panel.text));
        panel.is_woken = panel.case.window.is_woken;
    }

    fn write_soon(panel: *Panel) Id {
        const class = objc.define("GpuziTestPanel", "NSObject", &.{
            .{ .name = "write:", .types = "v@:@", .function = @ptrCast(&write) },
        });
        const object = send(Id, send(Id, class, "alloc", .{}), "init", .{});
        objc.set_owner(object, panel);
        send(void, object, "performSelector:withObject:afterDelay:", .{
            objc.selector("write:"), @as(Id, null), @as(f64, 0),
        });
        return object;
    }
};

fn wake(context: *anyopaque) void {
    const window: *MacWindow = @ptrCast(@alignCast(context));
    window.wake();
}

test "input method: what is written without a key ends the wait" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    try case.window.watcher.init(&case.window, wake);
    defer case.window.watcher.deinit();
    var panel: Panel = .{ .case = &case, .text = "👍" };
    const object = panel.write_soon();
    defer objc.release(object);
    defer objc.set_owner(object, null);
    // AppKit has events of its own here, which end a wait too, so what counts is who asked for it.
    const deadline_ns = now_ns() + 5 * std.time.ns_per_s;
    while (case.queue.count == 0) try case.window.wait(.{ .deadline_ns = deadline_ns });
    try expect(!panel.was_woken);
    try expect(panel.is_woken);
    try case.expect_written("👍");
    try case.expect_nothing();
    // A menu took the event that wakes, and the next one is asked for again.
    case.window.is_woken = true;
    for (0..64) |_| try case.window.wait(.{ .timeout_ms = 0 });
    try expect(!case.window.is_woken);
    // While AppKit handles an event the wait ends by itself, and when nobody waits there is none.
    case.window.is_woken = false;
    case.insert(objc.string("a"));
    try expect(!case.window.is_woken);
    case.window.is_waiting = true;
    case.window.is_sending = true;
    case.insert(objc.string("b"));
    try expect(!case.window.is_woken);
}

test "input method: a letter is not lost when more is said during the same key" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    const method = case.method();
    // Nothing was being composed, and to say so again changes nothing.
    method.start_key("a");
    case.insert(objc.string("a"));
    case.compose("", 0, 0);
    try expect_equal(.whole, method.end_key(true));
    method.start_key("a");
    case.compose("", 0, 0);
    try expect_equal(.whole, method.end_key(false));
    method.start_key("a");
    case.insert(objc.string(""));
    try expect_equal(.whole, method.end_key(false));
    try case.expect_nothing();
    // Two texts with one key, and one that is followed by what is composed.
    method.start_key("(");
    case.insert(objc.string("("));
    case.insert(objc.string(")"));
    try expect_equal(.none, method.end_key(true));
    try case.expect_written("(");
    try case.expect_written(")");
    method.start_key(".");
    case.insert(objc.string("."));
    case.compose("か", 1, 0);
    try expect_equal(.none, method.end_key(true));
    try case.expect_written(".");
    try case.expect_composed("か", 3, 3);
    try case.expect_nothing();
}

/// What whoever writes sees after each key, worked out from what the system said and nothing else.
const Model = struct {
    written: [64]u8 = undefined,
    size: u32 = 0,
    marked: []const u8 = "",
    is_command: bool = false,
    /// It wrote or composed something, so the key is not for the app any more.
    is_said: bool = false,

    fn add(model: *Model, text: []const u8) void {
        @memcpy(model.written[model.size..][0..text.len], text);
        model.size += @intCast(text.len);
    }

    fn write(model: *Model, text: []const u8) void {
        if (text.len == 0 and model.marked.len == 0) return;
        model.add(text);
        model.marked = "";
        model.is_said = true;
    }

    fn compose(model: *Model, text: []const u8) void {
        if (text.len == 0 and model.marked.len == 0) return;
        model.marked = text;
        model.is_said = true;
    }

    fn say(model: *Model, case: *Case, random: std.Random) void {
        const texts = [_][]const u8{ "", "a", "b", "か" };
        const text = texts[random.uintLessThan(usize, texts.len)];
        switch (random.uintLessThan(u8, 4)) {
            0 => {
                case.insert(objc.text_of(text));
                model.write(text);
            },
            1 => {
                case.compose(text, 0, 0);
                model.compose(text);
            },
            2 => {
                send(void, case.view(), "unmarkText", .{});
                if (model.marked.len > 0) model.write(model.marked);
            },
            else => {
                case.command("moveLeft:");
                model.is_command = true;
            },
        }
    }
};

test "input method: whatever the system says during a key, each text arrives once" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(usual);
    defer case.deinit();
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    var model: Model = .{};
    for (0..5_000) |_| {
        model = .{ .marked = model.marked };
        const key = if (random.boolean()) "a" else "";
        case.method().start_key(key);
        for (0..random.uintLessThan(usize, 5)) |_| model.say(&case, random);
        const is_taken = random.boolean();
        const rest = case.method().end_key(is_taken);
        // Nobody wanted it, or it is a command: then it does what it always does.
        if (!model.is_said and (!is_taken or model.is_command)) model.add(key);
        var seen: [64]u8 = undefined;
        var size: usize = 0;
        while (case.queue.pop()) |queued| {
            if (queued.event != .input) continue;
            const piece = queued.event.input.text_written.slice();
            @memcpy(seen[size..][0..piece.len], piece);
            size += piece.len;
        }
        if (rest == .whole) {
            @memcpy(seen[size..][0..key.len], key);
            size += key.len;
        }
        try expect_text(model.written[0..model.size], seen[0..size]);
        try expect_text(model.marked, case.method().marked.text);
    }
}
