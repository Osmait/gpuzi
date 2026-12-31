//! An app with texts, from what a person does to the pixels that the graphics card would get.

const std = @import("std");
const core = @import("core");
const files = @import("test_fonts");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const text = @import("text");
const Drawings = @import("drawings.zig").Drawings;
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const png_reader = @import("app_fonts.zig").png_reader;
const Ui = @import("ui.zig").Ui;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// A number that goes up with each click, in a window of 100 x 40.
const Number = struct {
    const Context = core.Context(Number);

    state: struct { value: u32 = 7 } = .{},

    pub fn increment(number: *Number, context: *Context) void {
        number.state.value += 1;
        context.notify();
    }

    pub fn describe(number: *const Number, context: *const Context, builder: *core.Builder) !void {
        var buffer: [16]u8 = undefined;
        const bytes = std.fmt.bufPrint(&buffer, "n {d}", .{number.state.value}) catch unreachable;
        try builder.leaf(.{
            .text = .{ .bytes = bytes, .style = .{ .size = 20 } },
            .on_click = context.on(.increment),
        });
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    number: core.Entity(Number),

    fn init(scale_120: u32) !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Number, 1)},
            .limits = .{ .nodes = 4, .glyphs = 64 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const number = try ui.store.create(Number, .{});
        ui.show(number);
        const app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 100 * scale_120 / 120, .height = 40 * scale_120 / 120 },
            .scale_120 = scale_120,
            .primitives_max = 64,
        });
        return .{ .ui = ui, .app = app, .number = number };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn run(case: *Case, script: []const platform.Moment) !void {
        try case.app.run(case.ui.view(), script);
    }
};

const quiet: [3]platform.Moment = @splat(.{ .time_ns = 1 });

