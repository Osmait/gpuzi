# Images

The program of this page is [pictures.zig](../../examples/guide/pictures.zig).

gpuzi reads PNG, JPEG, WebP, GIF, BMP, TIFF, ICO, PNM and SVG. A GIF or a WebP that moves does so while it is
seen. Of an icon with several sizes it reads the largest one, and of a TIFF the first picture. A TIFF of a fax,
with a JPEG inside or with numbers that are not whole is `error.Unsupported`.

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

A quarter more than `pixels_bytes_max` is reserved, so that a full store has a place for the next image without
moving the others. Images of one size never use it, and then it takes no memory. With photos of many sizes it may
all be used.

## Loading and showing

<!-- from examples/guide/pictures.zig -->
```zig
fn show_page(ui: *gpuzi.Ui, photo: ?[]const u8) !void {
    var state: @FieldType(Page, "state") = .{
        .mark = (try ui.load_image(mark)).image,
        .star = (try ui.load_image(star)).image,
    };
    if (photo) |bytes| state.photo = try ui.load_image(bytes);
    ui.show(try ui.create(Page, .{ .state = state }));
}
```

`ui.load_image` returns the image or an error, for a file that is wrong, too large, or of a kind that gpuzi
does not read. With the image come its width and its height. `context.load_image` is the same in a handler.
An image stays until `context.forget_image`.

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
such as text or filters, is `error.Unsupported`. It is drawn with 256 pixels on its longest side at most, and
made larger from there, unless you change `drawn_side_max`.

Drawing cannot fail, so what would take too long is refused when it is loaded, with `error.TooLarge`. What counts
is how much is painted and how many edges there are, and the limit is some tenth of a second. The icons and the
drawings that programs write are far from it. These also have a limit: 16,384 tags, counting again those that
`use` repeats, and four groups with a clip or an opacity one inside of another.

## Photos

`load_image` reads the file at once, and the window waits. That is right for icons. A photo of a camera takes
longer. There are two ways to have less of it:

- `kept_side_max` keeps a large photo at a half, a quarter or an eighth of its size. It is still read whole,
  so `photo_pixels_max` has to hold the largest one.
- `gpuzi.photo` reads any of them but an SVG without a window, in a thread of yours. `photo.read_header` says
  its size, `photo.decode` writes the pixels in your memory, and `ui.load_pixels` takes them. No sample does it yet.
  [outside.md](outside.md) shows how a thread tells the window that it is ready.

### A photo as large as the window

What is seen of the images goes to the GPU in pieces of 128 by 128 pixels, and all the pieces that are seen
at once have to fit in one atlas. The usual one has room for 64 pieces, which is a photo of 1,024 by 1,024
pixels of the screen. When there are more, parts of the images are missing, and a warning says so once. An
app of photos asks for more in `App.Options.limits.glyphs`:

| Largest photo on the screen, in pixels | `pictures_side` | Memory of the GPU |
| --- | ---: | ---: |
| 1,024 by 1,024 | 1,024 | 4 MiB |
| 2,560 by 1,440 | 2,048 | 16 MiB |
| 3,840 by 2,160 | 4,096 | 64 MiB |

It ends there: `pictures_side` is a multiple of 8, up to 4,096.

A GIF needs room for two of its frames: the one that is seen, and the next one while it arrives. Without it, parts of
both are seen for a moment. In the usual atlas a GIF may have some 1,024 by 512 pixels of the screen.

These are pixels of the screen: a photo of 640 by 480 units is 1,280 by 960 pixels on a screen with a scale of
two. The other windows have an atlas of their own, of 512 by 512 pixels, which `App.Options.other_glyphs`
changes.

A frame brings three pieces, so a large photo takes many of them to be whole. `upload_bytes` says how much each
one brings: with `4 << 20` it is 48 pieces, and a photo of 1,920 by 1,080 pixels is there after three frames.

