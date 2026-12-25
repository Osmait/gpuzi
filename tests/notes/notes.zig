//! The editor of notes of phase 8 used as a person would, once with the keyboard and nothing else
//! and once with the mouse and nothing else (G8.1). It has a title bar of its own.
//!
//! notes [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const files = @import("test_fonts");
const view = @import("notes_view");
const Stage = @import("stage").Stage(view.Notes);

/// Each system goes by words with another key.
const is_mac = @import("builtin").os.tag.isDarwin();
const select_word_left = if (is_mac) "alt+shift+left" else "ctrl+shift+left";

const given: []const []const u8 = &.{
    "# First\none two three",
    "Second\nwith **bold** words",
    "Third",
};

fn open(gpa: std.mem.Allocator) !Stage {
    const room: view.Room = .{ .notes_max = 8, .note_bytes_max = 4 << 10 };
    var options = view.options(room);
    options.fonts = .{ .families = &.{ latin, latin, latin, latin } };
    var ui: gpuzi.Ui = try .init(gpa, options);
    errdefer ui.deinit(gpa);
    const notes = try view.create_notes(&ui, gpa, room, given);
    ui.show(notes);
    const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
        .size = view.size,
        .has_title_bars = false,
    });
    return .{ .ui = ui, .app = app, .root = notes };
}

const latin: gpuzi.FontFamily = .{ .name = "sans", .bytes = files.latin };

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("notes: not so: {s}\n", .{what});
    return error.CheckFailed;
}

/// What is written, and what the book of the app has.
fn expect_note(stage: *const Stage, wanted: []const u8) !void {
    const written = stage.read(stage.state().area).text();
    const kept = book_of(stage).chosen_text();
    if (std.mem.eql(u8, written, wanted) and std.mem.eql(u8, kept, wanted)) return;
    std.debug.print("notes: \"{s}\" is written, \"{s}\" is kept, and not \"{s}\"\n", .{
        written,
        kept,
        wanted,
    });
    return error.CheckFailed;
}

fn book_of(stage: *const Stage) *const @TypeOf(stage.read(stage.root).data.book.*) {
    return stage.read(stage.root).data.book;
}

fn expect_asked(stage: *const Stage, wanted: gpuzi.WindowCommand) !void {
    for (stage.app.commands[0..stage.app.command_count]) |asked| {
        if (std.meta.eql(asked.what, wanted)) return;
    }
    std.debug.print("notes: the window was not asked for {t}\n", .{wanted});
    return error.CheckFailed;
}

fn keyboard_only(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.run(&.{});
    const s = stage.state();
    // From note to note, and the menu of one of them.
    try stage.keys(&.{ "ctrl+l", "down" });
    try expect(stage.has_focus(s.list.view(), view.NoteList.list_key), "ctrl+l goes to the list");
    try expect_note(&stage, given[1]);
    try stage.keys(&.{ "menu", "down", "enter" });
    try expect(book_of(&stage).count == 4, "the menu of a note duplicates it");
    try stage.keys(&.{ "end", "home", "ctrl+delete" });
    try expect(book_of(&stage).count == 3, "ctrl+delete deletes the note");
    // A new one, with words of several styles.
    try stage.keys(&.{"ctrl+n"});
    try stage.type_text("My day");
    try stage.keys(&.{"ctrl+t"});
    try stage.keys(&.{ "end", "enter" });
    try stage.type_text("very good");
    try stage.keys(&.{ select_word_left, "ctrl+b" });
    try expect_note(&stage, "# My day\nvery **good**");
    try stage.keys(&.{"ctrl+b"});
    try expect_note(&stage, "# My day\nvery good");
    try stage.keys(&.{"primary+z"});
    try expect_note(&stage, "# My day\nvery **good**");
    // Every menu of the bar, from the first one.
    try stage.keys(&.{ "ctrl+l", "shift+tab" });
    try expect(!stage.has_focus(s.list.view(), view.NoteList.list_key), "shift+tab goes back");
    var steps: u32 = 0;
    while (!stage.has_focus(s.view.view(), gpuzi.controls_key)) : (steps += 1) {
        try expect(steps < 16, "shift+tab gets to the menus");
        try stage.keys(&.{"shift+tab"});
    }
    try stage.keys(&.{ "enter", "right", "down", "down", "enter" });
    try expect(stage.state().chosen_size == 2, "the menu inside the menu changes the size");
    try expect(stage.read(s.view).state.opened == null, "every menu closes after choosing");
    try expect(stage.has_focus(s.view.view(), gpuzi.controls_key), "and the focus goes back");
    try stage.keys(&.{"f11"});
    try expect_asked(&stage, .{ .full_screen = true });
    try stage.keys(&.{ "f11", "shift+tab", "shift+tab", "space", "up", "enter" });
    try expect_asked(&stage, .close);
}