fn click(x: f32, y: f32) [3]platform.Moment {
    const inputs = [3]platform.Input{
        .{ .pointer_entered = .{ .x = x, .y = y } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    };
    var moments: [3]platform.Moment = undefined;
    for (inputs, &moments) |input, *moment| {
        moment.* = .{ .time_ns = 2, .event = .{ .input = input } };
    }
    return moments;
}

test "text: letters arrive as pictures on whole pixels, and a space is not one of them" {
    var case: Case = try .init(120);
    defer case.deinit();
    try case.run(&quiet);
    const letters = case.app.shown();
    try expect_equal(2, letters.len);
    for (letters) |letter| {
        try expect_equal(.letter, letter.kind);
        for (letter.bounds) |length| try expect_equal(@round(length), length);
        try expect(letter.bounds[0] >= 0 and letter.bounds[1] >= 0);
        try expect(letter.bounds[1] + letter.bounds[3] <= 28);
    }
    try expect(letters[0].bounds[0] + letters[0].bounds[2] < letters[1].bounds[0]);
}

test "text: a letter with stripes has three columns for each pixel, and stands in its place" {
    var case: Case = try .init(120);
    defer case.deinit();
    try case.run(&quiet);
    const plain = case.app.shown()[0];
    var other: Case = try .init(120);
    defer other.deinit();
    other.app.target.glyphs.is_striped = true;
    // The target checks that each one is whole and at its own size.
    try other.run(&quiet);
    const letters = other.app.shown();
    try expect_equal(2, letters.len);
    for (letters) |letter| {
        try expect_equal(.striped_letter, letter.kind);
        try expect_equal(3 * letter.bounds[2], letter.parameters[2]);
        try expect_equal(letter.bounds[3], letter.parameters[3]);
    }
    try expect(@abs(letters[0].bounds[0] - plain.bounds[0]) <= 1);
    try expect(@abs(letters[0].bounds[2] - plain.bounds[2]) <= 2);
}

test "text: letters that do not change have stripes only while their window is solid" {
    var case: Case = try .init(120);
    defer case.deinit();
    try case.run(&quiet);
    for ([_]bool{ true, false }) |is_striped| {
        // As the target does when the desktop is seen behind the window, or not any more.
        case.app.target.glyphs.is_striped = is_striped;
        try case.run(&(click(5, 10) ++ quiet));
        const wanted: scene.Kind = if (is_striped) .striped_letter else .letter;
        try expect_equal(2, case.app.shown().len);
        for (case.app.shown()) |shape| try expect_equal(wanted, shape.kind);
    }
}

test "text: a click changes one letter, and only that one is drawn again" {
    var case: Case = try .init(120);
    defer case.deinit();
    try case.run(&quiet);
    const before = case.app.shown()[0..2].*;
    const glyphs = &case.app.target.glyphs;
    const count_before = glyphs.atlas_of(.letter).count;
    // The space has no picture, and not even that has to be found out twice.
    try expect_equal(3, count_before);
    try case.run(&(quiet ++ click(5, 10) ++ quiet));
    try expect_equal(8, case.ui.store.read(case.number).?.state.value);
    const after = case.app.shown();
    try expect_equal(before[0], after[0]);
    try expect(!std.meta.eql(before[1], after[1]));
    // The eight. The letter, the space and the seven were there.
    try expect_equal(count_before + 1, glyphs.atlas_of(.letter).count);
}

test "text: on a screen of another scale letters are drawn larger, not stretched" {
    var one: Case = try .init(120);
    defer one.deinit();
    try one.run(&quiet);
    var other: Case = try .init(180);
    defer other.deinit();
    try other.run(&quiet);
    for (one.app.shown(), other.app.shown()) |small, large| {
        try expect_equal(large.parameters[2], large.bounds[2]);
        try expect_equal(large.parameters[3], large.bounds[3]);
        try std.testing.expectApproxEqAbs(small.bounds[3] * 1.5, large.bounds[3], 2);
    }
}

test "text: after losing the device the letters are drawn again" {
    for ([_]gpu.Recorder.Trouble{ .device_lost, .device_lost_later }) |trouble| {
        var case: Case = try .init(120);
        defer case.deinit();
        try case.run(&quiet);
        const before = case.app.shown()[0..2].*;
        case.app.target.trouble = trouble;
        case.app.target.trouble_count = 1;
        try case.run(&(quiet ++ quiet ++ quiet));
        try expect_equal(1, case.app.target.recovery_count);
        try expect_equal(before.len, case.app.shown().len);
        for (before, case.app.shown()) |letter, again| {
            try expect_equal(letter.bounds, again.bounds);
        }
    }
}

test "text: letters that do not fit in one frame come in the next ones" {
    var case: Case = try .init(120);
    defer case.deinit();
    const allocator = std.testing.allocator;
    case.app.target.deinit(allocator);
    // Room for one letter of 20 pixels in each frame.
    case.app.target = try .init(allocator, .{ .width = 100, .height = 40 }, 64, .{
        .letters_side = 64,
        .letters_max = 16,
        .pictures_side = 8,
        .pictures_max = 1,
        .upload_bytes = 200,
        .uploads_max = 8,
    });
    try case.run(&@as([12]platform.Moment, @splat(.{ .time_ns = 1 })));
    try expect_equal(2, case.app.shown().len);
    try expect(case.app.frame_count > 1);
    // And then it rests.
    const count = case.app.frame_count;
    try case.run(&@as([12]platform.Moment, @splat(.{ .time_ns = 1 })));
    try expect_equal(count + 1, case.app.frame_count);
}

const Smile = struct {
    const Context = core.Context(Smile);

    state: struct { size: f32, color: scene.Color = .{ .red = 0, .green = 0, .blue = 0 } },

    pub fn describe(smile: *const Smile, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{ .text = .{
            .bytes = "\u{1f600}",
            .style = .{ .size = smile.state.size, .color = smile.state.color },
        } });
    }
};

