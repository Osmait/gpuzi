//! The inspector over the chat of phase 10 (X1). Every element of the window has to say the line
//! of the code that opens it, which is looked for in the files. Then it is used as a person would,
//! with the keyboard and with the mouse, and the app has to stay as it was.
//!
//! inspector [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const files = @import("test_fonts");
const view = @import("chat_view");
const Stage = @import("stage").Stage(view.Chat);

const messages = [_]view.Message{
    .{ .is_mine = false, .what = .chart },
    .{ .is_mine = true, .what = .{ .words = "I would have said less." } },
    .{ .is_mine = false, .what = .{ .photo = 2 } },
};

/// Where the last press of Enter wanted to go.
var opened_line: u32 = 0;

fn note_opened(file: []const u8, line: u32) void {
    if (std.mem.endsWith(u8, file, "chat_view.zig")) opened_line = line;
}

fn open(gpa: std.mem.Allocator) !Stage {
    var options = view.options(.{});
    options.fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} };
    options.inspector = .{ .on_open = &note_opened };
    var ui: gpuzi.Ui = try .init(gpa, options);
    errdefer ui.deinit(gpa);
    const chat = try view.create_chat(&ui, gpa, .{}, .{
        .messages = &messages,
        .chart = &.{ 0.2, 0.9, 0.4, 0.6 },
    });
    ui.show(chat);
    const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{ .size = view.size });
    return .{ .ui = ui, .app = app, .root = chat };
}

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("inspector: not so: {s}\n", .{what});
    return error.CheckFailed;
}

const Sources = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    read: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn line_of(sources: *Sources, path: []const u8, line: u32) ![]const u8 {
        const found = try sources.read.getOrPut(sources.arena, path);
        if (!found.found_existing) {
            const limit: std.Io.Limit = .limited(1 << 20);
            const cwd = std.Io.Dir.cwd();
            found.value_ptr.* = try cwd.readFileAlloc(sources.io, path, sources.arena, limit);
        }
        var lines = std.mem.splitScalar(u8, found.value_ptr.*, '\n');
        for (1..line) |_| _ = lines.next();
        return lines.next() orelse error.NoSuchLine;
    }
};

/// Goes through the whole window, also through the views of the library.
fn every_element(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io) !u32 {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.run(&.{});
    var sources: Sources = .{ .arena = arena, .io = io };
    const inspector = stage.ui.inner.inspector.?;
    const source = stage.ui.inner.store.source();
    const inspection = stage.ui.inner.frame_of(.main).inspect(source, inspector.origins) orelse
        return error.NothingToInspect;
    var count: u32 = 0;
    var files_seen: u32 = 0;
    var at = inspection.root();
    while (true) {
        count += 1;
        const place = inspector.lines.find(inspection.origin(at)) orelse return error.NoLine;
        const line = try sources.line_of(place.file, place.line);
        const opens = std.mem.indexOf(u8, line, ".open") != null or
            std.mem.indexOf(u8, line, ".leaf") != null;
        if (!opens) {
            std.debug.print("inspector: {s}:{d}: {s}\n", .{ place.file, place.line, line });
            return error.AnotherLine;
        }
        files_seen = sources.read.count();
        at = inspection.first_inside(at) orelse next: {
            var one = at;
            while (inspection.next(one) == null) {
                one = inspection.outer(one) orelse {
                    try expect(files_seen >= 3, "there are views of the app and of the library");
                    return count;
                };
            }
            break :next inspection.next(one).?;
        };
    }
}

fn report_of(stage: *const Stage) @TypeOf(stage.ui.inner.inspector.?.report) {
    return stage.ui.inner.inspector.?.report;
}

fn title_is(stage: *const Stage, wanted: []const u8) bool {
    return std.mem.eql(u8, report_of(stage).title, wanted);
}

