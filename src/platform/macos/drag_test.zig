//! Is the other program of a drag: it speaks to the views as the system does, with a pasteboard
//! that only these tests know. The pointer of the person never moves, and what they drag is not
//! touched.

const std = @import("std");
const stdx = @import("stdx");
const Box = @import("../popups.zig").Box;
const ClipboardMemory = @import("../clipboard.zig").ClipboardMemory;
const DropNews = @import("../drop.zig").DropNews;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacWindow = @import("window.zig").MacWindow;
const Start = @import("drag.zig").Start;
const objc = stdx.objc;
const pasteboard_of_test = @import("clipboard.zig").pasteboard_of_test;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_error = std.testing.expectError;
const expect_text = std.testing.expectEqualStrings;

extern const NSPasteboardTypeString: Id;
extern const NSPasteboardTypeFileURL: Id;

const copy: usize = 1;
const link: usize = 2;

/// An `NSDraggingInfo` with only what is asked of one.
const Info = struct {
    object: Id,
    pasteboard: Id,
    at: objc.Point = .{ .x = 0, .y = 0 },
    operations: u64 = copy | link,

    fn class() objc.Class {
        return objc.define("GpuziTestDrag", "NSObject", &.{
            .{ .name = "draggingPasteboard", .types = "@@:", .function = @ptrCast(&board) },
            .{
                .name = "draggingLocation",
                .types = "{CGPoint=dd}@:",
                .function = @ptrCast(&location),
            },
            .{
                .name = "draggingSourceOperationMask",
                .types = "Q@:",
                .function = @ptrCast(&mask),
            },
        });
    }

    fn board(object: Id, _: objc.Selector) callconv(.c) Id {
        return objc.owner_of(Info, object).?.pasteboard;
    }

    fn location(object: Id, _: objc.Selector) callconv(.c) objc.Point {
        return objc.owner_of(Info, object).?.at;
    }

    fn mask(object: Id, _: objc.Selector) callconv(.c) usize {
        return objc.owner_of(Info, object).?.operations;
    }
};

/// What the system was given to drag. One test runs at a time.
const Given = struct {
    var items: Id = null;
    var view: Id = null;
    var source: Id = null;

    fn begin(from: Start, things: Id, who: Id) void {
        view = from.view;
        objc.release(items);
        items = objc.retain(things);
        source = who;
    }
};

const Case = struct {
    pool: objc.Pool,
    queue: EventQueue,
    memory: ClipboardMemory,
    window: MacWindow,
    info: Info,
    /// What the app answers from inside of a turn.
    takes: ?stdx.DropKind = null,
    heard: ?DropNews = null,
    turn_count: u32 = 0,

    fn init(case: *Case, drop_bytes_max: u32) !void {
        const allocator = std.testing.allocator;
        case.pool = .start();
        errdefer case.pool.end();
        case.takes = null;
        case.heard = null;
        case.turn_count = 0;
        case.queue = try .init(allocator, 64);
        errdefer case.queue.deinit(allocator);
        case.memory = try .init(allocator, .{
            .text_bytes_max = 0,
            .drop_bytes_max = drop_bytes_max,
        });
        errdefer case.memory.deinit(allocator);
        case.window = .{
            .application = send(Id, objc.class("NSApplication"), "sharedApplication", .{}),
            .queue = &case.queue,
            .input_method = .{ .queue = &case.queue },
            .drag = .{ .queue = &case.queue, .memory = &case.memory, .begin = &Given.begin },
        };
        try case.window.open(.main, .{
            .title = "test",
            .app_id = "test",
            .size = .{ .width = 300, .height = 200 },
        });
        case.window.while_busy(case, &turn);
        // As from inside of `wait`, where the system speaks to the views.
        case.window.is_waiting = true;
        case.window.is_woken = true;
        while (case.queue.pop()) |_| {}
        case.info = .{
            .object = send(Id, send(Id, Info.class(), "alloc", .{}), "init", .{}),
            .pasteboard = pasteboard_of_test(),
        };
        objc.set_owner(case.info.object, &case.info);
    }

    fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        send(void, case.info.pasteboard, "releaseGlobally", .{});
        objc.release(case.info.object);
        case.window.surfaces[0].?.deinit();
        case.window.drag.?.deinit();
        case.memory.deinit(allocator);
        case.queue.deinit(allocator);
        case.pool.end();
    }

    /// The app hears all that waits, and says what it takes.
    fn turn(context: *anyopaque) anyerror!void {
        const case: *Case = @ptrCast(@alignCast(context));
        case.turn_count += 1;
        while (case.queue.pop()) |entry| {
            if (entry.event == .drop) case.heard = entry.event.drop;
        }
        case.window.control(.main, .{ .take_drop = case.takes });
    }

    fn view(case: *Case) Id {
        return case.window.surfaces[0].?.view;
    }

    fn put(case: *Case, objects: []const Id) void {
        _ = send(isize, case.info.pasteboard, "clearContents", .{});
        const list = send(Id, objc.class("NSArray"), "arrayWithObjects:count:", .{
            objects.ptr, objects.len,
        });
        _ = send(objc.Bool, case.info.pasteboard, "writeObjects:", .{list});
    }

    /// At a point that counts from the top left corner of a view 200 tall.
    fn say(case: *Case, comptime name: [:0]const u8, x: f64, y: f64) usize {
        case.info.at = .{ .x = x, .y = 200 - y };
        return send(usize, case.view(), name, .{case.info.object});
    }

    fn drop(case: *Case) bool {
        const name = "performDragOperation:";
        const is_taken = objc.is_yes(send(objc.Bool, case.view(), name, .{case.info.object}));
        case.heard = null;
        while (case.queue.pop()) |entry| {
            if (entry.event == .drop) case.heard = entry.event.drop;
        }
        return is_taken;
    }
};