test "text: an emoji of any size is seen, in pieces when one frame does not bring it all" {
    const allocator = std.testing.allocator;
    for ([_]f32{ 160, 180, 300, 512 }, [_]bool{ false, true, true, true }) |size, is_cut| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Smile, 1)},
            .fonts = .{ .families = &.{.{ .name = "emoji", .bytes = files.emoji }} },
        });
        defer ui.deinit(allocator);
        const smile = try ui.store.create(Smile, .{ .state = .{ .size = size } });
        ui.show(smile);
        var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 900, .height = 900 } });
        defer app.deinit(allocator);
        const moments: [12]platform.Moment = @splat(.{ .time_ns = 1 });
        try app.run(ui.view(), &moments);
        // The pieces are one beside the other, and together as large as the emoji.
        const pieces = app.shown();
        try expect_equal(is_cut, pieces.len > 1);
        var box: scene.Clip = .from(rect_of(pieces[0]));
        var covered: f32 = 0;
        for (pieces) |piece| {
            const bounds = rect_of(piece);
            covered += bounds.width * bounds.height;
            box.left = @min(box.left, bounds.x);
            box.top = @min(box.top, bounds.y);
            box.right = @max(box.right, bounds.x + bounds.width);
            box.bottom = @max(box.bottom, bounds.y + bounds.height);
        }
        try expect_equal((box.right - box.left) * (box.bottom - box.top), covered);
        try expect(box.right - box.left >= size);
        // Painted again, everything is in the atlas already.
        const count = app.target.glyphs.atlas_of(.picture).count;
        {
            var lease = ui.store.lease(smile).?;
            defer lease.release();
            lease.value.state.color.red = 9;
            lease.context.notify();
        }
        try app.run(ui.view(), &quiet);
        try expect_equal(pieces.len, app.shown().len);
        try expect_equal(count, app.target.glyphs.atlas_of(.picture).count);
    }
}

fn rect_of(shape: scene.Primitive) scene.Rect {
    const bounds = shape.bounds;
    return .{ .x = bounds[0], .y = bounds[1], .width = bounds[2], .height = bounds[3] };
}

/// Two letters of 400 units.
const Huge = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Huge, _: *const core.Context(Huge), builder: *core.Builder) !void {
        try builder.leaf(.{ .text = .{ .bytes = "nn", .style = .{ .size = 400 } } });
    }
};

/// How far all that is shown reaches: left, top, right and bottom.
fn reach_at(scale_120: u32, kind: scene.Kind) ![4]f32 {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Huge, 1)},
        .limits = .{ .nodes = 4, .glyphs = 64 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Huge, .{}));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 1_000 * scale_120 / 120, .height = 600 * scale_120 / 120 },
        .scale_120 = scale_120,
        .primitives_max = 8_192,
    });
    defer app.deinit(allocator);
    try app.run(ui.view(), &(quiet ++ quiet));
    try expect(app.shown().len > 0);
    var reach: [4]f32 = .{ std.math.inf(f32), std.math.inf(f32), 0, 0 };
    for (app.shown()) |shape| {
        try expect_equal(kind, shape.kind);
        const x, const y, const width, const height = shape.bounds;
        reach = .{
            @min(reach[0], x),
            @min(reach[1], y),
            @max(reach[2], x + width),
            @max(reach[3], y + height),
        };
    }
    try expect_equal(0, ui.drawings.refused_count);
    return reach;
}

test "text: letters larger than any picture of them are as large as they are asked" {
    const small = try reach_at(120, .letter);
    const large = try reach_at(240, .strip);
    // The rows of a strip go in fours.
    for (small, large) |one, other| try std.testing.expectApproxEqAbs(one * 2, other, 5);
}

