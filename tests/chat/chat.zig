//! The chat of phase 10 used as a person would, once with the keyboard and nothing else and once
//! with the mouse and nothing else (G10.1).
//!
//! chat [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const files = @import("test_fonts");
const view = @import("chat_view");
const Stage = @import("stage").Stage(view.Chat);
const Chat = view.Chat;
const Message = view.Message;

const long = words: {
    const once = "A line that goes on for so long that it has to be cut in several of them. ";
    var all: []const u8 = "";
    for (0..12) |_| all = all ++ once;
    break :words all;
};

const messages = [_]Message{
    theirs("first"),
    .{ .is_mine = false, .what = .chart },
    mine(long),
    .{ .is_mine = true, .what = .{ .photo = 1 } },
    theirs("between two photos"),
    .{ .is_mine = false, .what = .{ .photo = 2 } },
    mine("last"),
};

const before: [50]Message = @splat(theirs("older"));

fn mine(words: []const u8) Message {
    return .{ .is_mine = true, .what = .{ .words = words } };
}

fn theirs(words: []const u8) Message {
    return .{ .is_mine = false, .what = .{ .words = words } };
}

fn open(gpa: std.mem.Allocator) !Stage {
    var options = view.options(.{});
    options.fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} };
    var ui: gpuzi.Ui = try .init(gpa, options);
    errdefer ui.deinit(gpa);
    const chat = try view.create_chat(&ui, gpa, .{}, .{
        .messages = &messages,
        .before = &before,
        .chart = &.{ 0.2, 0.9, 0.4, 0.6 },
    });
    ui.show(chat);
    const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{ .size = view.size });
    return .{ .ui = ui, .app = app, .root = chat };
}

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("chat: not so: {s}\n", .{what});
    return error.CheckFailed;
}

fn talk_of(stage: *const Stage) *const view.Talk {
    return stage.read(stage.root).data.talk;
}

/// The key of a message by its number, which stays when older ones come.
fn key_of(number: i64) u64 {
    return Chat.message_key +% @as(u64, @bitCast(number));
}

/// Where a message is seen, or null.
fn place_of(stage: *const Stage, number: i64) ?f32 {
    const id: gpuzi.ElementId = .{ .view = stage.root.view(), .key = key_of(number) };
    return (stage.ui.inner.frame.bounds(id) orelse return null).y;
}

fn is_seen(stage: *const Stage, number: i64) bool {
    const y = place_of(stage, number) orelse return false;
    return y >= 0 and y < view.size.height;
}

fn expect_sent(stage: *const Stage, words: []const u8) !void {
    const all = talk_of(stage).messages();
    try expect(all[all.len - 1].is_mine, "the last message is mine");
    try expect(std.mem.eql(u8, all[all.len - 1].what.words, words), "with the words written");
    try expect(stage.read(stage.state().area).text().len == 0, "nothing is left to send");
    const number = talk_of(stage).numbered_from + @as(i64, @intCast(all.len)) - 1;
    try expect(is_seen(stage, number), "what was sent is seen");
}

fn keyboard_only(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.run(&.{});
    const root = stage.root.view();
    try expect(is_seen(&stage, 6), "it opens at its end");
    try expect(!is_seen(&stage, 0), "and its start is out of sight");
    try stage.keys(&.{"ctrl+m"});
    try stage.type_text("on my way");
    try stage.keys(&.{"ctrl+enter"});
    try expect_sent(&stage, "on my way");
    try stage.keys(&.{"ctrl+enter"});
    try expect(talk_of(&stage).messages().len == 8, "nothing is not sent");
    // From message to message, up to a photo.
    try stage.keys(&.{ "ctrl+l", "up", "up" });
    try expect(stage.has_focus(root, Chat.list_key), "ctrl+l goes to the messages");
    try expect(stage.state().chosen == 5, "the arrows go from one to another");
    try stage.keys(&.{"enter"});
    try expect(stage.state().opened == 2, "enter opens a photo");
    try stage.keys(&.{ "up", "escape" });
    try expect(stage.state().opened == null, "escape closes it");
    try expect(stage.state().chosen == 5, "and what is behind it did not move");
    try expect(stage.has_focus(root, Chat.list_key), "and has the focus");
    try stage.keys(&.{"home"});
    try expect(is_seen(&stage, 0), "home shows the first one");
    // The older ones come over it.
    const y = place_of(&stage, 0).?;
    try stage.keys(&.{"ctrl+o"});
    try expect(talk_of(&stage).messages().len == 28, "twenty older ones came");
    try expect(place_of(&stage, 0).? == y, "and what was seen did not move");
    try stage.keys(&.{"up"});
    try expect(stage.state().chosen == -1 and is_seen(&stage, -1), "the arrows go into them");
    try stage.keys(&.{ "ctrl+o", "ctrl+o", "ctrl+o", "home" });
    try expect(talk_of(&stage).messages().len == 58, "until there are no more");
    try expect(is_seen(&stage, -50), "home goes to the very first");
    try stage.keys(&.{"end"});
    try expect(is_seen(&stage, 7), "end goes back to the last one");
    // Without knowing the keys of the app: tab goes everywhere.
    try stage.keys(&.{"ctrl+m"});
    var steps: u32 = 0;
    while (!stage.has_focus(root, Chat.list_key)) : (steps += 1) {
        try expect(steps < 6, "tab gets to the messages");
        try stage.keys(&.{"tab"});
    }
}

fn mouse_only(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.run(&.{});
    const root = stage.root.view();
    // The photo of a message that they sent is on its left side.
    try expect(is_seen(&stage, 5), "a photo is seen");
    try stage.click_at(try stage.place(root, key_of(5), 0.1), 1);
    try expect(stage.state().opened == 2, "a click opens it");
    try stage.click_at(.{ 30, 300 }, 1);
    try expect(stage.state().opened == null, "and another one closes it");
    // The wheel, as far as the chart and the first message.
    const at = try stage.place(root, Chat.list_key, 0.5);
    var steps: u32 = 0;
    while (!is_seen(&stage, 0)) : (steps += 1) {
        try expect(steps < 40, "the wheel gets to the first message");
        try stage.run(&.{
            .{ .pointer_entered = .{ .x = at[0], .y = at[1] } },
            .{ .scrolled = .{ .x = 0, .y = -100 } },
        });
    }
    const y = place_of(&stage, 0).?;
    try stage.click(stage.state().older.view(), gpuzi.controls_key);
    try expect(talk_of(&stage).messages().len == 27, "a button brings older ones");
    try expect(place_of(&stage, 0).? == y, "and what was seen did not move");
    // What is written came from somewhere else, such as an input method.
    {
        var area = stage.ui.lease(stage.state().area).?;
        defer area.release();
        try area.value.set_text(&area.context, "hello\nagain\n");
    }
    try stage.click(stage.state().send.view(), gpuzi.controls_key);
    try expect_sent(&stage, "hello\nagain");
}

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var debug: std.heap.DebugAllocator(.{}) = .init;
    try keyboard_only(debug.allocator());
    std.debug.print("chat: used with the keyboard alone\n", .{});
    try mouse_only(debug.allocator());
    std.debug.print("chat: used with the mouse alone\n", .{});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        try ledger.write(init.io, words[2], &.{ "chat.keyboard_only", "chat.mouse_only" });
    } else if (words.len != 1) return error.WrongArguments;
}