fn file(path: [*:0]const u8) Id {
    return send(Id, objc.class("NSURL"), "fileURLWithPath:", .{objc.string(path)});
}

test "mac drag: files from another program, which hears at once whether they are taken" {
    var case: Case = undefined;
    try case.init(100);
    defer case.deinit();
    case.put(&.{ file("/no/a b"), file("/no/ñ%20#") });
    case.takes = .files;
    try expect_equal(copy, case.say("draggingEntered:", 10, 20));
    const over = case.heard.?.over;
    try expect_equal(stdx.DropKinds{ .files = true, .text = over.kinds.text }, over.kinds);
    try expect_equal(10, over.at.x);
    try expect_equal(20, over.at.y);
    // Where the app takes nothing.
    case.takes = null;
    try expect_equal(0, case.say("draggingUpdated:", 50, 60));
    // The system says it again though nothing moved, and the app does not work for that.
    const turns = case.turn_count;
    try expect_equal(0, case.say("draggingUpdated:", 50, 60));
    try expect_equal(turns, case.turn_count);
    case.takes = .files;
    try expect_equal(copy, case.say("draggingUpdated:", 51, 60));
    try expect(case.drop());
    const dropped = case.heard.?.dropped;
    try expect_equal(.files, dropped.kind);
    try expect_equal(51, dropped.at.x);
    var paths: stdx.Paths = .{ .rest = dropped.bytes };
    try expect_text("/no/a b", paths.next().?);
    // The system takes the marks of a name apart. For the disk it is the same one.
    try expect_text("/no/n\u{303}%20#", paths.next().?);
    try expect_equal(null, paths.next());
    // It is over, and the end that the system still says is no news.
    send(void, case.view(), "draggingEnded:", .{case.info.object});
    try expect_equal(null, case.queue.pop());
}

test "mac drag: a text, and it leaves" {
    var case: Case = undefined;
    try case.init(100);
    defer case.deinit();
    case.put(&.{objc.string("año 漢")});
    case.takes = .text;
    try expect_equal(copy, case.say("draggingEntered:", 1, 1));
    try expect_equal(stdx.DropKinds{ .text = true }, case.heard.?.over.kinds);
    try expect(case.drop());
    try expect_text("año 漢", case.heard.?.dropped.bytes);
    _ = case.say("draggingEntered:", 1, 1);
    send(void, case.view(), "draggingExited:", .{case.info.object});
    try expect(case.queue.pop().?.event.drop == .left);
    // It asks for files, and there are none.
    case.takes = .files;
    try expect_equal(0, case.say("draggingEntered:", 1, 1));
    try expect(!case.drop());
    try expect(case.heard.? == .left);
}

test "mac drag: as much as fits, and nothing by halves" {
    var case: Case = undefined;
    try case.init("file:///no/a%20b\r\n".len);
    defer case.deinit();
    case.takes = .files;
    case.put(&.{file("/no/a b")});
    _ = case.say("draggingEntered:", 1, 1);
    try expect(case.drop());
    try expect_text("/no/a b\x00", case.heard.?.dropped.bytes);
    case.put(&.{ file("/no/a b"), file("/c") });
    _ = case.say("draggingEntered:", 1, 1);
    try expect(!case.drop());
    try expect(case.heard.? == .left);
    case.takes = .text;
    case.put(&.{objc.string("123456789012345678")});
    _ = case.say("draggingEntered:", 1, 1);
    try expect(case.drop());
    case.put(&.{objc.string("1234567890123456789")});
    _ = case.say("draggingEntered:", 1, 1);
    try expect(!case.drop());
}

