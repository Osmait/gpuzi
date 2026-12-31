//! A long list as a screen reader goes through it, one question for each row. The questions and
//! the answers are the messages of AT-SPI, without a bus on the other side.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const Answers = @import("answers.zig").Answers;
const HeadlessApp = @import("../headless_app.zig").HeadlessApp;
const Seen = @import("answers.zig").Seen;
const Ui = @import("../ui.zig").Ui;
const files = @import("test_fonts");
const names = @import("names.zig");
const stdx = @import("stdx");
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const rows = 200;

const List = struct {
    state: struct {
        chosen: ?u32 = null,
        /// Every row from this one on is chosen too.
        chosen_from: u32 = rows,
        /// The name of the list is a long text, and the first row has two.
        is_long: bool = false,
    } = .{},

    const key = 1;
    const words: [1_200]u8 = @splat('w');

    pub fn describe(list: *const List, _: *const core.Context(List), builder: *core.Builder) !void {
        try builder.open(.{});
        const name = if (list.state.is_long) &words ++ "THE END" else "Files";
        try builder.leaf(.{ .text = .{ .bytes = name } });
        try builder.open(.{ .key = key, .keys = &.{ .takes_focus = true } });
        try builder.say(.{ .role = .list });
        for (0..rows) |index| {
            const row: u32 = @intCast(index);
            const is_chosen = row == list.state.chosen or row >= list.state.chosen_from;
            const said: core.Access = .{
                .role = .list_item,
                .states = .{ .is_chosen = is_chosen },
            };
            if (row == 0 and list.state.is_long) {
                try builder.open(.{});
                try builder.say(said);
                try builder.leaf(.{ .text = .{ .bytes = &words } });
                try builder.leaf(.{ .text = .{ .bytes = "THE LAST" } });
                builder.close();
                continue;
            }
            try builder.leaf(.{ .text = .{ .bytes = "x" } });
            try builder.say(said);
        }
        builder.close();
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    list: core.Entity(List),
    letters: core.PlainText = .{},
    bus: platform.Bus,
    windows: [platform.windows_max]?Seen = @splat(null),
    time_ns: u64 = 0,

    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.* = .{ .ui = undefined, .app = undefined, .list = undefined, .bus = undefined };
        case.ui = try .init(allocator, .{
            .entities = &.{.of(List, 1)},
            .limits = .{ .nodes = 256, .text_size = 4_096, .glyphs = 8_192, .keys = 4 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer case.ui.deinit(allocator);
        case.ui.frame_of(.main).text_maker = case.letters.maker();
        case.list = try case.ui.store.create(List, .{});
        case.ui.show(case.list);
        case.ui.store.ask_focus(case.list, List.key);
        const size: platform.Size = .{ .width = 100, .height = 100 };
        case.app = try .init(allocator, .{ .size = size });
        errdefer case.app.deinit(allocator);
        case.bus = try .init(allocator, .{});
        // Nobody is there. What it would send stays, and is read from there.
        case.bus.state = .open;
        try case.show(.{});
    }

    fn deinit(case: *Case) void {
        case.bus.deinit(std.testing.allocator);
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn show(case: *Case, state: @FieldType(List, "state")) !void {
        {
            var lease = case.ui.store.lease(case.list).?;
            defer lease.release();
            lease.value.state = state;
            lease.context.notify();
        }
        case.time_ns += 1_000_000_000;
        try case.app.run(case.ui.view(), &.{
            .{ .time_ns = case.time_ns, .event = .{ .input = .focus_gained } },
            .{ .time_ns = case.time_ns + 1 },
            .{ .time_ns = case.time_ns + 2 },
        });
        case.windows[0] = .{ .reading = case.ui.read(.main).?, .title = "Files" };
    }

    fn reading(case: *Case) *const core.Reading {
        return &case.windows[0].?.reading;
    }

    /// The thing that has the rows.
    fn list_in(case: *Case) core.Thing {
        var inside = case.reading().children(case.reading().window());
        while (inside.next()) |child| {
            if (case.reading().access(child).role == .list) return child;
        }
        unreachable;
    }

    /// The end of what is answered, where the only value of these questions is.
    fn ask(case: *Case, thing: core.Thing, comptime method: []const u8, index: ?i32) []const u8 {
        const number: i32 = index orelse 0;
        return case.send(thing, .{
            .interface = "org.a11y.atspi.Accessible",
            .member = method,
            .signature = if (index != null) "i" else "",
            .body = std.mem.asBytes(&number)[0..if (index != null) 4 else 0],
        });
    }

    fn ask_name(case: *Case, thing: core.Thing) []const u8 {
        // Two texts, each one with its size before it and a zero after it.
        const interface = "org.a11y.atspi.Accessible";
        const body = std.mem.toBytes(@as(u32, interface.len)) ++ interface.* ++ "\x00\x00\x00" ++
            std.mem.toBytes(@as(u32, 4)) ++ "Name\x00";
        comptime stdx.assert((4 + interface.len + 3) % 4 == 0);
        const answer = case.send(thing, .{
            .interface = "org.freedesktop.DBus.Properties",
            .member = "Get",
            .signature = "ss",
            .body = body,
        });
        return answer[0 .. answer.len - 1];
    }

    const Question = struct {
        interface: []const u8,
        member: []const u8,
        signature: []const u8,
        body: []const u8,
    };

    fn send(case: *Case, thing: core.Thing, question: Question) []const u8 {
        var id: i32 = 0;
        var answers: Answers = .{
            .bus = &case.bus,
            .parent = .{ .name = "", .path = names.nothing_path },
            .name = "Files",
            .windows = &case.windows,
            .active = .main,
            .id = &id,
        };
        case.bus.out_start = 0;
        case.bus.out_end = 0;
        var room: names.Room = undefined;
        answers.answer(&.{
            .head = .{
                .kind = .call,
                .serial = 1,
                .path = names.path_of(&room, .{ .thing = .{ .window = .main, .thing = thing } }),
                .interface = question.interface,
                .member = question.member,
                .signature = question.signature,
            },
            .body = platform.BusReader.init(
                question.body,
                question.signature,
                @import("builtin").cpu.arch.endian(),
            ).?,
        });
        return case.bus.out[0..case.bus.out_end];
    }

    fn walked(case: *Case) u64 {
        return case.ui.frame_of(.main).update.nodes_walked;
    }
};

fn states_in(answer: []const u8) names.States {
    return .{ .bits = std.mem.readInt(u64, answer[answer.len - 8 ..][0..8], .native) };
}

/// The paths of both are the same one.
fn expect_thing(answer: []const u8, thing: ?core.Thing) !void {
    var room: names.Room = undefined;
    const path = if (thing) |some|
        names.path_of(&room, .{ .thing = .{ .window = .main, .thing = some } })
    else
        names.nothing_path;
    try expect(std.mem.endsWith(u8, answer[0 .. answer.len - 1], path));
}

test "at-spi: the state and the place of each row are the ones of the walk, which is one" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    for ([_]@FieldType(List, "state"){
        .{},
        .{ .chosen = 0 },
        .{ .chosen = rows - 1 },
        // All that are chosen could be the one that the person is at, and the first one is.
        .{ .chosen_from = rows / 2 },
    }) |state| {
        try case.show(state);
        const list = case.list_in();
        const wanted = state.chosen orelse
            if (state.chosen_from < rows) state.chosen_from else null;
        var things: [rows]core.Thing = undefined;
        var inside = case.reading().children(list);
        for (&things) |*thing| thing.* = inside.next().?;
        try expect_equal(null, inside.next());
        const before = case.walked();
        for (&things, 0..) |thing, index| {
            const row: u32 = @intCast(index);
            const states = states_in(case.ask(thing, "GetState", null));
            try expect_equal(row == wanted, states.has(.focused));
        }
        try expect_equal(wanted == null, states_in(case.ask(list, "GetState", null)).has(.focused));
        for (&things, 0..) |thing, row| {
            try expect_thing(case.ask(list, "GetChildAtIndex", @intCast(row)), thing);
            const index = case.ask(thing, "GetIndexInParent", null);
            try expect_equal(row, std.mem.readInt(u32, index[index.len - 4 ..][0..4], .native));
        }
        // Once for each kind of question, and what there is before the first row.
        try expect(case.walked() - before <= 3 * rows + 16);
        // Not in order: from the end, past it, and before the first one.
        for ([_]i32{ rows - 1, 3, rows - 2, 0 }) |row| {
            const thing = things[@intCast(row)];
            try expect_thing(case.ask(list, "GetChildAtIndex", row), thing);
            const other = things[@intCast(rows - 1 - row)];
            const index = case.ask(other, "GetIndexInParent", null);
            const said = std.mem.readInt(i32, index[index.len - 4 ..][0..4], .native);
            try expect_equal(rows - 1 - row, said);
        }
        for ([_]i32{ rows, std.math.maxInt(i32), -1 }) |row| {
            try expect_thing(case.ask(list, "GetChildAtIndex", row), null);
        }
    }
}

test "at-spi: a long text, and a row with long texts, are said to their end" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show(.{ .is_long = true });
    const reading = case.reading();
    var inside = reading.children(reading.window());
    const label = inside.next().?;
    try expect_equal(.label, reading.access(label).role);
    try expect(std.mem.endsWith(u8, case.ask_name(label), &List.words ++ "THE END"));
    inside = reading.children(case.list_in());
    try expect(std.mem.endsWith(u8, case.ask_name(inside.next().?), &List.words ++ " THE LAST"));
}