When the box of a photo changes size, all its pieces are other ones. Until they come, the ones that were there are
stretched, so the photo is less sharp for some frames and does not go away. Both have to fit in the atlas for a
moment. One that takes nearly all of it may lose some parts until the new pieces are there.

## Videos

gpuzi shows the frames of a video, a camera or anything else that changes many times each second. It does not
open or decode them: that is of a library that you choose. Say how large the largest frame is:

<!-- from examples/guide/video.zig -->
```zig
const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Player, 1)},
    // The largest frame of each video, which is copied.
    .videos = .{ .{ .width_max = width, .height_max = height, .kind = .planes }, null, null, null },
};
```

An element shows the first one with `.image = .video(0)`, and its corners, its `fit`, its `pose` and its `opacity`
are as with any other image. A `tint` does nothing. Then give it a frame each time that there is one:

<!-- from examples/guide/video.zig -->
```zig
    /// Nothing is described again: only what the video shows is another one.
    pub fn show_next(player: *Player, context: *Context) void {
        player.state.number += 1;
        const frame = player.data.decoder.decode(player.state.number);
        context.show_video(0, frame) catch {
            player.state.is_lost = true;
        };
    }
```

- `kind` is `.planes` for NV12 and I420, which is what decoders give, and `.pixels` for RGBA and BGRA.
- `VideoFrame.colors` says how light and color become red, green and blue. The usual one is the one of a video in
  HD.
- The frame is copied before `show_video` returns, so its memory is yours again.
- `null` instead of a frame shows nothing.
- Views run in one thread. Decode in another one, and tell the window with a channel that a frame is ready:
  [outside.md](outside.md) shows how.
- On a Mac, `.mac_buffer` takes the `CVPixelBuffer` of AVFoundation or VideoToolbox without copying it, and needs
  no room.
- A graphics card has a largest image: 4,096 pixels on a side at least, and 16,384 in most of them. A frame that is
  larger than that is not shown, and the log says it once.
- There are at most four, and no colors of HDR.

`zig build guide-video` plays one that it draws itself.

## The screen of others

An app that shares or records shows what the person chooses, a screen or a window of another program, as one of
its videos:

<!-- from examples/guide/screen.zig -->
```zig
    pub fn choose(_: *Page, context: *Context) void {
        context.show_screen(.{ .video = 0 }, context.on(.heard));
    }

    /// The first time that it is seen, when its size changes, and when it ends.
    pub fn heard(page: *Page, context: *Context, news: gpuzi.ScreenNews) void {
        page.state.what = news.what;
        page.state.size = .{ news.width, news.height };
        context.notify();
    }
```

- The desktop asks the person each time, with its own dialog. The app never sees which screens or windows there
  are.
- `kinds` leaves only screens or only windows to choose, and `shows_pointer` says whether the pointer is in the
  picture.
- Give the video room for the largest screen in `Ui.Options.videos`, with `.kind = .pixels`. For a larger one the
  news is `.too_large`. A Mac needs no room.
- `context.stop_screen(0)` ends it. The person may end it too, from the desktop, and then the news is `.ended`.
- `ui.hear_screens` gives every picture to a function of the app, which may send it or keep it. Encoding it is of
  a library that you choose.
- A recording of the inspector has the size of what was seen, and never its pictures.
- It needs `.sources.desktop`, as files and notices do. On Linux it also needs the portal of the desktop and
  PipeWire, and on a Mac macOS 14 or newer. Without them the news is `.failed`.

`zig build guide-screen` shows the one that you choose.

## Colors that only some screens have

Most phones, and the screens of a Mac, have a purer red, green and blue than sRGB. An app that wants them says
so, and then its numbers are those of Display P3:

<!-- from examples/guide/wide.zig -->
```zig
const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Page, 1)}, .colors = .display_p3 };
```

- Every color that the app writes changes, and so do the pixels that it gives to `load_pixels` and what it draws.
  `color.from_srgb(.display_p3)` gives the numbers of a color that you know in sRGB, such as the one of a brand.