test "text: an emoji is the same with the reader of PNG of FreeType and with ours" {
    const allocator = std.testing.allocator;
    var fonts: text.Fonts = undefined;
    try fonts.init(allocator, .{});
    defer fonts.deinit(allocator);
    fonts.png = png_reader;
    const font = try fonts.open(.{ .bytes = files.emoji });
    const kept = try allocator.alloc(u8, 4 << 20);
    defer allocator.free(kept);
    var seen_count: u32 = 0;
    for (0..64) |glyph| for ([_]u32{ 16, 53, 200 }) |size| {
        fonts.avoids_pictures_of_freetype = false;
        const theirs = fonts.draw(font, .{ .glyph = @intCast(glyph), .size_64 = size * 64 });
        if (theirs) |picture| @memcpy(kept[0..picture.pixels.len], picture.pixels);
        fonts.avoids_pictures_of_freetype = true;
        const ours = fonts.draw(font, .{ .glyph = @intCast(glyph), .size_64 = size * 64 });
        try expect_equal(theirs == null, ours == null);
        const one = theirs orelse continue;
        const other = ours.?;
        seen_count += 1;
        try expect_equal(one.width, other.width);
        try expect_equal(one.height, other.height);
        // The font has one size, so it is the same picture and only the rounding may change.
        try expect(@abs(one.left - other.left) <= 1 and @abs(one.top - other.top) <= 1);
        for (kept[0..one.pixels.len], other.pixels) |left, right| {
            try expect(@max(left, right) - @min(left, right) <= 2);
        }
    };
    try expect(seen_count > 0);
}

test "text: the outline of a letter covers what its picture does" {
    const allocator = std.testing.allocator;
    var fonts: text.Fonts = undefined;
    try fonts.init(allocator, .{});
    defer fonts.deinit(allocator);
    const font = try fonts.open(.{ .bytes = files.latin });
    var raster: scene.strips.Raster = try .init(allocator, .{});
    defer raster.deinit(allocator);
    const size = 300;
    for (3..60) |glyph| {
        var words: [4_096]u32 = undefined;
        var pen: scene.drawing.Writer = .{ .words = &words };
        const picture = fonts.draw(font, .{ .glyph = @intCast(glyph), .size_64 = size * 64 });
        const reach = try fonts.trace(font, @intCast(glyph), &pen) orelse {
            try expect(picture == null);
            continue;
        };
        try pen.paint(.{ .fill = .{ .color = .transparent } });
        var shapes: scene.drawing.Shapes = .{ .words = words[0..pen.count] };
        const left = @floor(reach.left * size);
        const top = @floor(reach.top * size);
        const width: u32 = @intFromFloat(@ceil(reach.right * size) - left);
        const height: u32 = @intFromFloat(@ceil(reach.bottom * size) - top);
        const outline: scene.strips.Outline = .{
            .words = shapes.next().?.shape.outline,
            .line = null,
            .before = .{ .a = size, .d = size, .e = -left, .f = -top },
            .matrix = .{},
        };
        const result = try raster.draw(width, height, .nonzero, &outline);
        var covered: u64 = 0;
        for (result.strips) |strip| for (0..strip.height) |row| for (0..strip.width) |column| {
            const across = if (strip.is_even) 0 else column;
            const at = (strip.sheet[1] + row) * scene.strips.sheet_width;
            covered += result.pixels[at + strip.sheet[0] + across];
        };
        var expected: u64 = 0;
        for (picture.?.pixels) |pixel| expected += pixel;
        const off = @max(covered, expected) - @min(covered, expected);
        // A curve is painted as straight pieces, which in a dot is up to half of this.
        try expect(off * 100 < expected);
    }
}

/// A word that may be cut in two places, in as much room as the test gives.
const Long = struct {
    state: struct { width: f32, has_part: bool = false },

    pub fn describe(long: *const Long, _: *const core.Context(Long), builder: *core.Builder) !void {
        const bytes = "Donau\u{ad}dampf\u{ad}wagen";
        const red: scene.Color = .{ .red = 255, .green = 0, .blue = 0 };
        const parts = [_]core.Text.Part{.{ .start = 0, .end = 5, .color = red }};
        // Not as the root, which takes the whole window.
        try builder.open(.{ .style = .{ .align_items = .start } });
        defer builder.close();
        try builder.leaf(.{
            .style = .{ .width = .{ .points = long.state.width } },
            .text = .{
                .bytes = bytes,
                .style = .{ .size = 20 },
                .parts = if (long.state.has_part) &parts else &.{},
            },
        });
    }
};

