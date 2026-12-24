//! The page of `reading_test.zig` as VoiceOver finds it, by asking its objects as AppKit does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const Case = @import("reading_test.zig").Case;
const key = @import("field_test.zig").key;
const Seen = @import("atspi/answers.zig").Seen;
const VoiceOver = @import("voice_over.zig").VoiceOver;
const objc = stdx.objc;
const send = objc.send;
const Id = objc.Id;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const Range = extern struct { location: u64, length: u64 };

/// The window and the queue in one.
const Desk = struct {
    case: Case,
    over: VoiceOver = .{},
    asked: ?platform.Asked = null,
    view: Id,

    fn init(desk: *Desk) !void {
        desk.* = .{ .case = try .init(), .view = objc.new("NSObject") };
        try desk.case.run(&.{});
        desk.over.start(.{
            .context = desk,
            .see = &see,
            .desktop = desk,
            .ask = &ask,
        });
    }

    fn deinit(desk: *Desk) void {
        desk.over.deinit();
        objc.release(desk.view);
        desk.case.deinit();
    }

    fn see(context: *anyopaque, window: stdx.WindowIndex) ?Seen {
        const desk: *Desk = @ptrCast(@alignCast(context));
        if (window != .main) return null;
        const ui = &desk.case.ui;
        const reading = ui.read(.main) orelse laid_out: {
            if (!ui.lay_out(.main)) return null;
            break :laid_out ui.read(.main) orelse return null;
        };
        return .{ .reading = reading, .title = "Page" };
    }

    fn ask(context: *anyopaque, asked: platform.Asked) void {
        const desk: *Desk = @ptrCast(@alignCast(context));
        desk.asked = asked;
    }

    fn inside(desk: *Desk) Id {
        const hearing = desk.over.hearing();
        return hearing.children(hearing.context, .main, desk.view);
    }

    /// The one with this role and this name, among those of the window.
    fn find(desk: *Desk, role: []const u8, name: []const u8) !Id {
        const list = desk.inside();
        for (0..send(usize, list, "count", .{})) |index| {
            const object = send(Id, list, "objectAtIndex:", .{index});
            if (!std.mem.eql(u8, text_in(object, "accessibilityRole"), role)) continue;
            if (std.mem.eql(u8, text_in(object, "accessibilityLabel"), name)) return object;
        }
        std.debug.print("voice over: no {s} \"{s}\"\n", .{ role, name });
        return error.NotFound;
    }

    /// What was asked for is done, as the loop does it.
    fn do(desk: *Desk) !void {
        const asked = desk.asked.?;
        desk.asked = null;
        const start_ns = desk.case.app.queue.time_last_ns;
        const script = [_]platform.Moment{
            // The first frame, because a window that is not shown is not read.
            .{ .time_ns = start_ns + std.time.ns_per_s },
            .{ .time_ns = start_ns + 2 * std.time.ns_per_s, .event = .{ .asked = asked } },
            .{ .time_ns = start_ns + 3 * std.time.ns_per_s },
        };
        try desk.case.app.run(desk.case.ui.view(), &script);
    }
};

fn text_in(object: Id, comptime name: [:0]const u8) []const u8 {
    return objc.bytes_of(send(Id, object, name, .{}));
}

fn number_in(object: Id, comptime name: [:0]const u8) f64 {
    return send(f64, send(Id, object, name, .{}), "doubleValue", .{});
}

fn says(object: Id, comptime name: [:0]const u8) bool {
    return objc.is_yes(send(objc.Bool, object, name, .{}));
}

fn is_offered(object: Id, comptime name: [:0]const u8) bool {
    const allowed = "isAccessibilitySelectorAllowed:";
    return objc.is_yes(send(objc.Bool, object, allowed, .{objc.selector(name)}));
}

test "voice over: each control is an object with its role, its name and its value" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    _ = try desk.find("AXHeading", "Settings");
    const save = try desk.find("AXButton", "Save");
    try expect(!says(save, "isAccessibilityEnabled"));
    try expect(!is_offered(save, "accessibilityPerformPress"));
    const copies = try desk.find("AXCheckBox", "Copies");
    try expect_equal(1, number_in(copies, "accessibilityValue"));
    try expect(is_offered(copies, "accessibilityPerformPress"));
    try expect(!is_offered(copies, "accessibilitySelectedTextRange"));
    // The same thing is the same object, and its inside is too.
    try expect_equal(copies, try desk.find("AXCheckBox", "Copies"));
    const group = try desk.find("AXRadioGroup", "");
    const options = send(Id, group, "accessibilityChildren", .{});
    try expect_equal(2, send(usize, options, "count", .{}));
    const large = send(Id, options, "objectAtIndex:", .{@as(usize, 1)});
    try expect_text("Large", text_in(large, "accessibilityLabel"));
    try expect_equal(group, send(Id, large, "accessibilityParent", .{}));
    const color = try desk.find("AXPopUpButton", "Color");
    try expect_text("Red", text_in(color, "accessibilityValue"));
    // One of the texts that are only read, and nothing of a secret.
    const secret = try desk.find("AXTextField", "Password");
    try expect_text("AXSecureTextField", text_in(secret, "accessibilitySubrole"));
    try expect_equal(null, send(Id, secret, "accessibilityValue", .{}));
    const search = try desk.find("AXTextField", "Search");
    try expect_text("Search", text_in(search, "accessibilityPlaceholderValue"));
    const list = send(Id, try desk.find("AXList", "Files"), "accessibilityChildren", .{});
    try expect(send(usize, list, "count", .{}) >= 2);
}

