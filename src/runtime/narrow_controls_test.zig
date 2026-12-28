//! The controls in a place that is narrower than what they say. Each letter is 5 wide and 10 tall.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;

const theme: elements.Theme = .{ .text = .{ .size = 10, .line_height = 1 } };

/// 24 letters.
const label = "Send me the news by mail";

const Narrow = struct {
    state: struct { view: stdx.Handle, width: f32 },

    pub fn describe(page: *const Narrow, _: *const core.Context(Narrow), b: *core.Builder) !void {
        try b.open(.{ .style = .{ .align_items = .start } });
        try b.open(.{ .style = .{ .width = .{ .points = page.state.width } } });
        try b.leaf(.{ .view = page.state.view });
        b.close();
        b.close();
    }
};

const Painted = struct {
    boxes: [16][4]f32,
    box_count: u32,
    /// Where the last letter ends.
    letters_right: f32,

    fn all(painted: *const Painted) []const [4]f32 {
        return painted.boxes[0..painted.box_count];
    }
};

fn paint(comptime Control: type, control: Control, width: f32) !Painted {
    const allocator = std.testing.allocator;
    var letters: core.PlainText = .{};
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Narrow, 1), .of(Control, 1) },
        .limits = .{ .nodes = 64, .text_size = 512, .glyphs = 1_024, .keys = 8 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    ui.frame_of(.main).text_maker = letters.maker();
    const entity = try ui.store.create(Control, control);
    const state: @FieldType(Narrow, "state") = .{ .view = entity.view(), .width = width };
    ui.show(try ui.store.create(Narrow, .{ .state = state }));
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 400, .height = 300 } });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 20_000_000 } });
    var painted: Painted = .{ .boxes = undefined, .box_count = 0, .letters_right = 0 };
    for (app.shown()) |primitive| {
        const box = primitive.bounds;
        if (primitive.kind == .letter or primitive.kind == .striped_letter) {
            painted.letters_right = @max(painted.letters_right, box[0] + box[2]);
            continue;
        }
        painted.boxes[painted.box_count] = box;
        painted.box_count += 1;
    }
    return painted;
}

test "controls: a check box with a long label keeps its box" {
    const check = try paint(elements.CheckBox, .{
        .data = .{ .label = label, .theme = theme },
    }, 100);
    try std.testing.expectEqual(1, check.box_count);
    try std.testing.expectEqual([4]f32{ 0, 0, 18, 18 }, check.boxes[0]);
}

test "controls: a switch with a long label is as wide as the others" {
    const all = try paint(elements.Switch, .{
        .data = .{ .label = label, .theme = theme },
    }, 100);
    // 32.4, which starts and ends on whole pixels.
    try std.testing.expectEqual(32, all.boxes[0][2]);
    try std.testing.expectEqual(12, all.boxes[1][2]);
}

test "controls: a select keeps a long option and its arrow inside" {
    const select = try paint(elements.Select, .{
        .data = .{ .options = &.{label}, .width = 100, .theme = theme },
    }, 300);
    for (select.all()) |box| try std.testing.expect(box[0] + box[2] <= 100);
    // The arrow is 6 wide and ends 12 before the edge.
    try std.testing.expect(select.letters_right <= 100 - 12 - 6);
}

/// What is painted besides the letters is the same, whatever it says and however narrow it is.
fn expect_marks(comptime Control: type, plain: Control, long: Control, width: f32) !void {
    const wanted = try paint(Control, plain, 400);
    const found = try paint(Control, long, width);
    try std.testing.expect(wanted.box_count > 0);
    try std.testing.expectEqualSlices([4]f32, wanted.all(), found.all());
}

fn expect_random_marks(prng: *stdx.Prng) !void {
    const said = label[0..prng.below(label.len + 1)];
    const width: f32 = @floatFromInt(prng.between(1, 200));
    const is_on = prng.chance(50);
    switch (prng.below(4)) {
        inline 0, 1 => |index| {
            const Control = if (index == 0) elements.CheckBox else elements.Switch;
            var plain: Control = .{ .data = .{ .label = "", .theme = theme } };
            plain.state.is_on = is_on;
            var long = plain;
            long.data.label = said;
            try expect_marks(Control, plain, long, width);
        },
        2 => {
            var plain: elements.RadioGroup = .{
                .data = .{ .options = &.{ "", "" }, .theme = theme },
            };
            plain.state.chosen = @intFromBool(is_on);
            var long = plain;
            const options = [2][]const u8{ said, label };
            long.data.options = &options;
            try expect_marks(elements.RadioGroup, plain, long, width);
        },
        else => {
            // Room for its padding, its arrow and a letter.
            const wide = @max(width, 60);
            const plain: elements.Select = .{
                .data = .{ .options = &.{"a"}, .width = wide, .theme = theme },
            };
            var long = plain;
            // One that says nothing.
            const options = [1][]const u8{if (said.len > 0) said else "a"};
            long.data.options = &options;
            try expect_marks(elements.Select, plain, long, width);
        },
    }
}

test "controls: the marks are the same whatever a control says and however narrow its place is" {
    for (0..200) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        try expect_random_marks(&prng);
    }
}
