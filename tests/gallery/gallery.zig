//! The gallery of phase 6 used as a person would, once with the keyboard and nothing else and once
//! with the mouse and nothing else (G6.1). Each control has to answer, and the window has to
//! show it. Without a desktop, with the font of the tests.
//!
//! gallery [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const files = @import("test_fonts");
const view = @import("gallery_view");

const Stage = @import("stage").Stage(view.Gallery);

fn open(gpa: std.mem.Allocator) !Stage {
    var options = view.options;
    options.fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} };
    var ui: gpuzi.Ui = try .init(gpa, options);
    errdefer ui.deinit(gpa);
    const gallery = try view.create_gallery(&ui, gpa);
    ui.show(gallery);
    const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{ .size = view.size });
    return .{ .ui = ui, .app = app, .root = gallery };
}

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("gallery: not so: {s}\n", .{what});
    return error.CheckFailed;
}

fn keyboard_only(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    // The first frames, before anybody does anything.
    try stage.run(&.{});
    const s = stage.state();
    try stage.keys(&.{ "tab", "enter", "space" });
    try expect(stage.state().pressed == 2, "enter and space press the button");
    try stage.keys(&.{ "tab", "space", "tab", "enter" });
    try expect(stage.read(s.check_box).state.is_on, "space checks the box");
    try expect(stage.read(s.switch_).state.is_on, "enter turns the switch on");
    try stage.keys(&.{ "tab", "down", "down", "up" });
    try expect(stage.read(s.radio).state.chosen == 1, "the arrows choose in the group");
    try stage.keys(&.{ "tab", "right", "right", "right", "left" });
    try expect(stage.read(s.slider).state.value == 42, "the arrows move the slider by steps");
    try stage.keys(&.{ "tab", "enter", "down", "down", "enter" });
    try expect(stage.read(s.select).state.chosen == 2, "the select opens, and enter chooses");
    try expect(stage.read(s.select).state.list == null, "the list closes after choosing");
    try stage.keys(&.{"tab"});
    try stage.type_text("Ada");
    try stage.keys(&.{"enter"});
    try expect(std.mem.eql(u8, stage.read(s.field).text(), "Ada"), "the field takes letters");
    try expect(stage.state().submitted == 1, "enter sends the field");
    try stage.keys(&.{"tab"});
    try stage.type_text("one");
    try stage.keys(&.{"enter"});
    try stage.type_text("two");
    try stage.keys(&.{ "up", "end", "shift+down", "primary+enter" });
    const notes = stage.read(s.area);
    try expect(std.mem.eql(u8, notes.text(), "one\ntwo"), "enter starts a line in the area");
    try expect(std.mem.eql(u8, notes.data.editor.selected(), "\ntwo"), "up and down move in it");
    try expect(stage.state().submitted == 2, "primary+enter sends the area");
    // And back, through all of them.
    try stage.keys(&.{ "shift+tab", "shift+tab", "shift+tab", "shift+tab" });
    try expect(stage.has_focus(s.radio.view(), gpuzi.controls_key), "shift+tab goes back");
}

fn mouse_only(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    // The first frames, before anybody does anything.
    try stage.run(&.{});
    const s = stage.state();
    const control = gpuzi.controls_key;
    try stage.click(s.button.view(), control);
    try expect(stage.state().pressed == 1, "a click presses the button");
    try stage.click(s.check_box.view(), control);
    try stage.click(s.switch_.view(), control);
    try expect(stage.read(s.check_box).state.is_on, "a click checks the box");
    try expect(stage.read(s.switch_).state.is_on, "a click turns the switch on");
    // The choices have keys after the one of the group.
    try stage.click(s.radio.view(), 2 + 2);
    try expect(stage.read(s.radio).state.chosen == 2, "a click chooses in the group");
    // Held and dragged past the right end, and let go there.
    const middle = try stage.place(s.slider.view(), control, 0.5);
    try stage.run(&.{
        .{ .pointer_entered = .{ .x = middle[0], .y = middle[1] } },
        .{ .button_pressed = .left },
        .{ .pointer_moved = .{ .x = middle[0] + 400, .y = middle[1] + 30 } },
        .{ .button_released = .left },
    });
    try expect(stage.read(s.slider).state.value == 100, "a drag moves the slider to its end");
    try stage.click(s.select.view(), control);
    const list = stage.read(s.select).state.list orelse return error.ListNotOpen;
    try stage.click(list.view(), 2 + 3);
    try expect(stage.read(s.select).state.chosen == 3, "a click on the list chooses");
    try expect(stage.read(s.select).state.list == null, "the list closes after choosing");
    try stage.click(s.field.view(), gpuzi.TextField.key);
    try expect(stage.has_focus(s.field.view(), gpuzi.TextField.key), "a click gives the focus");
    // What the app wrote in the area is selected and scrolled with the mouse.
    {
        var lease = stage.ui.lease(s.area).?;
        defer lease.release();
        const lines = "one two three\n2\n3\n4\n5\n6\n7\n8\n9\nten";
        try lease.value.set_text(&lease.context, lines);
    }
    try stage.run(&.{.pointer_left});
    const area = s.area.view();
    const id: gpuzi.ElementId = .{ .view = area, .key = gpuzi.TextArea.key };
    const bounds = stage.ui.inner.frame_of(.main).bounds(id).?;
    // The second word of the first row, which starts after "one ".
    const word: [2]f32 = .{ bounds.x + 8 + 40, bounds.y + 6 + 9 };
    try stage.click_at(word, 2);
    const selected = stage.read(s.area).data.editor.selected();
    try expect(std.mem.eql(u8, selected, "two"), "two clicks select a word in the area");
    const box_id: gpuzi.ElementId = .{ .view = area, .key = gpuzi.TextArea.box_key };
    const box = stage.ui.inner.frame_of(.main).tree.scrolls.find(box_id);
    try expect(box.?.down.offset == 0, "the area starts at its top");
    try stage.run(&.{
        .{ .pointer_entered = .{ .x = word[0], .y = word[1] } },
        .{ .scrolled = .{ .x = 0, .y = 60 } },
    });
    try expect(box.?.down.offset > 0, "the wheel scrolls the area");
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        ledger_path = words[2];
    } else if (words.len != 1) return error.WrongArguments;
    var debug: std.heap.DebugAllocator(.{}) = .init;
    try keyboard_only(debug.allocator());
    std.debug.print("gallery: every control answers to the keyboard alone\n", .{});
    try mouse_only(debug.allocator());
    std.debug.print("gallery: every control answers to the mouse alone\n", .{});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    const checks = [_][]const u8{ "gallery.keyboard_only", "gallery.mouse_only" };
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}