fn with_keyboard(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.run(&.{});
    const shapes = stage.ui.inner.frame_of(.main).scene.items();
    const before = try gpa.dupe(u8, std.mem.sliceAsBytes(shapes));
    defer gpa.free(before);
    const nodes = stage.ui.inner.frame_of(.main).tree.node_slots.used();
    try stage.keys(&.{ "ctrl+shift+i", "down" });
    try expect(title_is(&stage, "chat_view.Chat · box"), "down goes to the outermost one");
    try expect(report_of(&stage).around_count == 0, "nothing is around it");
    try stage.keys(&.{ "down", "right", "down" });
    try expect(report_of(&stage).around_count == 2, "the arrows go inside and beside");
    try expect(std.mem.endsWith(u8, report_of(&stage).file, "chat_view.zig"), "it says the file");
    opened_line = 0;
    try stage.keys(&.{"enter"});
    try expect(opened_line == report_of(&stage).line and opened_line > 0, "enter opens the line");
    const place = try gpa.dupe(u8, report_of(&stage).place);
    defer gpa.free(place);
    try stage.keys(&.{ "left", "up" });
    try expect(report_of(&stage).around_count == 1, "and back out");
    // The app hears nothing of it, and is the same after it.
    try stage.type_text("lost");
    try expect(stage.read(stage.state().area).text().len == 0, "the app gets no letters");
    try stage.keys(&.{"escape"});
    try expect(stage.ui.inner.inspector.?.window == null, "escape turns it off");
    const after = std.mem.sliceAsBytes(stage.ui.inner.frame_of(.main).scene.items());
    try expect(std.mem.eql(u8, before, after), "what the app paints did not change");
    try expect(stage.ui.inner.frame_of(.main).tree.node_slots.used() == nodes, "nor what it has");
    try stage.keys(&.{ "ctrl+m", "primary+v" });
    try expect(std.mem.eql(u8, written(&stage), place), "and enter had copied the place");
}

/// A key turns it on. After that there is only the mouse.
fn with_mouse(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.keys(&.{"ctrl+shift+i"});
    const root = stage.root.view();
    const photo = try stage.place(root, view.Chat.message_key + 2, 0.1);
    try stage.run(&.{.{ .pointer_entered = .{ .x = photo[0], .y = photo[1] } }});
    try expect(title_is(&stage, "image"), "the photo is under the pointer");
    try stage.click_at(photo, 1);
    try expect(stage.state().opened == null, "the app does not open it");
    const send = try stage.place(stage.state().send.view(), gpuzi.controls_key, 0.5);
    try stage.run(&.{.{ .pointer_entered = .{ .x = send[0], .y = send[1] } }});
    try expect(title_is(&stage, "image"), "a click holds it");
    // The first one around it, in the panel.
    const panel = stage.ui.inner.inspector.?.panel.view();
    const row = stage.ui.inner.inspector.?.frame.bounds(.{ .view = panel, .key = 10 }) orelse
        return error.NotShown;
    try stage.click_at(.{ row.x + 20, row.y + row.height / 2 }, 1);
    try expect(title_is(&stage, "button"), "a click in the panel goes out of it");
    try stage.click_at(send, 1);
    try stage.run(&.{.{ .pointer_entered = .{ .x = send[0], .y = send[1] } }});
    try expect(report_of(&stage).around_count > 2, "another one lets it go");
    try expect(std.mem.endsWith(u8, report_of(&stage).file, "controls.zig"), "a control says so");
    var is_in_app = false;
    for (report_of(&stage).around[0..report_of(&stage).around_count]) |step| {
        is_in_app = is_in_app or std.mem.startsWith(u8, step.place, "chat_view.zig");
    }
    try expect(is_in_app, "and around it is the line of the app that put it there");
}

/// The limits and the largest views, and from one of them to where it was made.
fn memory_page(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.keys(&.{ "ctrl+shift+i", "m" });
    const memory = &report_of(&stage).memory;
    // The chat, its field and two buttons, of which only one is there without older messages.
    try expect(memory.view_count == 3, "every view is there");
    try expect(std.mem.endsWith(u8, memory.views[0].title, "Chat"), "the largest one goes first");
    var last: f32 = std.math.inf(f32);
    var has_drawing = false;
    for (memory.limits[0..memory.limit_count]) |taken| {
        try expect(taken.part <= last, "the fullest limit goes first");
        last = taken.part;
        const is_drawing = std.mem.eql(u8, taken.name, "drawings");
        has_drawing = has_drawing or (is_drawing and std.mem.eql(u8, taken.said, "1 of 256"));
    }
    try expect(has_drawing, "the chart is counted, with its limit");
    const inspector = stage.ui.inner.inspector.?;
    const row = inspector.frame.bounds(.{ .view = inspector.panel.view(), .key = 30 }) orelse
        return error.NotShown;
    try stage.click_at(.{ row.x + 20, row.y + row.height / 2 }, 1);
    try expect(title_is(&stage, "chat_view.Chat · box"), "a click on a view goes to it");
    try stage.keys(&.{"m"});
    try expect(report_of(&stage).memory.view_count == 3, "and m goes back to the memory");
}

