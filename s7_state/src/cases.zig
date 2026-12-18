//! The same test for both versions of each case. `zig test src/cases.zig`

const std = @import("std");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

pub const Field = enum { name, email, notes };
pub const Record = struct { name: []const u8 };

test "form: the rule" {
    try check_form(@import("form_rule.zig").Form);
}

test "form: the way out" {
    try check_form(@import("form_data.zig").Form);
}

test "form: data beside the state" {
    try check_form(@import("form_beside.zig").Form);
}

test "form: slices" {
    try check_form(@import("form_slices.zig").Form);
}

fn check_form(comptime Form: type) !void {
    const allocator = std.testing.allocator;
    var form: Form = try .init(allocator, 64 * 1024);
    defer form.deinit(allocator);
    try expectEqual(.name, form.problem());
    try form.edit(.name, "Ada");
    try form.edit(.email, "ada");
    try expectEqual(.email, form.problem());
    try form.edit(.email, "ada@example.org");
    try expectEqual(null, form.problem());
    try form.save();

    // Far more text than fits at once, so what nobody uses has to be recycled.
    const long: [10_000]u8 = @splat('x');
    for (0..1_000) |round| try form.edit(.notes, long[0 .. 5_000 + round]);
    try form.edit(.name, "");
    try expectEqual(.name, form.problem());
    try expectEqualStrings(long[0..5_999], form.text(.notes));

    for (0..2) |_| {
        try form.restore();
        try expectEqualStrings("Ada", form.text(.name));
        try expectEqualStrings("ada@example.org", form.text(.email));
        try expectEqualStrings("", form.text(.notes));
        // What is written after restoring must not change what was saved.
        try form.edit(.name, "Grace");
    }
}

test "list: the rule" {
    try check_list(@import("list_rule.zig").List);
}

test "list: data beside the state" {
    try check_list(@import("list_beside.zig").List);
}

test "list: slices" {
    try check_list(@import("list_slices.zig").List);
}

fn check_list(comptime List: type) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const records = try arena.allocator().alloc(Record, 100_000);
    for (records, 0..) |*record, index| {
        record.name = try std.fmt.allocPrint(arena.allocator(), "record {d:0>5}", .{index});
    }
    var list: List = try .init(std.testing.allocator, records);
    defer list.deinit();
    try list.filter("");
    try expectEqual(100_000, list.count());
    try list.filter("777");
    list.select(3);
    const chosen = list.selected().?.name;
    try expectEqual(3, list.selected_row());

    try list.filter("no such record");
    try expectEqual(0, list.count());
    try expectEqual(null, list.selected_row());
    try expectEqualStrings(chosen, list.selected().?.name);
    try list.filter("");
    try expectEqualStrings(chosen, records[list.selected_row().?].name);
}

test "request: the rule" {
    try check_request(@import("request_rule.zig").App);
}

test "request: slices" {
    try check_request(@import("request_slices.zig").App);
}

fn check_request(comptime App: type) !void {
    const allocator = std.testing.allocator;
    var app: App = try .init(allocator);
    defer app.deinit(allocator);
    const kept = try app.open();
    const in_time = try app.ask(kept);
    try expect(app.answer(in_time, 200));
    try expectEqual(200, app.code_of(kept));

    const closed = try app.open();
    const late = try app.ask(closed);
    app.close(closed);
    const reused = try app.open();
    try expect(!app.answer(late, 500));
    try expectEqual(0, app.code_of(reused));
    app.close(reused);
    app.close(kept);
}