test "text: a hyphen is painted where a word is cut, and nowhere else" {
    const allocator = std.testing.allocator;
    for ([_]bool{ false, true }) |has_part| {
        for ([_]f32{ 80, 400 }, [_]usize{ 17, 15 }) |width, count| {
            var ui: Ui = try .init(allocator, .{
                .entities = &.{.of(Long, 1)},
                .limits = .{ .nodes = 4, .glyphs = 64 },
                .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            });
            defer ui.deinit(allocator);
            ui.show(try ui.store.create(Long, .{ .state = .{
                .width = width,
                .has_part = has_part,
            } }));
            var app: HeadlessApp = try .init(allocator, .{
                .size = .{ .width = 500, .height = 200 },
                .primitives_max = 64,
            });
            defer app.deinit(allocator);
            try app.run(ui.view(), &quiet);
            try expect_equal(count, app.shown().len);
        }
    }
}

/// A hundred rows, each one with its own text, in a window that shows two or three.
const Chat = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Chat, _: *const core.Context(Chat), builder: *core.Builder) !void {
        const rows = try builder.open_rows(.{
            .key = 1,
            .style = .{ .grow = 1 },
            .scroll = &.{},
        }, .{ .count = 100, .row_height = 20 });
        for (rows.first..rows.end) |row| {
            var buffer: [32]u8 = undefined;
            const bytes = std.fmt.bufPrint(&buffer, "message {d}", .{row}) catch unreachable;
            try builder.leaf(.{ .key = 2 + row, .text = .{ .bytes = bytes } });
        }
        builder.close();
    }
};

test "text: the end of a list and its start are not worked out again when they come back" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Chat, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Chat, .{}));
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 200, .height = 60 } });
    defer app.deinit(allocator);
    const fonts = &ui.fonts.?.composer.fonts;
    var asked: [3]u64 = undefined;
    var wanted: [3]u64 = undefined;
    var shown: [3]u64 = undefined;
    for (&asked, &wanted, &shown, 1..) |*pieces, *all, *shapes, turn| {
        const time_ns = turn * std.time.ns_per_s;
        const enters: platform.Input = .{ .pointer_entered = .{ .x = 5, .y = 5 } };
        const down: platform.Input = .{ .scrolled = .{ .x = 0, .y = 10_000 } };
        const up: platform.Input = .{ .scrolled = .{ .x = 0, .y = -10_000 } };
        var script: [9]platform.Moment = undefined;
        for (&script, 0..) |*moment, number| moment.* = .{ .time_ns = time_ns + number };
        script[0].event = .{ .input = enters };
        script[2].event = .{ .input = down };
        script[5].event = .{ .input = up };
        try app.run(ui.view(), &script);
        pieces.* = fonts.pieces_count;
        all.* = fonts.wanted_count;
        shapes.* = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(app.shown()));
    }
    // Both ends were on the screen again, and HarfBuzz was asked for neither.
    try expect(wanted[1] >= wanted[0] + 6);
    try expect_equal(asked[0], asked[1]);
    try expect_equal(asked[0], asked[2]);
    try expect_equal(shown[0], shown[2]);
}

/// More letters than its atlas has room for, each one in four sizes, and a box that changes.
const Crowd = struct {
    const Context = core.Context(Crowd);

    state: struct { shade: u8 = 0, is_short: bool = false } = .{},

    pub fn describe(crowd: *const Crowd, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .width = .{ .points = 700 } } });
        for ([_]f32{ 14, 17, 20, 23 }) |size| {
            const all = "abcdefghijklmnopqrstuvwxyz ABCDEFGHIJKLMNOPQRSTUVWXYZ .,:;'|il aa bb cc";
            try builder.leaf(.{ .text = .{
                .bytes = if (crowd.state.is_short) all[0..12] else all,
                .style = .{ .size = size },
            } });
        }
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 9 }, .height = .{ .points = 9 } },
            .fill = .{ .red = crowd.state.shade, .green = 0, .blue = 0 },
        });
        builder.close();
    }
};

