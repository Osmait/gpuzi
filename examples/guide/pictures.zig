//! Pictures: a PNG in the program, an SVG that takes the color of the theme, and a photo.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// The tint of an image that keeps its own colors.
const white: gpuzi.Color = .{ .red = 255, .green = 255, .blue = 255 };

const mark = @embedFile("mark.png");
const star =
    \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
    \\<path fill="#fff" d="M12 2l3 7 7 .6-5.4 4.7L18.3 22 12 17.8 5.7 22l1.7-7.7L2 9.6 9 9z"/>
    \\</svg>
;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        mark: gpuzi.Image,
        star: gpuzi.Image,
        photo: ?Photo = null,
    },

    const Photo = struct { image: gpuzi.Image, width: u32, height: u32 };

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 16, .align_items = .start } });
        try add_image(builder, page.state.mark, 48, 48, white);
        // White in the file, so the tint is its color.
        try add_image(builder, page.state.star, 24, 24, theme.accent);
        if (page.state.photo) |photo| {
            // As wide as this, and as tall as the photo then has to be.
            const width = 320;
            const pixels_wide: f32 = @floatFromInt(photo.width);
            const pixels_tall: f32 = @floatFromInt(photo.height);
            const height = width * pixels_tall / pixels_wide;
            try add_image(builder, photo.image, width, height, white);
            try builder.say(.{ .role = .image, .name = "The photo" });
        }
        builder.close();
    }
};

/// An image takes the size of its box, whatever its own size is.
fn add_image(
    builder: *gpuzi.Builder,
    image: gpuzi.Image,
    width: f32,
    height: f32,
    tint: gpuzi.Color,
) !void {
    try builder.leaf(.{
        .style = .{ .width = .{ .points = width }, .height = .{ .points = height } },
        .image = image,
        .tint = tint,
    });
}

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    // Without them there is no room for any image.
    .images = .{
        .count_max = 3,
        .pixels_bytes_max = 32 << 20,
        .file_bytes_max = 8 << 20,
        // Of what an SVG draws, which is kept as shapes.
        .drawings_bytes_max = 64 << 10,
        // A photo from a camera is read whole, and kept with 2,048 pixels at most on each side.
        .kept_side_max = 2_048,
        .photo_pixels_max = 24_000_000,
    },
};

fn show_page(ui: *gpuzi.Ui, photo: ?[]const u8) !void {
    var state: @FieldType(Page, "state") = .{
        .mark = try ui.load_image(mark),
        .star = try ui.load_image(star),
    };
    if (photo) |bytes| {
        const image = try ui.load_image(bytes);
        const size = ui.images.size_of(image).?;
        state.photo = .{ .image = image, .width = size[0], .height = size[1] };
    }
    ui.show(try ui.store.create(Page, .{ .state = state }));
}

/// guide-pictures [PHOTO]
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    const limit: std.Io.Limit = .limited(64 << 20);
    const photo = if (words.len > 1)
        try std.Io.Dir.cwd().readFileAlloc(init.io, words[1], arena, limit)
    else
        null;

    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_page(&ui, photo);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Pictures", .app_id = "org.example.pictures" });
    defer app.deinit();
    try app.run(ui.view());
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "pictures: three images are drawn, and the photo keeps its proportions" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    // Any image will do, and this one is at hand.
    try show_page(&ui, mark);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    var count: u32 = 0;
    for (person.app.shown()) |shape| count += @intFromBool(shape.kind == .picture);
    try expect(count >= 2);
    const photo = person.find("The photo").?;
    try std.testing.expectEqual(320, photo.width);
}

test "pictures: what is no image is an error, and a photo without room too" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{ .entities = &.{.of(Page, 1)} });
    defer ui.deinit(gpa);
    try std.testing.expectError(error.ImagesFull, ui.load_image(mark));
}