test "voice over: what it asks for is done, and only what can be" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const ui = &desk.case.ui;
    const state = ui.store.read(desk.case.page).?.state;
    const save = try desk.find("AXButton", "Save");
    try expect(!says(save, "accessibilityPerformPress"));
    try expect_equal(null, desk.asked);
    const copies = try desk.find("AXCheckBox", "Copies");
    try expect(says(copies, "accessibilityPerformPress"));
    try desk.do();
    try expect(!ui.store.read(state.check_box).?.state.is_on);
    try expect_equal(0, number_in(copies, "accessibilityValue"));

    const volume = try desk.find("AXSlider", "Volume");
    try expect_equal(3, number_in(volume, "accessibilityValue"));
    try expect_equal(10, number_in(volume, "accessibilityMaxValue"));
    const wanted = send(Id, objc.class("NSNumber"), "numberWithDouble:", .{@as(f64, 7)});
    send(void, volume, "setAccessibilityValue:", .{wanted});
    try desk.do();
    try expect_equal(7, ui.store.read(state.slider).?.state.value);
    try expect(says(volume, "accessibilityPerformDecrement"));
    try desk.do();
    try std.testing.expectApproxEqAbs(6.9, number_in(volume, "accessibilityValue"), 0.001);
    const words = objc.string("loud");
    send(void, volume, "setAccessibilityValue:", .{words});
    try expect_equal(null, desk.asked);
}

test "voice over: what is written in a field is counted as the system does" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const field = try desk.find("AXTextField", "Search");
    send(void, field, "setAccessibilityFocused:", .{objc.bool_of(true)});
    try desk.do();
    try expect(says(field, "isAccessibilityFocused"));
    const hearing = desk.over.hearing();
    try expect_equal(field, hearing.focused(hearing.context, .main, desk.view));
    try desk.case.run(&.{ typed("a"), typed("ñ"), typed("b") });
    try expect_text("añb", text_in(field, "accessibilityValue"));
    try expect_equal(3, send(isize, field, "accessibilityNumberOfCharacters", .{}));
    try expect_equal(
        Range{ .location = 3, .length = 0 },
        send(Range, field, "accessibilitySelectedTextRange", .{}),
    );
    const middle: Range = .{ .location = 1, .length = 2 };
    const piece = send(Id, field, "accessibilityStringForRange:", .{middle});
    try expect_text("ñb", objc.bytes_of(piece));
    send(void, field, "setAccessibilitySelectedTextRange:", .{middle});
    try desk.do();
    try expect_text("ñb", text_in(field, "accessibilitySelectedText"));
    // More than there is becomes the end, and nothing goes out of the text.
    const far: Range = .{ .location = 9, .length = std.math.maxInt(i64) };
    try expect_text("", objc.bytes_of(send(Id, field, "accessibilityStringForRange:", .{far})));
    try expect_equal(0, send(isize, field, "accessibilityInsertionPointLineNumber", .{}));
    try expect_equal(
        Range{ .location = 0, .length = 3 },
        send(Range, field, "accessibilityRangeForLine:", .{@as(isize, 0)}),
    );
}

fn typed(comptime written: []const u8) platform.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(30),
        .text = platform.KeyText.of(written).?,
    } };
}

test "voice over: it is told what changes where the person is, once somebody asked" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const over = &desk.over;
    try desk.case.run(&.{key("tab")});
    over.tell(.main);
    try expect_equal(0, over.told.focus);
    try expect_equal(0, over.count);
    const copies = try desk.find("AXCheckBox", "Copies");
    over.tell(.main);
    over.tell(.main);
    try expect_equal(1, over.told.focus);
    _ = says(copies, "accessibilityPerformPress");
    try desk.do();
    over.tell(.main);
    try expect_equal(1, over.told.focus);
    try expect_equal(1, over.told.value);
}

test "voice over: an object whose thing is gone answers nothing" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    const copies = objc.retain(try desk.find("AXCheckBox", "Copies"));
    defer objc.release(copies);
    const count = desk.over.count;
    // Every object that can be is asked for again and again, and there are no more of them.
    for (0..50) |_| _ = desk.inside();
    try expect_equal(count, desk.over.count);
    desk.deinit();
    try expect_text("AXUnknown", text_in(copies, "accessibilityRole"));
    try expect(!says(copies, "accessibilityPerformPress"));
    try expect_equal(null, send(Id, copies, "accessibilityParent", .{}));
}