const CrowdCase = struct {
    ui: Ui,
    app: HeadlessApp,
    crowd: core.Entity(Crowd),

    fn init(letters_side: u32) !CrowdCase {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Crowd, 1)},
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const crowd = try ui.store.create(Crowd, .{});
        ui.show(crowd);
        const size: platform.Size = .{ .width = 800, .height = 300 };
        var app: HeadlessApp = try .init(allocator, .{ .size = size, .primitives_max = 512 });
        errdefer app.deinit(allocator);
        app.target.deinit(allocator);
        const pixels: gpu.Size = .{ .width = 800, .height = 300 };
        app.target = try .init(allocator, pixels, 512, .{
            .letters_side = letters_side,
            .pictures_side = 8,
            .pictures_max = 1,
        });
        return .{ .ui = ui, .app = app, .crowd = crowd };
    }

    fn deinit(case: *CrowdCase) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn change(case: *CrowdCase, is_short: bool) !void {
        {
            var lease = case.ui.store.lease(case.crowd).?;
            defer lease.release();
            lease.value.state.shade +%= 1;
            lease.value.state.is_short = is_short;
            lease.context.notify();
        }
        try case.app.run(case.ui.view(), &@as([12]platform.Moment, @splat(.{ .time_ns = 1 })));
    }

    fn drawn_count(case: *const CrowdCase) u64 {
        return case.ui.windows[0].kept_ink.letter_sizes.drawn_count;
    }
};

test "text: letters without room are told once, and are not drawn again in each frame" {
    var whole: CrowdCase = try .init(1_024);
    defer whole.deinit();
    try whole.change(false);
    try expect(!whole.ui.windows[0].now.was_letters_full);
    var case: CrowdCase = try .init(128);
    defer case.deinit();
    // The same without knowing what had no room. It draws all of them to see the same.
    var other: CrowdCase = try .init(128);
    defer other.deinit();
    for (0..4) |_| {
        try case.change(false);
        other.ui.windows[0].kept_ink.letter_sizes.is_empty = true;
        try other.change(false);
    }
    try expect(case.ui.windows[0].now.was_letters_full);
    const all_count = whole.app.shown().len;
    const shown_count = case.app.shown().len;
    try expect(shown_count < all_count);
    const before = [_]u64{ case.drawn_count(), other.drawn_count() };
    const frames_before = case.app.frame_count;
    try case.change(false);
    other.ui.windows[0].kept_ink.letter_sizes.is_empty = true;
    try other.change(false);
    // It rests, and only the first letter of each size is drawn to know that there is no room.
    try expect_equal(frames_before + 1, case.app.frame_count);
    const missing_count = all_count - shown_count;
    try expect((case.drawn_count() - before[0]) * 8 < missing_count);
    try expect(other.drawn_count() - before[1] > missing_count);
    const shown = std.mem.sliceAsBytes(case.app.shown());
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(other.app.shown()), shown);
    // Once there is room, each one has its own again.
    try whole.change(true);
    try case.change(true);
    try expect_equal(whole.app.shown().len, case.app.shown().len);
    for (whole.app.shown(), case.app.shown()) |one, same| try expect_equal(one.bounds, same.bounds);
}

test "text: a letter without room is seen with the pixels of another part of a pixel" {
    var whole: CrowdCase = try .init(1_024);
    defer whole.deinit();
    try whole.change(false);
    var case: CrowdCase = try .init(128);
    defer case.deinit();
    for (0..4) |_| try case.change(false);
    const all = whole.app.shown();
    var borrowed_count: u32 = 0;
    var next: u32 = 0;
    for (case.app.shown()) |shown| {
        // Those between this one and the last one are missing.
        while (@abs(all[next].bounds[0] - shown.bounds[0]) > 1 or
            all[next].bounds[1] != shown.bounds[1]) next += 1;
        borrowed_count += @intFromBool(!std.meta.eql(all[next].bounds, shown.bounds));
        next += 1;
    }
    try expect(borrowed_count > 0);
}

