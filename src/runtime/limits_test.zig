//! The limits that an app gives: each value of each one works, or is refused by its name before
//! anything is reserved.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const files = @import("test_fonts");
const stdx = @import("stdx");
const Drawings = @import("drawings.zig").Drawings;
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Images = @import("images.zig").Images;
const Ui = @import("ui.zig").Ui;
const images_zig = @import("images.zig");

const Page = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Page, _: *const core.Context(Page), builder: *core.Builder) !void {
        try builder.leaf(.{ .text = .{ .bytes = "page", .style = .{ .size = 10 } } });
    }
};

/// Small ones, so that the memory of each try is little.
const small: core.FrameLimits = .{
    .nodes = 16,
    .views = 4,
    .view_depth = 4,
    .descriptions = 16,
    .text_size = 64,
    .texts = 4,
    .glyphs = 32,
    .text_parts = 4,
    .keys = 4,
    .scrolls = 4,
    .paints = 4,
    .grids = 4,
    .drawings = 4,
    .drawing_words = 64,
    .said = 4,
    .blocks = 16,
    .primitives = 64,
    .hit_areas = 16,
};

const Given = struct {
    limits: core.FrameLimits = small,
    glyphs: gpu.Glyphs.Limits = .{ .letters_side = 64, .pictures_side = 64 },
    images: Images.Limits = .{},
    drawings: Drawings.Limits = .smallest,
};

/// Without room for what the page has, the frame is refused, and that is no error here.
fn say_nothing(_: core.FrameRefusal) void {}

fn show(given: *const Given) !void {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .limits = given.limits,
        .images = given.images,
        .drawings = given.drawings,
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .on_refusal = &say_nothing,
        .inspector = null,
    });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Page, .{}));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 32, .height = 32 },
        .glyphs = given.glyphs,
        .primitives_max = given.limits.primitives,
    });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = 1 }});
}

/// Tries each value in each limit. How many of them are refused.
fn count_refused(
    comptime part: []const u8,
    comptime rules: anytype,
    values: []const u32,
) !u32 {
    var count: u32 = 0;
    inline for (comptime std.meta.fieldNames(@FieldType(Given, part))) |name| {
        if (@FieldType(@FieldType(Given, part), name) != u32) continue;
        for (values) |value| {
            var given: Given = .{};
            @field(@field(given, part), name) = value;
            if (stdx.wrong_limit(part, @field(given, part), rules)) |wrong| {
                try std.testing.expectEqualStrings(name, wrong.name);
                try std.testing.expectEqual(value, wrong.value);
                count += 1;
                continue;
            }
            show(&given) catch |failure| {
                std.debug.print("{s}.{s} = {d}\n", .{ part, name, value });
                return failure;
            };
        }
    }
    return count;
}

test "limits: each value of the limits of a window works, or is refused by its name" {
    const values = [_]u32{ 0, 1, 7, 16, 1_000, 4_099 };
    const refused = try count_refused("limits", core.frame_limit_rules, &values);
    // Zero in 11 of them, and four that are no multiple of 16.
    try std.testing.expectEqual(15, refused);
}

test "limits: each value of the limits of the glyphs works, or is refused by its name" {
    const values = [_]u32{ 0, 1, 7, 8, 1_000, 1_500, 4_096, 8_192, 100_000 };
    const refused = try count_refused("glyphs", gpu.glyph_limit_rules, &values);
    // Of each side: 0, 1, 7, 1,500, 8,192 and 100,000. Of how many, 0 and 100,000. Of the
    // others, 0.
    try std.testing.expectEqual(2 * 6 + 2 * 2 + 2, refused);
}

test "limits: each value of the limits of the images works, or is refused by its name" {
    const values = [_]u32{ 0, 1, 7, 1_000, 65_535, 65_536 };
    const refused = try count_refused("images", images_zig.limit_rules, &values);
    // Too many images, and no size at all for what is drawn.
    try std.testing.expectEqual(2, refused);
}

test "limits: an app starts with the least and with the most that what comes from outside takes" {
    const allocator = std.testing.allocator;
    for ([_]struct { channels: []const u32, shortcuts: u8, tray: stdx.TrayOptions }{
        .{
            .channels = &.{},
            .shortcuts = 0,
            .tray = .{ .entries_max = 0, .text_bytes_max = 0, .side_max = 1 },
        },
        .{ .channels = &.{ 16, 16, 16, 16 }, .shortcuts = 64, .tray = .{ .side_max = 512 } },
    }) |given| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Page, 1)},
            .limits = small,
            .sources = .{
                .channels = given.channels,
                .desktop = .{
                    .name = "limits",
                    .global_shortcuts = given.shortcuts,
                    .tray = given.tray,
                },
                .is_scripted = true,
            },
            .inspector = null,
        });
        ui.deinit(allocator);
    }
}