- Photos, SVG drawings, emoji and videos look as they did. A photo that has more colors than sRGB shows them.
- The colors of `gpuzi.Theme` are numbers too, so the controls are a little stronger.
- On a desktop that does not know these colors, everything is turned into sRGB, and what sRGB does not have
  becomes the closest color that it has.

`zig build guide-wide` shows both kinds side by side. On a screen of sRGB the halves look the same.

## Views of a Mac

On a Mac an element may keep the place of a view of AppKit, such as a page of the web or a map. Give it the image
`.native_view(0)` and a size, and give the view once with `context.show_native_view(0, view)`, where `view` is a
pointer to an `NSView` that you made. It follows its element, also in a list that scrolls.

It is over everything else in the window, and corners, opacity and poses do nothing to it. The system draws it and
gives it its clicks and keys. There are at most four. On Linux nothing is seen there.

## An app as an image

`ImageApp` paints the view of an app without a window, at the scale that is asked for: for a preview, or for a
picture that a person saves. It waits until its texts and pictures are ready.

<!-- from examples/guide/glass.zig -->
```zig
fn paint(gpa: std.mem.Allocator, io: std.Io, ui: *gpuzi.Ui, path: []const u8) !void {
    var app: gpuzi.ImageApp = undefined;
    try app.init(gpa, .{ .size = .{ .width = 420, .height = 320 }, .scale_120 = 240 }, ui.view());
    defer app.deinit(gpa);
    const image = try app.draw(ui.view());
    const file = try image.to_png(gpa);
    defer gpa.free(file);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = file });
}
```

`image.pixels` has the colors multiplied by the alpha, as they come from the GPU. In a PNG they are not, so
`to_png` rounds the colors of what is nearly clear.

Paint with a `Ui` that no window shows. While an app runs, `draw` with its `Ui` gives `error.InWindow`: a view
has one size at a time. What an open window shows is painted by the window itself, as the next part says.

No side may have more than 8,192 pixels, or fewer on a small GPU. Beyond that `init` gives
`error.ImageTooLarge`. At twice the size, that is 4,096 units.

## A picture of an open window

`context.paint_window` paints what a window shows into a picture, with the menus and the other views that float
over it. The handler hears how large it is after the next frame, and has its pixels in `context.told()` while it
runs.

<!-- from examples/guide/glass.zig -->
```zig
    pub fn ask(_: *Page, context: *Context) void {
        context.paint_window(.main, context.on(.save));
    }

    pub fn save(page: *Page, context: *Context, picture: gpuzi.WindowPicture) void {
        if (!picture.is_painted()) return std.log.warn("there is no picture", .{});
        page.write(picture, context.told()) catch |failure| {
            std.log.warn("the picture was not saved: {t}", .{failure});
        };
    }

    fn write(page: *Page, picture: gpuzi.WindowPicture, pixels: []const u8) !void {
        const image: gpuzi.ImageApp.Image = .{
            .width = picture.width,
            .height = picture.height,
            .pixels = pixels,
            .colors = if (picture.is_display_p3) .display_p3 else .srgb,
        };
        const file = try image.to_png(page.data.gpa);
        defer page.data.gpa.free(file);
        const place = std.Io.Dir.cwd();
        try place.writeFile(page.data.io, .{ .sub_path = "glass.png", .data = file });
    }
```

- The handler always runs once. When the window closed, or the GPU had no room, `is_painted()` says no.
- A window that is not seen has no frames. It is painted when it is seen again.
- There is one picture of each window at a time. Who asks again before the frame is heard instead.
- What is behind a window that lets the desktop through is not in the picture: there it is clear.
- With `is_display_p3` the numbers of its colors are those of Display P3. A PNG of `to_png`
  says so when `.colors` of the image does, as above.
- It stops the app until the GPU has finished, so it is for what a person asks for, and not for each frame.
- In a test without a window, `testing.HeadlessApp` gives a picture of the right size where all is clear.

## Icons of the desktop

`gpuzi.IconFinder` finds the file of an icon by its name and size in the theme of the desktop. Read that file,
and load it as any other.