/// One text of any size.
const Title = struct {
    const Context = core.Context(Title);

    state: struct { words: Words, size: f32, shade: u8 = 0 },

    const Words = enum {
        two,
        /// A single letter that is wider than it is tall.
        wide,
        wide_and_small,
        small,

        fn bytes(words: Words) []const u8 {
            return switch (words) {
                .two => "nW",
                .wide => "\u{1c4}",
                .wide_and_small => "\u{1c4}n",
                .small => "n",
            };
        }
    };

    pub fn describe(title: *const Title, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .fill = .{ .red = title.state.shade, .green = 0, .blue = 0 } });
        try builder.leaf(.{ .text = .{
            .bytes = title.state.words.bytes(),
            .style = .{ .size = title.state.size, .wraps = false },
        } });
        builder.close();
    }
};

const TitleCase = struct {
    ui: Ui,
    app: HeadlessApp,
    title: core.Entity(Title),

    fn init(
        words: Title.Words,
        size: f32,
        is_striped: bool,
        drawings: Drawings.Limits,
    ) !TitleCase {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Title, 1)},
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            .drawings = drawings,
        });
        errdefer ui.deinit(allocator);
        const title = try ui.store.create(Title, .{ .state = .{ .words = words, .size = size } });
        ui.show(title);
        var app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 1_800, .height = 900 },
            .primitives_max = 8_192,
        });
        app.target.glyphs.is_striped = is_striped;
        return .{ .ui = ui, .app = app, .title = title };
    }

    fn deinit(case: *TitleCase) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    /// Until it rests, and then once more. Returns how many letters were drawn for the last frame.
    fn run(case: *TitleCase) !u64 {
        try case.app.run(case.ui.view(), &(quiet ++ quiet ++ quiet));
        const sizes = &case.ui.windows[0].kept_ink.letter_sizes;
        const before = sizes.drawn_count;
        {
            var lease = case.ui.store.lease(case.title).?;
            defer lease.release();
            lease.value.state.shade +%= 1;
            lease.context.notify();
        }
        try case.app.run(case.ui.view(), &quiet);
        return sizes.drawn_count - before;
    }

    /// From the left of the first letter to the right of the last one, and from top to bottom.
    fn reach(case: *const TitleCase) [2]f32 {
        const all = case.app.shown()[1..];
        var box: scene.Clip = .from(rect_of(all[0]));
        for (all[1..]) |shape| {
            const bounds = rect_of(shape);
            box.left = @min(box.left, bounds.x);
            box.top = @min(box.top, bounds.y);
            box.right = @max(box.right, bounds.x + bounds.width);
            box.bottom = @max(box.bottom, bounds.y + bounds.height);
        }
        return .{ box.right - box.left, box.bottom - box.top };
    }
};

test "text: a letter that is too large for a frame is painted as a drawing, with stripes or not" {
    for ([_]Title.Words{ .two, .wide }) |words| for ([_]bool{ false, true }) |is_striped| {
        var small: TitleCase = try .init(words, 100, is_striped, .{});
        defer small.deinit();
        _ = try small.run();
        for ([_]f32{ 200, 340, 400, 490, 512 }) |size| {
            var case: TitleCase = try .init(words, size, is_striped, .{});
            defer case.deinit();
            // Nobody draws a letter in each frame to know that it is too large.
            try expect_equal(0, try case.run());
            for (small.reach(), case.reach()) |one, other| {
                // The edges are in whole pixels, and the rows of a strip go in fours.
                try std.testing.expectApproxEqAbs(one * size / 100, other, size / 50 + 5);
            }
            try expect(!case.ui.windows[0].now.was_letter_left_out);
        }
    };
}

test "text: a letter that cannot be shown in any way is told" {
    // Too few for the outline of any letter.
    var few: Drawings.Limits = .smallest;
    few.raster.strips_max = 8;
    var case: TitleCase = try .init(.wide_and_small, 512, false, few);
    defer case.deinit();
    try expect_equal(0, try case.run());
    // The box, and the letter that a frame brings.
    try expect_equal(2, case.app.shown().len);
    try expect(case.ui.windows[0].now.was_letter_left_out);
    var other: TitleCase = try .init(.small, 512, false, few);
    defer other.deinit();
    _ = try other.run();
    try expect(!other.ui.windows[0].now.was_letter_left_out);
}