fn mouse_only(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.run(&.{});
    const s = stage.state();
    const row_key = view.NoteList.row_key;
    const list = s.list.view();
    try stage.click(list, row_key + 1);
    try expect_note(&stage, given[1]);
    // The right button chooses the note under it, and its menu is about that one.
    const row = try stage.place(list, row_key + 2, 0.4);
    try stage.run(&.{
        .{ .pointer_entered = .{ .x = row[0], .y = row[1] } },
        .{ .button_pressed = .right },
        .{ .button_released = .right },
    });
    try expect_note(&stage, given[2]);
    const menu = (stage.read(s.list_menu).state.opened orelse return error.MenuNotOpen).menu;
    // The keys of the entries come after the one of the menu, and there is a line before the last.
    try stage.click(menu.view(), gpuzi.controls_key + 1 + 3);
    try expect(book_of(&stage).count == 2, "the menu of a note deletes it");
    try stage.click(list, row_key);
    // Two clicks select a word, and a button changes it.
    const area = s.area.view();
    const id: gpuzi.ElementId = .{ .view = area, .key = gpuzi.TextArea.key };
    const bounds = stage.ui.inner.frame_of(.main).bounds(id).?;
    // In the second line, under a heading that is 36 points tall. Around the text there are 28
    // points at each side and 20 above it.
    const word: [2]f32 = .{ bounds.x + 28 + 12, bounds.y + 20 + 36 + 11 };
    try stage.click_at(word, 2);
    try expect(std.mem.eql(u8, stage.read(s.area).data.editor.selected(), "one"), "a word");
    try stage.click(button_of(&stage, .italic), gpuzi.controls_key);
    try expect_note(&stage, "# First\n_one_ two three");
    try expect(stage.has_focus(area, gpuzi.TextArea.key), "a button leaves the focus in the note");
    // What a button does is said when the pointer rests on it.
    const tip = s.buttons[0];
    try stage.rest_at(try stage.place(button_of(&stage, .new), gpuzi.controls_key, 0.5));
    try expect(stage.read(tip).state.bubble != null, "the tooltip appears");
    try stage.click(button_of(&stage, .new), gpuzi.controls_key);
    try expect(stage.read(tip).state.bubble == null, "a press takes the tooltip away");
    try expect(book_of(&stage).count == 3, "the button starts a note");
    // The menu inside the menu, without a key.
    try stage.click(s.view.view(), gpuzi.controls_key);
    const outer = (stage.read(s.view).state.opened orelse return error.MenuNotOpen).menu;
    try stage.rest_at(try stage.place(outer.view(), gpuzi.controls_key + 1, 0.5));
    const inner = stage.read(outer).state.child orelse return error.SubmenuNotOpen;
    try stage.click(inner.menu.view(), gpuzi.controls_key + 1);
    try expect(stage.state().chosen_size == 0, "the menu inside the menu changes the size");
    // The bar of the window: the keys of its buttons are 2, 3 and 4.
    try stage.click(s.title_bar.view(), 3);
    try expect_asked(&stage, .{ .maximize = true });
    // The window is as large as the screen now, and its button is somewhere else.
    try stage.run(&.{.pointer_left});
    try stage.click(s.title_bar.view(), 4);
    try expect_asked(&stage, .close);
}

fn button_of(stage: *const Stage, command: view.Command) @TypeOf(stage.root.view()) {
    for (view.buttons, stage.state().buttons) |button, tip| {
        if (button.command == command) return stage.read(tip).data.content;
    }
    unreachable;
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
    std.debug.print("notes: written, styled and deleted with the keyboard alone\n", .{});
    try mouse_only(debug.allocator());
    std.debug.print("notes: the same with the mouse alone\n", .{});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    const checks = [_][]const u8{ "notes.keyboard_only", "notes.mouse_only" };
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}
