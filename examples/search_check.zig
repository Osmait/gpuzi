//! Uses the search tool with the keyboard and nothing else, as G4.1 asks. There is no pointer in
//! the whole script.

const std = @import("std");
const gpuzi = @import("gpuzi");
const search_zig = @import("search.zig");
const Search = search_zig.Search;
const Tool = search_zig.Tool;

/// Each system deletes a word with another key.
const is_mac = @import("builtin").os.tag.isDarwin();
const delete_word = if (is_mac) stroke("alt+backspace") else stroke("ctrl+backspace");

const Desk = struct {
    tool: *Tool,
    app: gpuzi.testing.HeadlessApp,
    time_ns: u64 = 0,

    /// One key after another, each one let go, with time for a frame after each.
    fn press(desk: *Desk, keys: []const gpuzi.testing.KeyPress) !void {
        var script: [128]gpuzi.testing.Moment = undefined;
        for (&script) |*moment| {
            desk.time_ns += std.time.ns_per_ms;
            moment.* = .{ .time_ns = desk.time_ns };
        }
        script[2].event = .{ .input = .focus_gained };
        for (keys, 0..) |key, index| {
            script[4 + 4 * index].event = .{ .input = .{ .key_pressed = key } };
            script[5 + 4 * index].event = .{ .input = .{ .key_released = key.key } };
        }
        try desk.app.run(desk.tool.ui.view(), script[0 .. 8 + 4 * keys.len]);
        try desk.expect_row_seen();
    }

    fn write(desk: *Desk, comptime text: []const u8) !void {
        var keys: [text.len]gpuzi.testing.KeyPress = undefined;
        for (&keys, text) |*key, byte| key.* = letter(byte);
        try desk.press(&keys);
    }

    fn state(desk: *const Desk) *const Search {
        return desk.tool.ui.read(desk.tool.search).?;
    }

    fn expect(desk: *const Desk, matches: u32, selected: u32) !void {
        if (desk.state().state.matches_count != matches) return error.OtherMatches;
        if (desk.state().state.selected != selected) return error.OtherRow;
    }

    /// Wherever the keys go, the row that is chosen can be seen whole.
    fn expect_row_seen(desk: *const Desk) !void {
        if (desk.state().state.matches_count == 0) return;
        for (desk.app.shown()) |primitive| {
            if (!std.meta.eql(primitive.color, search_zig.chosen_fill)) continue;
            const top = primitive.bounds[1];
            const bottom = top + primitive.bounds[3];
            if (primitive.bounds[3] != search_zig.row_height) return error.OtherHeight;
            // The list moves in whole pixels, so half of one may be missing.
            const clip = primitive.clip;
            if (top < clip.top - 0.5 or bottom > clip.bottom + 0.5) return error.RowCut;
            return;
        }
        return error.RowNotSeen;
    }
};

fn letter(byte: u8) gpuzi.testing.KeyPress {
    return .{ .key = @fromBackingInt(30), .text = gpuzi.testing.KeyText.of(&.{byte}).? };
}

fn stroke(comptime text: []const u8) gpuzi.testing.KeyPress {
    return .{ .key = @fromBackingInt(31), .stroke = gpuzi.testing.stroke(text) };
}

pub fn check(init: std.process.Init, font_path: []const u8) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const limit: std.Io.Limit = .limited(16 << 20);
    const font = try std.Io.Dir.cwd().readFileAlloc(init.io, font_path, arena, limit);
    const tool = try arena.create(Tool);
    try tool.init(gpa, .{ .families = &.{.{ .name = "sans", .bytes = font }} });
    defer tool.deinit(gpa);
    var desk: Desk = .{ .tool = tool, .app = try .init(gpa, .{
        .size = .{ .width = 640, .height = 520 },
    }) };
    defer desk.app.deinit(gpa);

    // It writes at once, because the field has the focus.
    try desk.press(&.{});
    try desk.expect(search_zig.records_count, 0);
    try desk.write("hanoi");
    const hanoi = count_of(tool, "hanoi");
    try desk.expect(hanoi, 0);
    try desk.write(" sign");
    const both = count_of(tool, "Sign Hanoi");
    if (both == 0 or both >= hanoi) return error.BadSample;
    try desk.expect(both, 0);

    // Down, up and past both ends.
    try desk.press(&.{ stroke("down"), stroke("down"), stroke("up") });
    try desk.expect(both, 1);
    try desk.press(&.{stroke("enter")});
    const opened = desk.state().state.opened orelse return error.NotOpened;
    if (opened != desk.state().selected_record().?) return error.OpenedAnother;
    if (!tool.records.matches(opened, "hanoi sign")) return error.OpenedAnother;
    try desk.press(&.{ stroke("up"), stroke("up"), stroke("up") });
    try desk.expect(both, 0);

    // Clearing gives all of them back, and the ends of the list are one key away.
    try desk.press(&.{stroke("escape")});
    try desk.expect(search_zig.records_count, 0);
    try desk.press(&.{ stroke("ctrl+end"), stroke("down") });
    try desk.expect(search_zig.records_count, search_zig.records_count - 1);
    try desk.press(&.{ stroke("page_up"), stroke("page_up"), stroke("page_down") });
    const near_end = search_zig.records_count - 1 - search_zig.page_rows;
    try desk.expect(search_zig.records_count, near_end);
    try desk.press(&.{stroke("ctrl+home")});
    try desk.expect(search_zig.records_count, 0);

    // Correcting what was written, also when nothing matches.
    try desk.write("zzz");
    try desk.expect(0, 0);
    try desk.press(&.{ stroke("down"), stroke("enter"), delete_word });
    try desk.expect(search_zig.records_count, 0);
    if (desk.state().state.opened != opened) return error.OpenedNothing;
    try check_replay(init, font);
}

/// What was recorded in one tool ends the same in another one.
fn check_replay(init: std.process.Init, font: []const u8) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    var recording: gpuzi.testing.Recording = try .init(arena, 1 << 16);
    var shown: [2][]const gpuzi.testing.Primitive = undefined;
    for (&shown, 0..) |*primitives, round| {
        const tool = try arena.create(Tool);
        try tool.init(gpa, .{ .families = &.{.{ .name = "sans", .bytes = font }} });
        defer tool.deinit(gpa);
        var desk: Desk = .{ .tool = tool, .app = try .init(gpa, .{
            .size = .{ .width = 640, .height = 520 },
        }) };
        defer desk.app.deinit(gpa);
        if (round == 0) {
            desk.app.recording = &recording;
            const keys = [_]gpuzi.testing.KeyPress{ letter('h'), letter('a'), stroke("down") };
            try desk.press(&keys);
        } else try desk.app.replay(tool.ui.view(), try .load(recording.contents()));
        if (desk.state().state.selected != 1) return error.OtherRow;
        primitives.* = try arena.dupe(gpuzi.testing.Primitive, desk.app.shown());
    }
    const bytes = std.mem.sliceAsBytes(shown[0]);
    if (!std.mem.eql(u8, bytes, std.mem.sliceAsBytes(shown[1]))) return error.OtherPicture;
}

/// Looks at every record, without the tool.
fn count_of(tool: *const Tool, wanted: []const u8) u32 {
    var count: u32 = 0;
    for (0..search_zig.records_count) |record| {
        const name = tool.records.name(@intCast(record));
        var words = std.mem.splitScalar(u8, wanted, ' ');
        const is_there = while (words.next()) |word| {
            if (std.ascii.findIgnoreCase(name, word) == null) break false;
        } else true;
        count += @intFromBool(is_there);
    }
    return count;
}