test "mac drag: what waits for the app does not change, and what may not be copied is not" {
    var case: Case = undefined;
    try case.init(100);
    defer case.deinit();
    case.takes = .text;
    case.put(&.{objc.string("first")});
    _ = case.say("draggingEntered:", 1, 1);
    const perform = "performDragOperation:";
    try expect(objc.is_yes(send(objc.Bool, case.view(), perform, .{case.info.object})));
    case.put(&.{objc.string("other")});
    case.window.is_waiting = false;
    _ = case.say("draggingEntered:", 1, 1);
    case.window.drag.?.accept(.main, .text);
    try expect(!objc.is_yes(send(objc.Bool, case.view(), perform, .{case.info.object})));
    try expect_text("first", case.queue.pop().?.event.drop.dropped.bytes);
    case.window.is_waiting = true;
    case.info.operations = link;
    try expect_equal(0, case.say("draggingEntered:", 1, 1));
    try expect(!case.drop());
}

test "mac drag: over a popup it is in the window, and the view that it left says nothing" {
    var case: Case = undefined;
    try case.init(100);
    defer case.deinit();
    case.put(&.{objc.string("a")});
    case.takes = .text;
    const box: Box = .{ .x = 250, .y = 180, .width = 120, .height = 90 };
    try case.window.show_popups(.main, &.{box});
    _ = case.say("draggingEntered:", 1, 1);
    const popup = case.window.surfaces[0].?.popups.slots[0].view;
    for ([_]Id{ case.view(), popup }) |each| {
        const kinds = send(Id, each, "registeredDraggedTypes", .{});
        try expect_equal(2, send(usize, kinds, "count", .{}));
    }
    case.info.at = .{ .x = 10, .y = 90 - 20 };
    try expect_equal(copy, send(usize, popup, "draggingEntered:", .{case.info.object}));
    send(void, case.view(), "draggingExited:", .{case.info.object});
    try expect_equal(null, case.queue.pop());
    try expect_equal(260, case.heard.?.over.at.x);
    try expect_equal(200, case.heard.?.over.at.y);
}

fn press(case: *Case, comptime name: [:0]const u8, kind: usize) void {
    const place: objc.Point = .{ .x = 10, .y = 180 };
    const number = send(isize, case.window.surfaces[0].?.object, "windowNumber", .{});
    const event = send(
        Id,
        objc.class("NSEvent"),
        "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
            "eventNumber:clickCount:pressure:",
        .{
            kind,          place,         @as(usize, 0), @as(f64, 0), number,
            @as(Id, null), @as(isize, 0), @as(isize, 1), @as(f32, 1),
        },
    );
    send(void, case.view(), name, .{event});
}

/// What another program would find in one of the things that are dragged.
fn written(case: *Case, index: usize, kind: Id) []const u8 {
    const item = send(Id, send(Id, Given.items, "objectAtIndex:", .{index}), "item", .{});
    case.put(&.{item});
    return objc.bytes_of(send(Id, case.info.pasteboard, "stringForType:", .{kind}));
}

test "mac drag: out of the app only with the button down, and then the pointer is gone" {
    var case: Case = undefined;
    try case.init(100);
    defer case.deinit();
    const paths = [_][]const u8{ "/no/a b", "/no/c" };
    const start = MacWindow.start_drag;
    try expect_error(error.NotAvailable, start(&case.window, .main, .{ .files = &paths }));
    press(&case, "mouseDown:", 1);
    try expect_error(error.NotText, start(&case.window, .main, .{ .files = &.{"relative"} }));
    try expect_error(error.NotText, start(&case.window, .main, .{ .text = "\xff" }));
    const long: [101]u8 = @splat('a');
    try expect_error(error.TooLong, start(&case.window, .main, .{ .text = &long }));
    try start(&case.window, .main, .{ .files = &paths });
    try expect_equal(case.view(), Given.view);
    try expect_equal(2, send(usize, Given.items, "count", .{}));
    try expect_text("file:///no/a%20b", written(&case, 0, NSPasteboardTypeFileURL));
    try expect_text("file:///no/c", written(&case, 1, NSPasteboardTypeFileURL));
    try expect(case.queue.state.pointer == null);
    try expect(!case.queue.state.holds_button(.left));
    // The button is of the drag now.
    try expect_error(error.NotAvailable, start(&case.window, .main, .{ .text = "a" }));
    press(&case, "mouseDown:", 1);
    try start(&case.window, .main, .{ .text = "año" });
    try expect_text("año", written(&case, 0, NSPasteboardTypeString));
    const name = "draggingSession:sourceOperationMaskForDraggingContext:";
    for (0..2) |context| {
        const allowed = send(usize, Given.source, name, .{
            @as(Id, null), @as(isize, @intCast(context)),
        });
        try expect_equal(copy, allowed);
    }
    // Once it goes up there is nothing to start with.
    press(&case, "mouseDown:", 1);
    press(&case, "mouseUp:", 2);
    try expect_error(error.NotAvailable, start(&case.window, .main, .{ .text = "a" }));
}