fn count_of(stage: *const Stage) usize {
    return stage.read(stage.root).data.talk.messages().len;
}

fn written(stage: *const Stage) []const u8 {
    return stage.read(stage.state().area).text();
}

/// Writes and sends, goes back to before it, comes back, and then goes on from the past.
fn moments(gpa: std.mem.Allocator) !void {
    var stage = try open(gpa);
    defer stage.deinit(gpa);
    try stage.run(&.{});
    try stage.keys(&.{"ctrl+m"});
    try stage.type_text("wrong");
    try stage.keys(&.{"ctrl+enter"});
    try stage.type_text("x");
    try expect(count_of(&stage) == 4, "the message was sent");
    try stage.keys(&.{ "ctrl+shift+i", "t" });
    const seen = &report_of(&stage).moments;
    try expect(seen.seen + 1 == seen.count, "it starts at the last moment");
    try expect(std.mem.endsWith(u8, seen.said, "now"), "which is now");
    // Before the letter, and before sending.
    try stage.keys(&.{ "left", "left" });
    try expect(count_of(&stage) == 3, "the message is not sent yet");
    try expect(std.mem.eql(u8, written(&stage), "wrong"), "and it is written in the field");
    try stage.keys(&.{ "left", "left", "left", "left", "left" });
    try expect(written(&stage).len == 0, "before the first letter there is none");
    try stage.type_text("lost");
    try expect(written(&stage).len == 0, "the app hears nothing at another moment");
    try stage.keys(&.{"end"});
    try expect(count_of(&stage) == 4, "the last moment has everything again");
    try expect(std.mem.eql(u8, written(&stage), "x"), "also what was written after it");
    try stage.keys(&.{ "home", "escape" });
    try expect(count_of(&stage) == 4, "escape comes back to now");
    // From just before sending, something else.
    try stage.keys(&.{ "ctrl+shift+i", "t", "left", "left", "enter" });
    try expect(stage.ui.inner.inspector.?.window == null, "enter goes on, without the inspector");
    try expect(count_of(&stage) == 3, "from before the message");
    try stage.keys(&.{ "ctrl+m", "backspace", "ctrl+enter" });
    const talk = stage.read(stage.root).data.talk.messages();
    try expect(talk.len == 4, "and the app works as always");
    try expect(std.mem.eql(u8, talk[3].what.words, "wron"), "with what was changed");
    // With the mouse, and closing the window there.
    try stage.keys(&.{ "ctrl+shift+i", "t" });
    const inspector = stage.ui.inner.inspector.?;
    const row = inspector.frame.bounds(.{ .view = inspector.panel.view(), .key = 50 }) orelse
        return error.NotShown;
    try stage.click_at(.{ row.x + 20, row.y + row.height / 2 }, 1);
    try expect(count_of(&stage) == 3, "a click goes to the moment before");
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var debug: std.heap.DebugAllocator(.{}) = .init;
    const count = try every_element(debug.allocator(), arena, init.io);
    std.debug.print("inspector: {d} elements say the line that opens them\n", .{count});
    try with_keyboard(debug.allocator());
    std.debug.print("inspector: used with the keyboard, and the app is the same\n", .{});
    try with_mouse(debug.allocator());
    std.debug.print("inspector: used with the mouse\n", .{});
    try memory_page(debug.allocator());
    std.debug.print("inspector: it says what each view takes\n", .{});
    try moments(debug.allocator());
    std.debug.print("inspector: the app goes back, and goes on from there\n", .{});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        try ledger.write(init.io, words[2], &.{
            "inspector.every_element_has_its_line",
            "inspector.with_the_keyboard",
            "inspector.with_the_mouse",
            "inspector.memory",
            "inspector.moments",
        });
    } else if (words.len != 1) return error.WrongArguments;
}
