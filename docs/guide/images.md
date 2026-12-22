# Images

The program of this page is [pictures.zig](../../examples/guide/pictures.zig).

gpuzi reads PNG, JPEG, WebP, GIF and SVG. A GIF or a WebP that moves does so while it is seen.

## Room for them

An app has no room for images unless it asks. Without these limits, `load_image` gives `error.ImagesFull`:

<!-- from examples/guide/pictures.zig -->
```zig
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
```

An image takes four bytes for each pixel that is kept. An SVG takes none of those: it has a limit of its own,
`drawings_bytes_max`.

## Loading and showing

<!-- from examples/guide/pictures.zig -->
```zig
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
```

`Ui.load_image` returns the image or an error, for a file that is wrong, too large, or of a kind that gpuzi
does not read. In a handler, `context.load_image` returns null instead, or the image with its width and
height. An image stays until `context.forget_image`.

**An image is stretched to its box.** The box does not know the size of the image, so you give both sides:

<!-- from examples/guide/pictures.zig -->
```zig
if (page.state.photo) |photo| {
    // As wide as this, and as tall as the photo then has to be.
    const width = 320;
    const pixels_wide: f32 = @floatFromInt(photo.width);
    const pixels_tall: f32 = @floatFromInt(photo.height);
    const height = width * pixels_tall / pixels_wide;
    try add_image(builder, photo.image, width, height, white);
    try builder.say(.{ .role = .image, .name = "The photo" });
}
```

<!-- from examples/guide/pictures.zig -->
```zig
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
```

`tint` multiplies the colors of the image. White leaves them as they are. A white icon takes the color of the
tint, so one file is enough for every theme.

An SVG is drawn again for each size, so it is sharp. gpuzi knows shapes and gradients. One that asks for more,
such as text or filters, is `error.Unsupported`. It is drawn with 256 pixels on its longest side at most,
unless you change `drawn_side_max`.

## Photos

`load_image` reads the file at once, and the window waits. That is right for icons. A photo of a camera takes
longer. There are two ways to have less of it:

- `kept_side_max` keeps a large photo at a half, a quarter or an eighth of its size. It is still read whole,
  so `photo_pixels_max` has to hold the largest one.
- `gpuzi.photo` reads a photo without a window, in a thread of yours. `photo.read_header` says its size,
  `photo.decode` writes the pixels in your memory, and `ui.load_pixels` takes them. No sample does it yet.
  [outside.md](outside.md) shows how a thread tells the window that it is ready.

## Icons of the desktop

`gpuzi.IconFinder` finds the file of an icon by its name and size in the theme of the desktop. Read that file,
and load it as any other.
