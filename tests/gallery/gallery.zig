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

/// What tells a view, as `Entity.view` gives it.
const Handle = @TypeOf(@as(gpuzi.Entity(view.Gallery), undefined).view());

const Stage = struct {
    ui: gpuzi.Ui,
    app: gpuzi.HeadlessApp,
    gallery: gpuzi.Entity(view.Gallery),
    now_ns: u64 = 0,

    fn init(stage: *Stage, gpa: std.mem.Allocator) !void {
        var options = view.options;
        options.fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} };
        stage.* = .{ .ui = try .init(gpa, options), .app = undefined, .gallery = undefined };
        errdefer stage.ui.deinit(gpa);
        stage.gallery = try view.create(&stage.ui, gpa);
        stage.ui.show(stage.gallery);
        stage.app = try .init(gpa, .{ .size = view.size });
        // The first frames, before anybody does anything.
        try stage.run(&.{});
    }

    fn deinit(stage: *Stage, gpa: std.mem.Allocator) void {
        stage.app.deinit(gpa);
        stage.ui.deinit(gpa);
    }

    /// Each input with a few frames after it, and each key let go. Each run is a window of its
    /// own, which starts with the focus.
    fn run(stage: *Stage, inputs: []const gpuzi.Input) !void {
        var moments: [256]gpuzi.Moment = undefined;
        stage.now_ns += std.time.ns_per_ms;
        moments[0] = .{ .time_ns = stage.now_ns, .event = .{ .input = .focus_gained } };
        var count: u32 = 1;
        for (inputs) |input| {
            stage.now_ns += 20 * std.time.ns_per_ms;
            moments[count] = .{ .time_ns = stage.now_ns, .event = .{ .input = input } };
            count += 1;
            if (input == .key_pressed) {
                stage.now_ns += std.time.ns_per_ms;
                const released: gpuzi.Input = .{ .key_released = input.key_pressed.key };
                moments[count] = .{ .time_ns = stage.now_ns, .event = .{ .input = released } };
                count += 1;
            }
            for (0..3) |_| {
                stage.now_ns += std.time.ns_per_ms;
                moments[count] = .{ .time_ns = stage.now_ns };
                count += 1;
            }
        }
        try stage.app.run(stage.ui.view(), moments[0..count]);
    }

    fn keys(stage: *Stage, comptime strokes: []const []const u8) !void {
        var inputs: [strokes.len]gpuzi.Input = undefined;
        inline for (strokes, &inputs) |stroke, *input| input.* = key(stroke);
        try stage.run(&inputs);
    }

    fn type_text(stage: *Stage, comptime written: []const u8) !void {
        var inputs: [written.len]gpuzi.Input = undefined;
        inline for (written, &inputs) |letter, *input| input.* = .{ .key_pressed = .{
            .key = @fromBackingInt(30),
            .text = gpuzi.KeyText.of(&.{letter}).?,
        } };
        try stage.run(&inputs);
    }

    /// The middle of an element as it is seen, or of a part of it from its left.
    fn place(stage: *const Stage, handle: Handle, key_of: u64, part: f32) ![2]f32 {
        const bounds = stage.ui.frame.bounds(.{ .view = handle, .key = key_of }) orelse
            return error.NotShown;
        return .{ bounds.x + bounds.width * part, bounds.y + bounds.height / 2 };
    }

    fn click_at(stage: *Stage, at: [2]f32, count: u32) !void {
        var inputs: [8]gpuzi.Input = undefined;
        inputs[0] = .{ .pointer_entered = .{ .x = at[0], .y = at[1] } };
        for (0..count) |index| {
            inputs[1 + 2 * index] = .{ .button_pressed = .left };
            inputs[2 + 2 * index] = .{ .button_released = .left };
        }
        try stage.run(inputs[0 .. 1 + 2 * count]);
    }

    fn click(stage: *Stage, handle: Handle, key_of: u64) !void {
        try stage.click_at(try stage.place(handle, key_of, 0.5), 1);
    }

    fn state(stage: *const Stage) @FieldType(view.Gallery, "state") {
        return stage.ui.store.read(stage.gallery).?.state;
    }

    fn read(stage: *const Stage, entity: anytype) @TypeOf(stage.ui.store.read(entity).?) {
        return stage.ui.store.read(entity).?;
    }

    fn has_focus(stage: *const Stage, handle: Handle, key_of: u64) bool {
        const focus = stage.ui.frame.focus.current orelse return false;
        return std.meta.eql(focus, .{ .view = handle, .key = key_of });
    }
};

fn key(comptime stroke: []const u8) gpuzi.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(31),
        .stroke = gpuzi.stroke(stroke),
    } };
}

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("gallery: not so: {s}\n", .{what});
    return error.CheckFailed;
}

fn keyboard_only(gpa: std.mem.Allocator) !void {
    var stage: Stage = undefined;
    try stage.init(gpa);
    defer stage.deinit(gpa);
    const s = stage.state();
    try stage.keys(&.{ "tab", "enter", "space" });
    try expect(stage.state().pressed == 2, "enter and space press the button");
    try stage.keys(&.{ "tab", "space", "tab", "enter" });
    try expect(stage.read(s.check_box).state.on, "space checks the box");
    try expect(stage.read(s.switch_).state.on, "enter turns the switch on");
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
    try stage.keys(&.{ "up", "end", "shift+down", "ctrl+enter" });
    const notes = stage.read(s.area);
    try expect(std.mem.eql(u8, notes.text(), "one\ntwo"), "enter starts a line in the area");
    try expect(std.mem.eql(u8, notes.data.editor.selected(), "\ntwo"), "up and down move in it");
    try expect(stage.state().submitted == 2, "ctrl+enter sends the area");
    // And back, through all of them.
    try stage.keys(&.{ "shift+tab", "shift+tab", "shift+tab", "shift+tab" });
    try expect(stage.has_focus(s.radio.view(), gpuzi.controls_key), "shift+tab goes back");
}

fn mouse_only(gpa: std.mem.Allocator) !void {
    var stage: Stage = undefined;
    try stage.init(gpa);
    defer stage.deinit(gpa);
    const s = stage.state();
    const control = gpuzi.controls_key;
    try stage.click(s.button.view(), control);
    try expect(stage.state().pressed == 1, "a click presses the button");
    try stage.click(s.check_box.view(), control);
    try stage.click(s.switch_.view(), control);
    try expect(stage.read(s.check_box).state.on, "a click checks the box");
    try expect(stage.read(s.switch_).state.on, "a click turns the switch on");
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
        var lease = stage.ui.store.lease(s.area).?;
        defer lease.release();
        const lines = "one two three\n2\n3\n4\n5\n6\n7\n8\n9\nten";
        try lease.value.set_text(&lease.context, lines);
    }
    try stage.run(&.{.pointer_left});
    const area = s.area.view();
    const bounds = stage.ui.frame.bounds(.{ .view = area, .key = gpuzi.TextArea.key }).?;
    // The second word of the first row, which starts after "one ".
    const word: [2]f32 = .{ bounds.x + 8 + 40, bounds.y + 6 + 9 };
    try stage.click_at(word, 2);
    const selected = stage.read(s.area).data.editor.selected();
    try expect(std.mem.eql(u8, selected, "two"), "two clicks select a word in the area");
    const box = stage.ui.frame.tree.scrolls.find(.{ .view = area, .key = gpuzi.TextArea.box_key });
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
